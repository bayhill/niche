// Draws the Niche app icon and writes a 1024×1024 PNG.  Usage: swift scripts/make-icon.swift <out.png>
//
// It is the flat fallback: bundle.sh prefers Resources/AppIcon.icon, the same icon made in Icon Composer with macOS 26's
// glass, and uses the .icns this writes only without it. Keep the two in step.
//
// The mark is a lowercase n whose arch is a niche, with a small amber light standing in it. It is drawn on a 100-unit
// tile, the whole icon body, then placed on the macOS icon grid.
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
    rgb(CGFloat(v >> 16 & 0xFF) / 255, CGFloat(v >> 8 & 0xFF) / 255, CGFloat(v & 0xFF) / 255, a)
}

// macOS icon grid: 824 pt body centred on a 1024 canvas.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

/// A point on the 100-unit tile, measured from its top left, in the canvas's bottom-left coordinates.
func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: body.minX + x * body.width / 100, y: body.maxY - y * body.height / 100) }
let unit = body.width / 100

let ink = hex(0x161616), stone = hex(0xECE7DF), amber = 0xFFB547 as UInt32

// Drop shadow under the body.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
ctx.addPath(bodyPath); ctx.setFillColor(ink); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()

// Background: the near-black, a shade lighter at the top, as the system's own gradient fill does.
let bg = CGGradient(colorsSpace: space, colors: [hex(0x202020), hex(0x161616), hex(0x111111)] as CFArray, locations: [0, 0.5, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])

// The glyph's box runs from the arch's top (26.5) to the baseline (78); this centres it on the tile.
let dy: CGFloat = 50 - (26.5 + 78) / 2

// The n: two stems and a round arch, stroked.
let n = CGMutablePath()
n.move(to: p(31, 78 + dy))
n.addLine(to: p(31, 52 + dy))
n.addArc(center: p(50, 52 + dy), radius: 19 * unit, startAngle: .pi, endAngle: 0, clockwise: true)
n.addLine(to: p(69, 78 + dy))
ctx.addPath(n); ctx.setStrokeColor(stone); ctx.setLineWidth(13 * unit); ctx.setLineCap(.butt); ctx.strokePath()

// The light: a soft glow, then the lamp itself, resting on the baseline between the stems.
let glowCentre = p(50, 70.6 + dy)
let glow = CGGradient(colorsSpace: space, colors: [hex(amber, 0.4), hex(amber, 0.12), hex(amber, 0)] as CFArray,
                      locations: [0, 0.5, 1])!
ctx.drawRadialGradient(glow, startCenter: glowCentre, startRadius: 0, endCenter: glowCentre, endRadius: 12.7 * unit, options: [])
let lamp = p(50, 71.5 + dy), r = 6.5 * unit
ctx.setFillColor(hex(amber)); ctx.fillEllipse(in: CGRect(x: lamp.x - r, y: lamp.y - r, width: 2 * r, height: 2 * r))

// Top-edge highlight on the body.
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(rgb(1, 1, 1, 0.10)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
