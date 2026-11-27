// Draws the Derust app icon: a broom that sweeps rust flakes away.
// Usage: swift scripts/make-icon.swift <out.png>   (writes a 1024x1024 PNG)
import AppKit

let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

// Background tile, inset to the macOS icon grid (824 pt content in 1024).
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
ctx.addPath(tilePath)
ctx.setFillColor(rgb(0xC9532A))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let background = CGGradient(colorsSpace: nil, colors: [rgb(0xF08A4B), rgb(0xB23E1C)] as CFArray,
                            locations: [0, 1])!
ctx.drawLinearGradient(background, start: CGPoint(x: 0, y: tile.maxY),
                       end: CGPoint(x: 0, y: tile.minY), options: [])

// Rust flakes, swept to the lower left.
let flakes: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [  // x, y, size, alpha
    (238, 262, 46, 0.95), (312, 214, 30, 0.85), (196, 340, 26, 0.75),
    (370, 270, 20, 0.6), (262, 404, 16, 0.5), (420, 214, 14, 0.45),
]
for (x, y, s, a) in flakes {
    ctx.saveGState()
    ctx.translateBy(x: x, y: y)
    ctx.rotate(by: (x + y).truncatingRemainder(dividingBy: 1.2) - 0.6)
    ctx.addPath(CGPath(roundedRect: CGRect(x: -s / 2, y: -s / 2, width: s, height: s),
                       cornerWidth: s * 0.25, cornerHeight: s * 0.25, transform: nil))
    ctx.setFillColor(rgb(0x6E1F0B, a))
    ctx.fillPath()
    ctx.restoreGState()
}

// The broom, tilted so the head points to the lower right.
ctx.translateBy(x: 490, y: 590)
ctx.rotate(by: .pi / 4.2)
ctx.setShadow(offset: CGSize(width: 10, height: -14), blur: 24, color: rgb(0x5A1606, 0.45))

// Handle.
ctx.addPath(CGPath(roundedRect: CGRect(x: -26, y: -40, width: 52, height: 400),
                   cornerWidth: 26, cornerHeight: 26, transform: nil))
ctx.setFillColor(rgb(0xFFF4E6))
ctx.fillPath()

// Bristle head: a trapezoid that widens toward the floor.
let head = CGMutablePath()
head.move(to: CGPoint(x: -70, y: -60))
head.addLine(to: CGPoint(x: 70, y: -60))
head.addLine(to: CGPoint(x: 150, y: -330))
head.addQuadCurve(to: CGPoint(x: -150, y: -330), control: CGPoint(x: 0, y: -350))
head.closeSubpath()
ctx.addPath(head)
ctx.setFillColor(rgb(0xFFD98A))
ctx.fillPath()

ctx.setShadow(offset: .zero, blur: 0, color: nil)
// Bristle lines.
ctx.setStrokeColor(rgb(0xD9A441))
ctx.setLineWidth(9)
ctx.setLineCap(.round)
for i in -3...3 {
    let t = CGFloat(i) / 3
    ctx.move(to: CGPoint(x: t * 50, y: -120))
    ctx.addLine(to: CGPoint(x: t * 118, y: -318))
}
ctx.strokePath()

// Binding band.
ctx.addPath(CGPath(roundedRect: CGRect(x: -84, y: -96, width: 168, height: 60),
                   cornerWidth: 18, cornerHeight: 18, transform: nil))
ctx.setFillColor(rgb(0x7A2A12))
ctx.fillPath()
ctx.restoreGState()

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try! rep.representation(using: .png, properties: [:])!.write(to: out)
