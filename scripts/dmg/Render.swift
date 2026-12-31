// Make Finder's 1× and 2× backgrounds with the same type as the welcome sheet.
// Finder supplies both draggable icons and their localized labels.
import AppKit

let canvas = NSSize(width: 768, height: 512)
let middle = canvas.width / 2
let ink = NSColor(srgbRed: 0.04, green: 0.13, blue: 0.32, alpha: 1)
let cobalt = NSColor(srgbRed: 0.055, green: 0.28, blue: 0.78, alpha: 1)

func centered(_ text: String, font: NSFont, tracking: CGFloat, fromTop y: CGFloat) {
    let line = NSAttributedString(string: text, attributes: [
        .font: font, .kern: tracking, .foregroundColor: ink
    ])
    let size = line.size()
    line.draw(at: NSPoint(x: round(middle - size.width / 2), y: round(canvas.height - y - size.height / 2)))
}

func drawArrow() {
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: middle + x, y: canvas.height - 222 + y) }
    let body = NSBezierPath()
    body.move(to: p(-65, 3))
    body.curve(to: p(15, 3), controlPoint1: p(-37, -16), controlPoint2: p(-20, 4))
    body.line(to: p(53, 2))
    body.line(to: p(53, -2))
    body.line(to: p(15, -3))
    body.curve(to: p(-65, 3), controlPoint1: p(-19, -2), controlPoint2: p(-36, -25))
    body.close()
    let sky = NSColor(srgbRed: 0.0, green: 0.63, blue: 1.0, alpha: 1)
    NSGradient(colors: [sky, cobalt, cobalt])?.draw(in: body, angle: 0)
    let head = NSBezierPath()
    head.move(to: p(38, 16))
    head.line(to: p(54, 0))
    head.line(to: p(38, -16))
    head.lineWidth = 4.5
    head.lineJoinStyle = .round
    head.lineCapStyle = .round
    cobalt.setStroke()
    head.stroke()
}

func render(_ image: NSImage, scale: Int, to output: URL) throws {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width) * scale,
                                        pixelsHigh: Int(canvas.height) * scale, bitsPerSample: 8,
                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { throw CocoaError(.coderInvalidValue) }
    bitmap.size = canvas
    guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.coderInvalidValue) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    image.draw(in: NSRect(origin: .zero, size: canvas))
    let base = NSFont.systemFont(ofSize: 48, weight: .semibold)
    let serif = base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 48) }
    centered("Thinspace", font: serif ?? base, tracking: -1.7, fromTop: 71)
    centered("Drag Thinspace to Applications to install.", font: .systemFont(ofSize: 17, weight: .medium),
             tracking: -0.22, fromTop: 118)
    drawArrow()
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output)
}

guard CommandLine.arguments.count == 3, let image = NSImage(contentsOfFile: CommandLine.arguments[1]) else {
    throw CocoaError(.fileReadCorruptFile)
}
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try render(image, scale: 1, to: destination.appendingPathComponent("Install.png"))
try render(image, scale: 2, to: destination.appendingPathComponent("Install@2x.png"))
