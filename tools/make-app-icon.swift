import AppKit

// Reach's icon, in the Enamel direction: a sign-green field, the white
// keyline a real enamel sign has, and one walked route painted across it in
// the signature yellow. No hexagons: the hexagons are the counting system,
// not the thing the app is about.
let size = 1024.0
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
rep.size = NSSize(width: size, height: size)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
guard let ctx = NSGraphicsContext.current?.cgContext else { exit(1) }

func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF)/255, green: CGFloat((hex >> 8) & 0xFF)/255,
            blue: CGFloat(hex & 0xFF)/255, alpha: a)
}

// The field. A shade lighter at the top, the way porcelain enamel catches
// the light; not a gradient for its own sake.
let field = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [rgb(0x15664E).cgColor, rgb(0x0B4232).cgColor] as CFArray,
                       locations: [0, 1])!
ctx.drawLinearGradient(field, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])

// The keyline, inset like a street sign's.
let inset = size * 0.085
let keyline = NSBezierPath(roundedRect: NSRect(x: inset, y: inset,
                                               width: size - inset * 2, height: size - inset * 2),
                           xRadius: size * 0.075, yRadius: size * 0.075)
keyline.lineWidth = size * 0.028
rgb(0xFFFFFF, 0.92).setStroke()
keyline.stroke()

// The route: one walk, turning corners like a street grid does.
let route = NSBezierPath()
let p: [(Double, Double)] = [
    (0.22, 0.26), (0.22, 0.52), (0.46, 0.52), (0.46, 0.74), (0.78, 0.74),
]
route.move(to: NSPoint(x: p[0].0 * size, y: p[0].1 * size))
for point in p.dropFirst() { route.line(to: NSPoint(x: point.0 * size, y: point.1 * size)) }
route.lineWidth = size * 0.085
route.lineCapStyle = .round
route.lineJoinStyle = .round
// Sign lettering white for ground already walked. Yellow means one thing
// in Reach — something new — so it is kept for the end of the line.
rgb(0xF4F1E6).setStroke()
route.stroke()

let fresh = NSBezierPath()
fresh.move(to: NSPoint(x: 0.56 * size, y: 0.74 * size))
fresh.line(to: NSPoint(x: 0.78 * size, y: 0.74 * size))
fresh.lineWidth = size * 0.085
fresh.lineCapStyle = .round
rgb(0xF2B705).setStroke()
fresh.stroke()

NSGraphicsContext.restoreGraphicsState()
if let data = rep.representation(using: .png, properties: [:]) {
    try? data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
