// Draws the app icon: a neon constellation on a black squircle. Run: swift assets/make-icon.swift <out.png>
import AppKit

let size = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let g = NSGraphicsContext.current!.cgContext
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

// macOS icon grid: 824pt body inset 100pt, continuous corners.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
g.saveGState()
g.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.5))
g.addPath(squircle); g.setFillColor(rgb(0x030307)); g.fillPath()
g.restoreGState()
g.saveGState(); g.addPath(squircle); g.clip()
let space = CGColorSpaceCreateDeviceRGB()
g.drawRadialGradient(CGGradient(colorsSpace: space, colors: [rgb(0x0b1a2e), rgb(0x030307)] as CFArray, locations: [0, 1])!,
                     startCenter: CGPoint(x: 512, y: 560), startRadius: 0, endCenter: CGPoint(x: 512, y: 560), endRadius: 520, options: [])
// faint background stars
var seed: UInt64 = 7
func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }
for _ in 0..<70 { let s = 2 + rnd() * 3; g.setFillColor(rgb(0x9fefff, 0.15 + rnd() * 0.35)); g.fill(CGRect(x: 100 + rnd() * 824, y: 100 + rnd() * 824, width: s, height: s)) }

let stars: [(CGPoint, UInt32, CGFloat)] = [
    (CGPoint(x: 512, y: 500), 0x00f0ff, 64), (CGPoint(x: 300, y: 690), 0x7b61ff, 30), (CGPoint(x: 720, y: 735), 0xff2a6d, 26),
    (CGPoint(x: 770, y: 420), 0xfcee0a, 24), (CGPoint(x: 290, y: 330), 0x39ff88, 22), (CGPoint(x: 560, y: 245), 0x00f0ff, 20),
]
g.setLineCap(.round)
for (i, j) in [(0, 1), (0, 2), (0, 3), (0, 4), (0, 5), (1, 4), (2, 3), (3, 5)] {
    g.setStrokeColor(rgb(stars[i == 0 ? j : i].1, 0.55)); g.setLineWidth(5)
    g.move(to: stars[i].0); g.addLine(to: stars[j].0); g.strokePath()
}
for (p, c, r) in stars {
    g.drawRadialGradient(CGGradient(colorsSpace: space, colors: [rgb(c, 0.55), rgb(c, 0)] as CFArray, locations: [0, 1])!,
                         startCenter: p, startRadius: 0, endCenter: p, endRadius: r * 3.4, options: [])
    let d = CGMutablePath(); d.move(to: CGPoint(x: p.x, y: p.y + r)); d.addLine(to: CGPoint(x: p.x + r, y: p.y))
    d.addLine(to: CGPoint(x: p.x, y: p.y - r)); d.addLine(to: CGPoint(x: p.x - r, y: p.y)); d.closeSubpath()
    g.addPath(d); g.setFillColor(rgb(c)); g.fillPath()
    g.setFillColor(rgb(0xffffff, 0.9)); g.fill(CGRect(x: p.x - r * 0.28, y: p.y - r * 0.28, width: r * 0.56, height: r * 0.56))
}
// magenta lock-on reticle around the core star
let c = stars[0].0, s: CGFloat = 112, l: CGFloat = 38
g.setStrokeColor(rgb(0xff2a6d)); g.setLineWidth(9); g.setLineCap(.square)
g.setShadow(offset: .zero, blur: 18, color: rgb(0xff2a6d, 0.8))
for (sx, sy) in [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)] as [(CGFloat, CGFloat)] {
    let x = c.x + sx * s, y = c.y + sy * s
    g.move(to: CGPoint(x: x - sx * l, y: y)); g.addLine(to: CGPoint(x: x, y: y)); g.addLine(to: CGPoint(x: x, y: y - sy * l))
}
g.strokePath()
g.restoreGState()
// thin cyan rim
g.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
g.setStrokeColor(rgb(0x00f0ff, 0.28)); g.setLineWidth(3); g.strokePath()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
