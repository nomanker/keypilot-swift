#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a crisp Apple HIG-proportioned macOS AppIcon (.icns) for KeyPilot.
// Modeled cleanly after Tether's icon pipeline.
// Usage: swift generate-icon.swift <output-icns-path> [optional-preview-png-path]

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: swift generate-icon.swift <output.icns> [preview.png]\n", stderr)
    exit(1)
}

let outputIcns = URL(fileURLWithPath: args[1])
let previewPng: URL? = args.count >= 3 ? URL(fileURLWithPath: args[2]) : nil

func cgColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, alpha])!
}

func renderIcon(size px: Int) -> CGImage {
    let s = CGFloat(px)
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Flip to top-left origin
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)

    let scale = s / 1024.0

    // 1. Apple macOS squircle bounds
    let inset = 100.0 * scale
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2.0, height: s - inset * 2.0)
    let cornerR = 186.0 * scale
    let squircle = CGPath(roundedRect: cardRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

    // Soft Dock drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18.0 * scale), blur: 34.0 * scale, color: cgColor(0x000000, alpha: 0.45))
    ctx.addPath(squircle)
    ctx.setFillColor(cgColor(0x0B0F17))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Deep obsidian-navy gradient
    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [cgColor(0x1D283A), cgColor(0x101724), cgColor(0x090D14)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: s * 0.5, y: cardRect.minY),
        end: CGPoint(x: s * 0.5, y: cardRect.maxY),
        options: []
    )

    // Cyan top-left glow + golden amber bottom-right glow (muscle-memory accent)
    let cyanGlow = CGGradient(
        colorsSpace: cs,
        colors: [cgColor(0x38BDF8, alpha: 0.28), cgColor(0x38BDF8, alpha: 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        cyanGlow,
        startCenter: CGPoint(x: 270 * scale, y: 260 * scale),
        startRadius: 10 * scale,
        endCenter: CGPoint(x: 270 * scale, y: 260 * scale),
        endRadius: 430 * scale,
        options: []
    )

    let amberGlow = CGGradient(
        colorsSpace: cs,
        colors: [cgColor(0xF59E0B, alpha: 0.28), cgColor(0xF59E0B, alpha: 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        amberGlow,
        startCenter: CGPoint(x: 750 * scale, y: 740 * scale),
        startRadius: 10 * scale,
        endCenter: CGPoint(x: 750 * scale, y: 740 * scale),
        endRadius: 420 * scale,
        options: []
    )

    // 2. Sculpted floating keycap
    let capRect = CGRect(x: 236 * scale, y: 244 * scale, width: 552 * scale, height: 536 * scale)
    let capPath = CGPath(roundedRect: capRect, cornerWidth: 112 * scale, cornerHeight: 112 * scale, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 32 * scale, color: cgColor(0x000000, alpha: 0.55))
    ctx.addPath(capPath)
    ctx.setFillColor(cgColor(0x162032))
    ctx.fillPath()
    ctx.restoreGState()

    // Keycap top surface gradient
    let innerCap = CGRect(x: 264 * scale, y: 266 * scale, width: 496 * scale, height: 472 * scale)
    let innerPath = CGPath(roundedRect: innerCap, cornerWidth: 88 * scale, cornerHeight: 88 * scale, transform: nil)
    ctx.saveGState()
    ctx.addPath(innerPath)
    ctx.clip()
    let capGrad = CGGradient(
        colorsSpace: cs,
        colors: [cgColor(0x223047), cgColor(0x131C2B)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        capGrad,
        start: CGPoint(x: innerCap.midX, y: innerCap.minY),
        end: CGPoint(x: innerCap.midX, y: innerCap.maxY),
        options: []
    )
    ctx.restoreGState()

    // Crisp keycap rim highlight
    ctx.saveGState()
    ctx.addPath(innerPath)
    ctx.setStrokeColor(cgColor(0x7DD3FC, alpha: 0.35))
    ctx.setLineWidth(4.0 * scale)
    ctx.strokePath()
    ctx.restoreGState()

    // 3. Draw crisp golden Command/Target reticle symbol inside keycap
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx

    let symbolFont = NSFont.systemFont(ofSize: 270 * scale, weight: .semibold)
    let symbolAttrs: [NSAttributedString.Key: Any] = [
        .font: symbolFont,
        .foregroundColor: NSColor(calibratedRed: 0.99, green: 0.82, blue: 0.34, alpha: 1.0)
    ]
    let cmdStr = "⌘" as NSString
    let cmdSize = cmdStr.size(withAttributes: symbolAttrs)
    cmdStr.draw(
        at: CGPoint(
            x: innerCap.midX - cmdSize.width * 0.5,
            y: innerCap.midY - cmdSize.height * 0.52
        ),
        withAttributes: symbolAttrs
    )

    // 4. Muscle-memory golden hint pill badge floating at top-right of keycap ("★F")
    let pillRect = CGRect(x: 618 * scale, y: 196 * scale, width: 204 * scale, height: 118 * scale)
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 34 * scale, cornerHeight: 34 * scale, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 20 * scale, color: cgColor(0x000000, alpha: 0.5))
    ctx.addPath(pillPath)
    ctx.setFillColor(cgColor(0xF59E0B))
    ctx.fillPath()
    ctx.restoreGState()

    let pillFont = NSFont.monospacedSystemFont(ofSize: 64 * scale, weight: .heavy)
    let pillAttrs: [NSAttributedString.Key: Any] = [
        .font: pillFont,
        .foregroundColor: NSColor(calibratedRed: 0.08, green: 0.06, blue: 0.02, alpha: 1.0)
    ]
    let pillStr = "★F" as NSString
    let pillSize = pillStr.size(withAttributes: pillAttrs)
    pillStr.draw(
        at: CGPoint(
            x: pillRect.midX - pillSize.width * 0.5,
            y: pillRect.midY - pillSize.height * 0.52
        ),
        withAttributes: pillAttrs
    )

    NSGraphicsContext.restoreGraphicsState()

    // Outer subtle squircle border
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(cgColor(0xFFFFFF, alpha: 0.14))
    ctx.setLineWidth(3.0 * scale)
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    try data.write(to: url)
}

let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("KeyPilotIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, filename) in specs {
    let img = renderIcon(size: px)
    try savePNG(img, to: tempDir.appendingPathComponent(filename))
    if px == 1024, let previewPng {
        try FileManager.default.createDirectory(at: previewPng.deletingLastPathComponent(), withIntermediateDirectories: true)
        try savePNG(img, to: previewPng)
    }
}

try FileManager.default.createDirectory(at: outputIcns.deletingLastPathComponent(), withIntermediateDirectories: true)
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tempDir.path, "-o", outputIcns.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Generated \(outputIcns.path)")
