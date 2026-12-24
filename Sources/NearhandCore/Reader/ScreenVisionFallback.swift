import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision

public struct OCRRegion: Equatable, Sendable {
    public var text: String
    public var confidence: Float
    public var normalizedBounds: CGRect

    public init(text: String, confidence: Float, normalizedBounds: CGRect) {
        self.text = text
        self.confidence = confidence
        self.normalizedBounds = normalizedBounds
    }
}

public struct FrameDiffResult: Equatable, Sendable {
    public var changed: Bool
    public var hammingDistance: Int
    public var changedTiles: Int

    public init(changed: Bool, hammingDistance: Int, changedTiles: Int) {
        self.changed = changed
        self.hammingDistance = hammingDistance
        self.changedTiles = changedTiles
    }
}

/// Fast 8x6 tile luminance + perceptual dHash differ (<1 ms, pure CoreGraphics).
/// Avoids wasting Vision OCR cycles when screen pixels have barely moved.
public final class FrameDiffer: @unchecked Sendable {
    private let cols = 8
    private let rows = 6
    private let tileWidth = 9
    private let tileHeight = 8
    private let lock = NSLock()
    private var previousHash: UInt64?
    private var previousTileMeans: [UInt8]?

    public init() {}

    public func reset() {
        lock.withLock {
            previousHash = nil
            previousTileMeans = nil
        }
    }

    public func evaluate(image: CGImage, hashThreshold: Int = 4, tileThreshold: Int = 2) -> FrameDiffResult {
        guard let signature = computeSignature(for: image) else {
            return FrameDiffResult(changed: true, hammingDistance: 64, changedTiles: cols * rows)
        }
        return lock.withLock {
            defer {
                previousHash = signature.hash
                previousTileMeans = signature.tileMeans
            }
            guard let oldHash = previousHash, let oldMeans = previousTileMeans, oldMeans.count == signature.tileMeans.count else {
                return FrameDiffResult(changed: true, hammingDistance: 64, changedTiles: cols * rows)
            }
            let hamming = (oldHash ^ signature.hash).nonzeroBitCount
            var diffTiles = 0
            for idx in 0..<signature.tileMeans.count {
                if abs(Int(signature.tileMeans[idx]) - Int(oldMeans[idx])) >= 12 {
                    diffTiles += 1
                }
            }
            let changed = hamming >= hashThreshold || diffTiles >= tileThreshold
            return FrameDiffResult(changed: changed, hammingDistance: hamming, changedTiles: diffTiles)
        }
    }

    private func computeSignature(for image: CGImage) -> (hash: UInt64, tileMeans: [UInt8])? {
        let width = cols * tileWidth
        let height = rows * tileHeight
        let colorSpace = CGColorSpaceCreateDeviceGray()
        var pixels = [UInt8](repeating: 0, count: width * height)

        let rendered = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  )
            else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }

        var tileMeans = [UInt8](repeating: 0, count: cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                var sum = 0
                let yStart = r * tileHeight
                let xStart = c * tileWidth
                for y in yStart..<(yStart + tileHeight) {
                    let rowOffset = y * width
                    for x in xStart..<(xStart + tileWidth) {
                        sum += Int(pixels[rowOffset + x])
                    }
                }
                tileMeans[r * cols + c] = UInt8(sum / (tileWidth * tileHeight))
            }
        }

        // Horizontal gradient dHash across all 8x6 tiles (48 bits).
        var hash: UInt64 = 0
        var bitIndex: UInt64 = 0
        for r in 0..<rows {
            for c in 0..<cols {
                let left = tileMeans[r * cols + c]
                let right = tileMeans[r * cols + min(c + 1, cols - 1)]
                if c < cols - 1 {
                    if left >= right {
                        hash |= (1 << bitIndex)
                    }
                } else {
                    let below = tileMeans[min(r + 1, rows - 1) * cols + c]
                    if left >= below {
                        hash |= (1 << bitIndex)
                    }
                }
                bitIndex += 1
            }
        }
        return (hash, tileMeans)
    }
}

/// Compositor-safe ScreenCaptureKit + Apple Vision OCR fallback.
/// Excludes password managers, blocked apps, and Nearhand itself at the WindowServer level.
public final class ScreenVisionFallback: @unchecked Sendable {
    public let frameDiffer = FrameDiffer()

    public init() {}

    public static var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    public func captureRegions(
        extraBlocked: [String] = [],
        skipIfUnchanged: Bool = false,
        maxWidth: Int = 1600
    ) async throws -> [OCRRegion] {
        guard #available(macOS 14.0, *) else { return [] }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { return [] }

        let ownBundleID = Bundle.main.bundleIdentifier?.lowercased()
        let excludedApps = content.applications.filter { app in
            let bundle = app.bundleIdentifier
            if let ownBundleID, bundle.lowercased() == ownBundleID {
                return true
            }
            return PrivacyPolicy.isBlockedApp(bundle, extraBlocked: extraBlocked)
        }

        let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scaledWidth = min(display.width, max(640, maxWidth))
        let scale = Double(scaledWidth) / Double(max(1, display.width))
        config.width = scaledWidth
        config.height = max(360, Int((Double(display.height) * scale).rounded()))
        config.showsCursor = false

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        if skipIfUnchanged {
            let diff = frameDiffer.evaluate(image: cgImage)
            if !diff.changed {
                return []
            }
        }
        return Self.recognizeText(in: cgImage)
    }

    /// Safe wrapper returning [] whenever Screen Recording permission is missing or headless CI has no display.
    public func captureTextFallback(extraBlocked: [String] = [], skipIfUnchanged: Bool = false) async -> [String] {
        guard Self.hasScreenRecordingPermission else {
            return []
        }
        guard let regions = try? await captureRegions(extraBlocked: extraBlocked, skipIfUnchanged: skipIfUnchanged) else {
            return []
        }
        return regions.map(\.text)
    }

    public static func recognizeText(in image: CGImage) -> [OCRRegion] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.01

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        let observations = request.results ?? []
        let regions = observations.compactMap { obs -> OCRRegion? in
            guard let top = obs.topCandidates(1).first else { return nil }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 2 else { return nil }
            return OCRRegion(text: text, confidence: top.confidence, normalizedBounds: obs.boundingBox)
        }
        // Vision coordinates start at bottom-left; sort visually top-to-bottom, left-to-right.
        return regions.sorted { lhs, rhs in
            if abs(lhs.normalizedBounds.midY - rhs.normalizedBounds.midY) > 0.025 {
                return lhs.normalizedBounds.midY > rhs.normalizedBounds.midY
            }
            return lhs.normalizedBounds.minX < rhs.normalizedBounds.minX
        }
    }
}
