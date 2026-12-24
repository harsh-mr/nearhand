#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a clean 1024x1024 Nearhand macOS app icon (.icns) using pure CoreGraphics + AppKit.
let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "dist/Nearhand.icns"
let outputURL = URL(fileURLWithPath: outputPath)
let iconsetURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("Nearhand-\(UUID().uuidString).iconset", isDirectory: true)

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }
    NSGraphicsContext.current = nsContext
    let ctx = nsContext.cgContext

    // macOS squircle padding (~10% inset)
    let inset = s * 0.09
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    // Deep midnight-indigo gradient
    let colors = [
        CGColor(red: 0.09, green: 0.13, blue: 0.28, alpha: 1.0),
        CGColor(red: 0.20, green: 0.25, blue: 0.62, alpha: 1.0),
        CGColor(red: 0.12, green: 0.56, blue: 0.72, alpha: 1.0),
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.55, 1.0]
    if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY),
            options: []
        )
    }

    // Subtle soft glow ring
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(max(1, s * 0.014))
    ctx.strokeEllipse(in: rect.insetBy(dx: rect.width * 0.18, dy: rect.height * 0.18))

    // Four-point spark emblem in center (local intelligence "near hand")
    let cx = rect.midX
    let cy = rect.midY
    let outer = rect.width * 0.27
    let inner = rect.width * 0.09
    let spark = CGMutablePath()
    spark.move(to: CGPoint(x: cx, y: cy + outer))
    spark.addQuadCurve(to: CGPoint(x: cx + outer, y: cy), control: CGPoint(x: cx + inner, y: cy + inner))
    spark.addQuadCurve(to: CGPoint(x: cx, y: cy - outer), control: CGPoint(x: cx + inner, y: cy - inner))
    spark.addQuadCurve(to: CGPoint(x: cx - outer, y: cy), control: CGPoint(x: cx - inner, y: cy - inner))
    spark.addQuadCurve(to: CGPoint(x: cx, y: cy + outer), control: CGPoint(x: cx - inner, y: cy + inner))
    spark.closeSubpath()

    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.04, color: CGColor(red: 0.05, green: 0.08, blue: 0.20, alpha: 0.45))
    ctx.setFillColor(CGColor(red: 0.97, green: 0.98, blue: 1.0, alpha: 1.0))
    ctx.addPath(spark)
    ctx.fillPath()

    // Small orbit dot representing local Mac memory orbiting close at hand
    let dotR = rect.width * 0.052
    let dotCenter = CGPoint(x: cx + rect.width * 0.22, y: cy + rect.height * 0.22)
    ctx.setFillColor(CGColor(red: 0.45, green: 0.94, blue: 0.88, alpha: 1.0))
    ctx.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))

    ctx.restoreGState()

    // Hairline inner bezel
    ctx.addPath(path)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
    ctx.setLineWidth(max(1, s * 0.008))
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let fm = FileManager.default
do {
    try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
    let sizes: [(String, Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]
    for (filename, px) in sizes {
        guard let png = renderIcon(size: px) else {
            fputs("Warning: failed to render \(filename)\n", stderr)
            exit(0)
        }
        try png.write(to: iconsetURL.appendingPathComponent(filename))
    }

    let iconutil = "/usr/bin/iconutil"
    guard fm.isExecutableFile(atPath: iconutil) else {
        print("iconutil not available; skipping .icns conversion.")
        try? fm.removeItem(at: iconsetURL)
        exit(0)
    }

    try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: iconutil)
    proc.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
    try proc.run()
    proc.waitUntilExit()
    try? fm.removeItem(at: iconsetURL)

    if proc.terminationStatus == 0 {
        print("Generated icon: \(outputURL.path)")
    } else {
        fputs("Warning: iconutil exited with status \(proc.terminationStatus); continuing without .icns\n", stderr)
    }
} catch {
    try? fm.removeItem(at: iconsetURL)
    fputs("Warning: icon generation failed (\(error.localizedDescription)); continuing.\n", stderr)
}
