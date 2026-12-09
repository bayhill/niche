import AppKit
import CoreGraphics

/// Twelve wallpapers of our own for the device pictures' screens, drawn in code: soft blues and purples, no green, red
/// or orange, so a screen never reads as a status. Seven for phones, five for tablets. Each device keeps one, chosen
/// from its id, so the same phone always wears the same wallpaper.
enum Wallpaper: CaseIterable {
    case dusk, lagoon, orchid, halo, horizon, haze, aurora, glacier, crest, marbles, drift, sweep

    static let phones: [Wallpaper] = [.dusk, .lagoon, .orchid, .halo, .horizon, .haze, .aurora]
    static let tablets: [Wallpaper] = [.glacier, .crest, .marbles, .drift, .sweep]

    /// The wallpaper for a device, from its kind's set by a hash of its id that does not change between launches
    /// (Swift's own `hashValue` does).
    static func `for`(id: String, tablet: Bool) -> Wallpaper {
        let set = tablet ? tablets : phones
        let sum = id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF }
        return set[sum % set.count]
    }

    /// The wallpaper drawn once at a small size, which is all a device picture's screen needs.
    @MainActor var image: CGImage? {
        if let known = Self.cache[self] { return known }
        let drawn = Self.tablets.contains(self) ? draw(width: 150, height: 200) : draw(width: 120, height: 260)
        Self.cache[self] = drawn
        return drawn
    }

    @MainActor private static var cache: [Wallpaper: CGImage] = [:]

    /// The wallpaper as on a device that is asleep: its own colours gone grey and dark, so a device not live reads
    /// at a glance, yet keeps its look and stays lighter than its black frame.
    @MainActor var asleep: CGImage? {
        if let known = Self.asleepCache[self] { return known }
        guard let source = image,
              let context = CGContext(
                  data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: source.width * 4,
                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: source.width * source.height * 4)
        for i in stride(from: 0, to: source.width * source.height * 4, by: 4) {
            let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
            // Mostly grey, a trace of its own colour left, at about a third of its brightness, over a dim floor.
            let luma = 0.299 * r + 0.587 * g + 0.114 * b
            func asleep(_ own: Double) -> UInt8 { UInt8(min(255, 34 + (luma * 0.85 + own * 0.15) * 0.32)) }
            pixels[i] = asleep(r)
            pixels[i + 1] = asleep(g)
            pixels[i + 2] = asleep(b)
        }
        let drawn = context.makeImage()
        Self.asleepCache[self] = drawn
        return drawn
    }

    @MainActor private static var asleepCache: [Wallpaper: CGImage] = [:]

    private func draw(width: Int, height: Int) -> CGImage? {
        guard let canvas = Canvas(width, height) else { return nil }
        switch self {
        case .dusk: Self.dusk(canvas)
        case .lagoon: Self.lagoon(canvas)
        case .orchid: Self.orchid(canvas)
        case .halo: Self.halo(canvas)
        case .horizon: Self.horizon(canvas)
        case .haze: Self.haze(canvas)
        case .aurora: Self.aurora(canvas)
        case .glacier: Self.glacier(canvas)
        case .crest: Self.crest(canvas)
        case .marbles: Self.marbles(canvas)
        case .drift: Self.drift(canvas)
        case .sweep: Self.sweep(canvas)
        }
        return canvas.ctx.makeImage()
    }

    // MARK: The twelve

    /// Soft indigo with a rose bloom and a pale diagonal veil.
    private static func dusk(_ c: Canvas) {
        c.linear([(0, rgb(0x4A46A6)), (0.55, rgb(0x6654BE)), (1, rgb(0x4C449E))], from: (0.2, 0), to: (0.8, 1))
        c.glow(0x8A78F0, at: (0.15, 0.22), radius: 0.42, alpha: 0.60)
        c.glow(0xE8A0D0, at: (0.92, 0.58), radius: 0.40, alpha: 0.70)
        c.glow(0xFAD0E6, at: (0.80, 0.66), radius: 0.17, alpha: 0.60)
        c.glow(0x6A9AF0, at: (0.10, 0.95), radius: 0.36, alpha: 0.60)
        c.ctx.saveGState()
        c.ctx.translateBy(x: 0.5 * c.w, y: 0.47 * c.h)
        c.ctx.rotate(by: -0.62)
        let band = gradient([(0, rgb(0xE4DCFF, 0)), (0.5, rgb(0xE8E0FF, 0.36)), (1, rgb(0xE4DCFF, 0))])
        c.ctx.clip(to: CGRect(x: -c.h, y: -0.11 * c.h, width: 2 * c.h, height: 0.22 * c.h))
        c.ctx.drawLinearGradient(band, start: CGPoint(x: 0, y: -0.11 * c.h), end: CGPoint(x: 0, y: 0.11 * c.h), options: [])
        c.ctx.restoreGState()
    }

    /// Mid-blue water under a pale glow, with three translucent wave ridges, each lit along its crest.
    private static func lagoon(_ c: Canvas) {
        c.linear([(0, rgb(0x3F6CA8)), (0.5, rgb(0x4F86BC)), (1, rgb(0x4478B0))], from: (0.5, 0), to: (0.5, 1))
        c.glow(0xA4E0F0, at: (0.78, 0.14), radius: 0.36, alpha: 0.50)
        c.glow(0xE4F6FA, at: (0.80, 0.12), radius: 0.11, alpha: 0.60)
        c.glow(0x7C94DC, at: (0.10, 0.40), radius: 0.36, alpha: 0.40)
        let layers: [(base: CGFloat, amp: CGFloat, cycles: CGFloat, phase: CGFloat, tilt: CGFloat, top: UInt32, bottom: UInt32)] = [
            (0.46, 0.034, 0.9, 0.10, -0.10, 0x8CC8E8, 0x4F86BC),
            (0.63, 0.036, 0.8, 0.55, 0.12, 0xA0DCEC, 0x5698C4),
            (0.80, 0.030, 1.0, 0.25, -0.08, 0xCDF0F6, 0x6CB0D0),
        ]
        for l in layers {
            let path = CGMutablePath()
            path.move(to: c.pt(-0.05, 1.05))
            for i in 0...80 {
                let x = -0.05 + 1.1 * CGFloat(i) / 80
                let y = l.base + l.tilt * (x - 0.5) + l.amp * sin((x * l.cycles + l.phase) * 2 * .pi)
                    + l.amp * 0.35 * sin((x * l.cycles * 2.3 + l.phase * 1.7) * 2 * .pi)
                path.addLine(to: c.pt(x, y))
            }
            path.addLine(to: c.pt(1.05, 1.05))
            path.closeSubpath()
            c.sheet(path, [(0, rgb(l.top, 0.92)), (1, rgb(l.bottom, 0.30))], from: (0.5, l.base - 0.05),
                    to: (0.5, l.base + 0.36), shadow: 0.04, shadowAlpha: 0.16)
        }
    }

    /// Mauve ground with three translucent petals fanning from the lower left, each lit at its tip.
    private static func orchid(_ c: Canvas) {
        c.linear([(0, rgb(0x744C96)), (0.6, rgb(0x8E60AC)), (1, rgb(0x70488E))], from: (0, 0), to: (1, 1))
        c.glow(0xB890D8, at: (0.85, 0.12), radius: 0.42, alpha: 0.50)
        c.glow(0x8C74C8, at: (0.05, 0.55), radius: 0.38, alpha: 0.40)
        let origin: (CGFloat, CGFloat) = (-0.12, 1.06)
        let petals: [(angle: CGFloat, length: CGFloat, width: CGFloat, tip: UInt32, base: UInt32)] = [
            (0.16, 0.86, 0.20, 0xC4A0DC, 0x8A5CAC),
            (1.30, 0.70, 0.19, 0xDCB0DC, 0x9C68B4),
            (0.72, 0.86, 0.21, 0xF8E0EA, 0xC890C4),
        ]
        for p in petals {
            let length = p.length * c.h, width = p.width * c.h
            let leaf = CGMutablePath()
            leaf.move(to: .zero)
            leaf.addCurve(to: CGPoint(x: 0, y: -length), control1: CGPoint(x: width, y: -length * 0.15),
                          control2: CGPoint(x: width, y: -length * 0.85))
            leaf.addCurve(to: .zero, control1: CGPoint(x: -width, y: -length * 0.85),
                          control2: CGPoint(x: -width, y: -length * 0.15))
            var turn = CGAffineTransform(translationX: origin.0 * c.w, y: origin.1 * c.h).rotated(by: p.angle)
            guard let path = leaf.copy(using: &turn) else { continue }
            let tip = (origin.0 + sin(p.angle) * p.length * c.h / c.w, origin.1 - cos(p.angle) * p.length)
            c.sheet(path, [(0, rgb(p.tip, 0.95)), (1, rgb(p.base, 0.40))], from: tip, to: origin, shadow: 0.05,
                    shadowAlpha: 0.18)
        }
    }

    /// Slate blue with four translucent ice shards fanning from beyond the top right, lit where they meet.
    private static func glacier(_ c: Canvas) {
        c.linear([(0, rgb(0x4C6096)), (0.5, rgb(0x6078B0)), (1, rgb(0x485C90))], from: (0.1, 0), to: (0.9, 1))
        c.glow(0xA898F0, at: (0.18, 0.80), radius: 0.42, alpha: 0.45)
        let apex = c.pt(1.12, -0.08)
        let shards: [(angle: CGFloat, spread: CGFloat, near: UInt32, far: UInt32)] = [
            (2.06, 0.22, 0x9CB8E8, 0x5874B0),
            (2.40, 0.22, 0xB4D0F4, 0x6484C0),
            (2.72, 0.20, 0xE4F0FC, 0x8CA4DC),
            (3.00, 0.14, 0xCCC4F6, 0x8C84D0),
        ]
        let reach = 1.9 * c.h
        for s in shards {
            let path = CGMutablePath()
            path.move(to: apex)
            path.addLine(to: CGPoint(x: apex.x + cos(s.angle - s.spread) * reach, y: apex.y + sin(s.angle - s.spread) * reach))
            path.addLine(to: CGPoint(x: apex.x + cos(s.angle + s.spread) * reach, y: apex.y + sin(s.angle + s.spread) * reach))
            path.closeSubpath()
            let far = CGPoint(x: apex.x + cos(s.angle) * reach * 0.70, y: apex.y + sin(s.angle) * reach * 0.70)
            c.sheet(path, [(0, rgb(s.near, 0.92)), (1, rgb(s.far, 0.35))],
                    from: (apex.x / c.w, apex.y / c.h), to: (far.x / c.w, far.y / c.h), shadow: 0.04, shadowAlpha: 0.16)
        }
        c.glow(0xFFFFFF, at: (0.88, 0.08), radius: 0.22, alpha: 0.30)
    }

    /// Cobalt blue with three broad translucent rings spreading from a light core low on the left.
    private static func halo(_ c: Canvas) {
        c.linear([(0, rgb(0x4254AE)), (0.6, rgb(0x586CC6)), (1, rgb(0x4658B0))], from: (0.7, 0), to: (0.3, 1))
        c.glow(0x98B0F4, at: (0.30, 0.70), radius: 0.55, alpha: 0.45)
        let centre = c.pt(0.30, 0.70)
        let rings: [(radius: CGFloat, alpha: CGFloat)] = [(0.58, 0.30), (0.39, 0.48), (0.20, 0.72)]
        for r in rings {
            let radius = r.radius * c.h
            let circle = CGPath(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius,
                                                  height: 2 * radius), transform: nil)
            let ring = circle.copy(strokingWithWidth: 0.085 * c.h, lineCap: .butt, lineJoin: .round, miterLimit: 10)
            c.sheet(ring, [(0, rgb(0xE4ECFF, r.alpha)), (1, rgb(0x9CB4F0, r.alpha * 0.45))], from: (0.10, 0.70 - r.radius),
                    to: (0.50, 0.70 + r.radius), shadow: 0.04, shadowAlpha: 0.14)
        }
        c.glow(0xFFFFFF, at: (0.30, 0.70), radius: 0.10, alpha: 0.65)
    }

    /// Dusty rose sky with two great pale domes rising from the bottom edge, the nearer one lit along its rim.
    private static func horizon(_ c: Canvas) {
        c.linear([(0, rgb(0x8E5A94)), (0.6, rgb(0xB074A4)), (1, rgb(0x9A6098))], from: (0.3, 0), to: (0.7, 1))
        c.glow(0xE8B4D8, at: (0.80, 0.16), radius: 0.42, alpha: 0.50)
        let domes: [(x: CGFloat, y: CGFloat, radius: CGFloat, rim: UInt32, deep: UInt32, alpha: CGFloat)] = [
            (0.05, 1.08, 0.66, 0xE0B0D8, 0xA870A8, 0.62),
            (0.62, 1.10, 0.50, 0xFCE8F0, 0xCC90BC, 0.95),
        ]
        for d in domes {
            let radius = d.radius * c.h
            let centre = c.pt(d.x, d.y)
            let path = CGPath(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius,
                                                height: 2 * radius), transform: nil)
            c.sheet(path, [(0, rgb(d.rim, d.alpha)), (1, rgb(d.deep, d.alpha * 0.35))], from: (d.x, d.y - d.radius),
                    to: (d.x, 1.0), shadow: 0.05, shadowAlpha: 0.16)
        }
    }

    /// Periwinkle easing to lilac, with an ice-blue bloom high on the right and a pale veil falling to the right.
    private static func haze(_ c: Canvas) {
        c.linear([(0, rgb(0x6A82CA)), (0.5, rgb(0x8686D2)), (1, rgb(0xA68ED0))], from: (0.7, 0), to: (0.3, 1))
        c.glow(0xA8E0F4, at: (0.88, 0.20), radius: 0.42, alpha: 0.80)
        c.glow(0xE8F8FC, at: (0.80, 0.16), radius: 0.16, alpha: 0.65)
        c.glow(0xD8A8E4, at: (0.08, 0.90), radius: 0.40, alpha: 0.60)
        c.glow(0x5C74C8, at: (0.05, 0.30), radius: 0.34, alpha: 0.50)
        c.ctx.saveGState()
        c.ctx.translateBy(x: 0.5 * c.w, y: 0.58 * c.h)
        c.ctx.rotate(by: 0.70)
        let band = gradient([(0, rgb(0xEEF0FF, 0)), (0.5, rgb(0xF2F2FF, 0.40)), (1, rgb(0xEEF0FF, 0))])
        c.ctx.clip(to: CGRect(x: -c.h, y: -0.14 * c.h, width: 2 * c.h, height: 0.28 * c.h))
        c.ctx.drawLinearGradient(band, start: CGPoint(x: 0, y: -0.14 * c.h), end: CGPoint(x: 0, y: 0.14 * c.h), options: [])
        c.ctx.restoreGState()
    }

    /// Blue-leaning teal hung with two broad drapes of pale light, each bright along one wavy edge and fading across.
    private static func aurora(_ c: Canvas) {
        c.linear([(0, rgb(0x347A9A)), (0.5, rgb(0x4690AE)), (1, rgb(0x38809E))], from: (0.5, 0), to: (0.5, 1))
        c.glow(0x8CC8E0, at: (0.5, 1.0), radius: 0.45, alpha: 0.40)
        let drapes: [(edge: CGFloat, sway: CGFloat, phase: CGFloat, reach: CGFloat, pale: UInt32, deep: UInt32)] = [
            (0.10, 0.10, 0.00, 0.62, 0xD8F4F8, 0x7CC0D8),
            (0.56, 0.09, 0.45, 0.70, 0xDCDCFA, 0x8CA4DC),
        ]
        for d in drapes {
            let path = CGMutablePath()
            path.move(to: c.pt(1.2, -0.05))
            for i in 0...40 {
                let y = -0.05 + 1.1 * CGFloat(i) / 40
                path.addLine(to: c.pt(d.edge + d.sway * sin((y * 0.9 + d.phase) * 2 * .pi), y))
            }
            path.addLine(to: c.pt(1.2, 1.05))
            path.closeSubpath()
            c.sheet(path, [(0, rgb(d.pale, 0.72)), (1, rgb(d.deep, 0.10))], from: (d.edge - 0.05, 0.5),
                    to: (d.edge + d.reach, 0.5), shadow: 0.05, shadowAlpha: 0.14)
        }
    }

    /// Soft violet with two great translucent swells rolling across, each lit along its ridge.
    private static func crest(_ c: Canvas) {
        c.linear([(0, rgb(0x6648AA)), (0.5, rgb(0x7A5ABE)), (1, rgb(0x6244A2))], from: (0.2, 0), to: (0.8, 1))
        c.glow(0xB096EC, at: (0.20, 0.12), radius: 0.48, alpha: 0.45)
        let swells: [(left: CGFloat, one: (CGFloat, CGFloat), two: (CGFloat, CGFloat), right: CGFloat, ridge: UInt32,
                      deep: UInt32)] = [
            (0.62, (0.30, 0.20), (0.62, 0.64), 0.30, 0xC4A6E8, 0x8862C8),
            (0.72, (0.34, 0.98), (0.66, 0.34), 0.78, 0xF6E0F4, 0xC49CDC),
        ]
        for s in swells {
            let path = CGMutablePath()
            path.move(to: c.pt(-0.1, 1.2))
            path.addLine(to: c.pt(-0.1, s.left))
            path.addCurve(to: c.pt(1.1, s.right), control1: c.pt(s.one.0, s.one.1), control2: c.pt(s.two.0, s.two.1))
            path.addLine(to: c.pt(1.1, 1.2))
            path.closeSubpath()
            let top = min(s.left, s.right) - 0.12
            c.sheet(path, [(0, rgb(s.ridge, 0.95)), (1, rgb(s.deep, 0.32))], from: (0.5, top), to: (0.5, top + 0.62),
                    shadow: 0.05, shadowAlpha: 0.16)
        }
    }

    /// Blue-grey slate with three big glassy discs overlapping: periwinkle, pale sky blue and soft pink.
    private static func marbles(_ c: Canvas) {
        c.linear([(0, rgb(0x586890)), (0.5, rgb(0x6C7CA8)), (1, rgb(0x54628C))], from: (0, 0), to: (1, 1))
        c.glow(0xA4B4E0, at: (0.5, 0.5), radius: 0.60, alpha: 0.40)
        let discs: [(x: CGFloat, y: CGFloat, radius: CGFloat, top: UInt32, bottom: UInt32)] = [
            (0.66, 0.30, 0.29, 0xC0BAF4, 0x8480D0),
            (0.30, 0.52, 0.27, 0xCCECF8, 0x7CB0DC),
            (0.66, 0.76, 0.29, 0xF8D4F0, 0xC890D0),
        ]
        for d in discs {
            let radius = d.radius * c.h
            let centre = c.pt(d.x, d.y)
            let path = CGPath(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius,
                                                height: 2 * radius), transform: nil)
            c.sheet(path, [(0, rgb(d.top, 0.92)), (1, rgb(d.bottom, 0.42))], from: (d.x - 0.20, d.y - d.radius),
                    to: (d.x + 0.20, d.y + d.radius), shadow: 0.06, shadowAlpha: 0.18)
        }
    }

    /// Soft indigo with two big rounded glass panes, tilted and overlapping: ice blue behind, blush pink in front.
    private static func drift(_ c: Canvas) {
        c.linear([(0, rgb(0x4E56A6)), (0.5, rgb(0x6268BC)), (1, rgb(0x4A509E))], from: (0, 1), to: (1, 0))
        c.glow(0x9498E4, at: (0.85, 0.15), radius: 0.48, alpha: 0.42)
        let panes: [(x: CGFloat, y: CGFloat, turn: CGFloat, lit: UInt32, deep: UInt32)] = [
            (0.34, 0.34, -0.38, 0xC8ECF8, 0x7CA8DC),
            (0.70, 0.70, -0.20, 0xF8D6F0, 0xBC90D4),
        ]
        let side = 0.58 * c.h, corner = 0.15 * c.h
        for p in panes {
            var turn = CGAffineTransform(translationX: p.x * c.w, y: p.y * c.h).rotated(by: p.turn)
            let rect = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
            let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: &turn)
            c.sheet(path, [(0, rgb(p.lit, 0.92)), (1, rgb(p.deep, 0.36))], from: (p.x - 0.25, p.y - 0.30),
                    to: (p.x + 0.25, p.y + 0.30), shadow: 0.06, shadowAlpha: 0.18)
        }
    }

    /// Dusty rose parted by two great curved sheets sweeping down to the right, pale blush then lilac.
    private static func sweep(_ c: Canvas) {
        c.linear([(0, rgb(0x8A5890)), (0.5, rgb(0xA66EA2)), (1, rgb(0x86548C))], from: (0, 0), to: (1, 1))
        c.glow(0xDCA8D4, at: (0.16, 0.80), radius: 0.46, alpha: 0.42)
        let sheets: [(top: CGFloat, one: (CGFloat, CGFloat), two: (CGFloat, CGFloat), bottom: CGFloat, lit: UInt32,
                      deep: UInt32)] = [
            (0.08, (0.78, 0.28), (0.16, 0.70), 0.82, 0xFBE6F0, 0xC890BC),
            (0.50, (1.05, 0.26), (0.62, 0.60), 1.22, 0xE6D4F6, 0xA48CCC),
        ]
        for s in sheets {
            let path = CGMutablePath()
            path.move(to: c.pt(1.2, -0.1))
            path.addLine(to: c.pt(s.top, -0.1))
            path.addCurve(to: c.pt(s.bottom, 1.1), control1: c.pt(s.one.0, s.one.1), control2: c.pt(s.two.0, s.two.1))
            path.addLine(to: c.pt(1.2, 1.1))
            path.closeSubpath()
            let middle = (s.top + 3 * s.one.0 + 3 * s.two.0 + s.bottom) / 8
            c.sheet(path, [(0, rgb(s.lit, 0.92)), (1, rgb(s.deep, 0.26))], from: (middle - 0.08, 0.5),
                    to: (middle + 0.62, 0.5), shadow: 0.06, shadowAlpha: 0.16)
        }
    }
}

// MARK: Drawing helpers

private let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

private func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

private func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: srgb, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}

/// A bitmap in unit coordinates: x 0...1 left to right, y 0...1 top to bottom.
private struct Canvas {
    let ctx: CGContext
    let w: CGFloat, h: CGFloat

    init?(_ width: Int, _ height: Int) {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        self.ctx = ctx
        w = CGFloat(width)
        h = CGFloat(height)
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1)
    }

    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }

    func linear(_ stops: [(CGFloat, CGColor)], from a: (CGFloat, CGFloat), to b: (CGFloat, CGFloat)) {
        ctx.drawLinearGradient(gradient(stops), start: pt(a.0, a.1), end: pt(b.0, b.1),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// A soft glow fading to clear; its radius a fraction of the height.
    func glow(_ hex: UInt32, at c: (CGFloat, CGFloat), radius r: CGFloat, alpha: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: c.0 * w, y: c.1 * h)
        let g = gradient([(0, rgb(hex, alpha)), (0.45, rgb(hex, alpha * 0.55)), (1, rgb(hex, 0))])
        ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: r * h, options: [])
        ctx.restoreGState()
    }

    /// A path filled with a gradient, with a soft shadow so the layers separate.
    func sheet(_ path: CGPath, _ stops: [(CGFloat, CGColor)], from a: (CGFloat, CGFloat), to b: (CGFloat, CGFloat),
               shadow: CGFloat, shadowAlpha: CGFloat) {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: shadow * h, color: rgb(0x000010, shadowAlpha))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(path)
        ctx.clip()
        linear(stops, from: a, to: b)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}
