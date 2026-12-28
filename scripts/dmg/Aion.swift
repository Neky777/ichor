// Render a Finder backdrop at both native scales. Finder supplies the two icons and labels.
import AppKit

let mark = NSImage(contentsOfFile: "brand/aion/Mark.png")!
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let w = 660, h = 400

func draw(_ scale: Int) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w * scale,
        pixelsHigh: h * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let g = context.cgContext
    let center = CGFloat(w) / 2
    // A shallow arc with a thin illuminated edge along the foot of the window.
    let radius: CGFloat = 1240
    let origin = CGPoint(x: center, y: 49 - radius)
    let rim = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        colors: [NSColor.black.cgColor,
                 NSColor(srgbRed: 0.09, green: 0.066, blue: 0.041, alpha: 1).cgColor,
                 NSColor(srgbRed: 0.27, green: 0.19, blue: 0.10, alpha: 1).cgColor,
                 NSColor(srgbRed: 0.43, green: 0.33, blue: 0.20, alpha: 1).cgColor,
                 NSColor(srgbRed: 0.42, green: 0.30, blue: 0.16, alpha: 1).cgColor,
                 NSColor(srgbRed: 0.12, green: 0.089, blue: 0.058, alpha: 1).cgColor,
                 NSColor(srgbRed: 0.023, green: 0.024, blue: 0.034, alpha: 1).cgColor] as CFArray,
        locations: [0, 0.305, 0.328, 0.333, 0.338, 0.40, 1])!
    g.drawRadialGradient(rim, startCenter: origin, startRadius: radius - 60,
        endCenter: origin, endRadius: radius + 120, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    g.setStrokeColor(NSColor(srgbRed: 1, green: 0.86, blue: 0.62, alpha: 1).cgColor)
    g.setLineWidth(1)
    g.strokeEllipse(in: CGRect(x: center - radius, y: 49 - 2 * radius, width: radius * 2, height: radius * 2))
    let shade = NSColor(srgbRed: 0.023, green: 0.024, blue: 0.034, alpha: 1)
    NSGradient(colors: [shade, shade.withAlphaComponent(0), shade])!
        .draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: 0)

    context.imageInterpolation = .high
    mark.draw(in: NSRect(x: center - 54, y: 270, width: 108, height: 108))
    let name = NSAttributedString(string: "ICHOR", attributes: [
        .font: NSFont.systemFont(ofSize: 16, weight: .bold),
        .foregroundColor: NSColor.white, .kern: 5.0])
    name.draw(at: NSPoint(x: center - (name.size().width - 5) / 2, y: 242))

    // Finder uses black text over a custom image, even in dark mode.
    // These sit behind the real localized filenames, including a visible .app suffix.
    let silver = NSGradient(starting: NSColor(white: 0.84, alpha: 1),
        ending: NSColor(white: 0.74, alpha: 1))!
    for x: CGFloat in [168, 492] {
        let plate = NSRect(x: x - 56, y: 86, width: 112, height: 25)
        silver.draw(in: NSBezierPath(roundedRect: plate, xRadius: 7, yRadius: 7), angle: -90)
    }

    let arrow = NSBezierPath()
    arrow.lineWidth = 2.5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: center - 25, y: 170))
    arrow.line(to: NSPoint(x: center + 25, y: 170))
    arrow.move(to: NSPoint(x: center + 13, y: 182))
    arrow.line(to: NSPoint(x: center + 25, y: 170))
    arrow.line(to: NSPoint(x: center + 13, y: 158))
    NSColor(srgbRed: 1, green: 0.855, blue: 0.56, alpha: 1).setStroke()
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let file = scale == 1 ? "Aion.png" : "Aion@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(file))
}

try draw(1)
try draw(2)
