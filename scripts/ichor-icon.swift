// Draws the ICHOR app icon set with CoreGraphics and AppKit.
// Usage: swift scripts/ichor-icon.swift /path/to/ICHOR.iconset

import AppKit
import CoreGraphics
import Foundation

private let canvas: CGFloat = 1024
private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

private let outputs: [(name: String, pixels: Int)] = [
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

private func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [
        CGFloat((hex >> 16) & 0xff) / 255,
        CGFloat((hex >> 8) & 0xff) / 255,
        CGFloat(hex & 0xff) / 255,
        alpha,
    ])!
}

private func gray(_ value: CGFloat, alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [value, value, value, alpha])!
}

private func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: stops)!
}

// Top-left based 1024-unit design space mapped onto a square bitmap.
private func bitmapContext(pixels: Int) -> CGContext {
    let scale = CGFloat(pixels) / canvas
    let context = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: 0, y: canvas)
    context.scaleBy(x: 1, y: -1)
    context.setShouldAntialias(true)
    context.setAllowsAntialiasing(true)
    return context
}

// Apple's 824-point rounded square centered in the 1024-point canvas.
private let tile = CGPath(
    roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
    cornerWidth: 185.4,
    cornerHeight: 185.4,
    transform: nil
)

// CoreGraphics shadows use device-space blur and offsets, so convert the
// design-space values for each raster instead of letting small icons muddy.
private func drawTile(_ context: CGContext, scale: CGFloat) {
    // Soft contact shadow into the transparent margin.
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -14 * scale),
        blur: 28 * scale,
        color: gray(0, alpha: 0.38)
    )
    context.addPath(tile)
    context.setFillColor(color(0x0b0c0e))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tile)
    context.clip()

    // Rich neutral near-black, lit from above.
    context.drawLinearGradient(
        gradient([color(0x1d1e21), color(0x131416), color(0x08090a)], [0, 0.48, 1]),
        start: CGPoint(x: 512, y: 100),
        end: CGPoint(x: 512, y: 924),
        options: []
    )

    // A restrained halo seats the light glyph in the dark field.
    context.drawRadialGradient(
        gradient(
            [gray(0.22, alpha: 0.42), gray(0.14, alpha: 0.16), gray(0.10, alpha: 0)],
            [0, 0.58, 1]
        ),
        startCenter: CGPoint(x: 512, y: 520),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: 520),
        endRadius: 430,
        options: []
    )

    // Subtle inset rim keeps the edge legible without a border.
    context.addPath(tile)
    context.setLineWidth(8)
    context.setStrokeColor(gray(1, alpha: 0.07))
    context.strokePath()
    context.addPath(tile)
    context.setLineWidth(2.5)
    context.setStrokeColor(gray(1, alpha: 0.08))
    context.strokePath()

    context.restoreGState()
}

// A tall teardrop with a pointed crown and a broad, round base.
private let droplet: CGPath = {
    let path = CGMutablePath()
    let cx: CGFloat = 512, top: CGFloat = 212, bottom: CGFloat = 804
    let half: CGFloat = 218, shoulder: CGFloat = 632

    path.move(to: CGPoint(x: cx, y: top))
    path.addCurve(
        to: CGPoint(x: cx + half, y: shoulder),
        control1: CGPoint(x: cx + 32, y: top + 92),
        control2: CGPoint(x: cx + half, y: top + 258)
    )
    path.addCurve(
        to: CGPoint(x: cx, y: bottom),
        control1: CGPoint(x: cx + half, y: bottom - 76),
        control2: CGPoint(x: cx + 130, y: bottom)
    )
    path.addCurve(
        to: CGPoint(x: cx - half, y: shoulder),
        control1: CGPoint(x: cx - 130, y: bottom),
        control2: CGPoint(x: cx - half, y: bottom - 76)
    )
    path.addCurve(
        to: CGPoint(x: cx, y: top),
        control1: CGPoint(x: cx - half, y: top + 258),
        control2: CGPoint(x: cx - 32, y: top + 92)
    )
    path.closeSubpath()
    return path
}()

// Four-point sparkle with gently concave arms.
private func sparkle(center: CGPoint, radiusX rx: CGFloat, radiusY ry: CGFloat, pinch: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let c = center
    path.move(to: CGPoint(x: c.x, y: c.y - ry))
    path.addQuadCurve(to: CGPoint(x: c.x + rx, y: c.y), control: CGPoint(x: c.x + pinch, y: c.y - pinch))
    path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + ry), control: CGPoint(x: c.x + pinch, y: c.y + pinch))
    path.addQuadCurve(to: CGPoint(x: c.x - rx, y: c.y), control: CGPoint(x: c.x - pinch, y: c.y + pinch))
    path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - ry), control: CGPoint(x: c.x - pinch, y: c.y - pinch))
    path.closeSubpath()
    return path
}

private func drawGlyph(_ context: CGContext, pixels: Int) {
    let slitCenter: CGFloat = 544
    let scale = CGFloat(pixels) / canvas

    // On the smallest rasters, hold the negative-space slit just above one
    // antialiased pixel so the mark stays crisp instead of washing out.
    let slitHeight = max(32, 0.72 / scale)
    let slit = CGPath(
        roundedRect: CGRect(x: 120, y: slitCenter - slitHeight / 2, width: 784, height: slitHeight),
        cornerWidth: slitHeight / 2,
        cornerHeight: slitHeight / 2,
        transform: nil
    )
    let star = sparkle(center: CGPoint(x: 512, y: slitCenter), radiusX: 60, radiusY: 84, pinch: 22)

    // Soft lift behind the glyph.
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -16 * scale),
        blur: 26 * scale,
        color: gray(0, alpha: 0.5)
    )
    context.addPath(droplet)
    context.setFillColor(color(0x060708))
    context.fillPath()
    context.restoreGState()

    // Draw into a transparency layer so clearing the slit and sparkle reveals
    // the lit tile underneath rather than erasing it.
    context.saveGState()
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.saveGState()
    context.addPath(droplet)
    context.clip()
    context.drawLinearGradient(
        gradient([color(0xfaf8f3), color(0xf2efe7), color(0xe4e0d5)], [0, 0.52, 1]),
        start: CGPoint(x: 512, y: 206),
        end: CGPoint(x: 512, y: 808),
        options: []
    )
    context.restoreGState()

    context.setBlendMode(.clear)
    context.addPath(slit)
    context.fillPath()
    context.addPath(star)
    context.fillPath()
    context.endTransparencyLayer()
    context.restoreGState()
}

private func pngData(pixels: Int) -> Data {
    let context = bitmapContext(pixels: pixels)
    drawTile(context, scale: CGFloat(pixels) / canvas)
    drawGlyph(context, pixels: pixels)
    let image = context.makeImage()!
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

private func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("ichor-icon: \(message)\n".utf8))
    exit(code)
}

let arguments = CommandLine.arguments
guard arguments.count == 2, !arguments[1].hasPrefix("-") else {
    fail("usage: swift scripts/ichor-icon.swift /path/to/ICHOR.iconset", code: 64)
}

let output = URL(fileURLWithPath: arguments[1], isDirectory: true)
let manager = FileManager.default
var isDirectory: ObjCBool = false
do {
    if manager.fileExists(atPath: output.path, isDirectory: &isDirectory) {
        guard isDirectory.boolValue else { fail("output path is not a directory: \(output.path)", code: 1) }
    } else {
        try manager.createDirectory(at: output, withIntermediateDirectories: true)
    }
    for item in outputs {
        try pngData(pixels: item.pixels).write(to: output.appendingPathComponent(item.name), options: .atomic)
    }
} catch {
    fail("cannot write iconset: \(error.localizedDescription)", code: 1)
}
