import CoreGraphics
import XCTest
@testable import NearhandCore

final class VisionAndAudioTests: XCTestCase {
    private func makeTestImage(splitPattern: Bool, brightness: CGFloat = 1.0) throws -> CGImage {
        let width = 72
        let height = 48
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            throw NSError(domain: "VisionAndAudioTests", code: 1)
        }
        ctx.setFillColor(gray: brightness, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        if splitPattern {
            ctx.setFillColor(gray: 0.05, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
            ctx.fill(CGRect(x: width / 2, y: height / 2, width: width / 2, height: height / 2))
        }

        guard let image = ctx.makeImage() else {
            throw NSError(domain: "VisionAndAudioTests", code: 2)
        }
        return image
    }

    func testFrameDifferDetectsIdenticalVsChangedFramesAndResets() throws {
        let differ = FrameDiffer()
        let white = try makeTestImage(splitPattern: false, brightness: 0.95)
        let checkerboard = try makeTestImage(splitPattern: true, brightness: 0.95)

        let first = differ.evaluate(image: white)
        XCTAssertTrue(first.changed)

        let identical = differ.evaluate(image: white)
        XCTAssertFalse(identical.changed)
        XCTAssertEqual(identical.hammingDistance, 0)
        XCTAssertEqual(identical.changedTiles, 0)

        let changed = differ.evaluate(image: checkerboard)
        XCTAssertTrue(changed.changed)
        XCTAssertGreaterThan(changed.hammingDistance, 0)
        XCTAssertGreaterThan(changed.changedTiles, 0)

        differ.reset()
        let afterReset = differ.evaluate(image: checkerboard)
        XCTAssertTrue(afterReset.changed)
    }

    func testAudioSilenceDetectorFlagsPermissionDeniedZeroBuffers() {
        XCTAssertEqual(AudioSilenceDetector.peakAmplitude(in: [0, 0, -0.0001, 0.0002]), 0.0002, accuracy: 0.00001)
        XCTAssertEqual(AudioSilenceDetector.peakAmplitude(in: [0.1, -0.75, 0.4]), 0.75, accuracy: 0.00001)

        XCTAssertFalse(AudioSilenceDetector.isLikelyPermissionDeniedOrSilent(peakAmplitude: 0.0, callbacksReceived: 5))
        XCTAssertFalse(AudioSilenceDetector.isLikelyPermissionDeniedOrSilent(peakAmplitude: 0.0, callbacksReceived: 19))
        XCTAssertTrue(AudioSilenceDetector.isLikelyPermissionDeniedOrSilent(peakAmplitude: 0.0, callbacksReceived: 20))
        XCTAssertTrue(AudioSilenceDetector.isLikelyPermissionDeniedOrSilent(peakAmplitude: 0.0005, callbacksReceived: 50))
        XCTAssertFalse(AudioSilenceDetector.isLikelyPermissionDeniedOrSilent(peakAmplitude: 0.05, callbacksReceived: 50))
    }
}
