import AppKit
import NotchCore
import SwiftUI

// The platform of a build beside the notch, as a mark instead of a word, so the wing has room for the time.
// iOS is the system's Apple symbol; Android has no system symbol, so its robot's head is drawn here.

extension SessionFile.Build.Platform {
    /// The mark in the notch's wing, in the given colour role.
    func glyph(tint: TintRole) -> ActivityGlyph {
        switch self {
        case .iOS: .symbol("apple.logo", tint: tint)
        case .android: .image(AndroidRobot.image(tint: tint))
        }
    }
}

/// The Android robot's head, as in Android's logo since 2019, without the word (the Android robot is reproduced or
/// modified from work created and shared by Google and used according to terms described in the Creative Commons 3.0
/// Attribution License), drawn once per colour role.
enum AndroidRobot {
    /// One image per colour role, made once: the wing compares images by identity, so a new one each reading would
    /// read as a change.
    private static let images: [TintRole: SendableImage] = Dictionary(
        uniqueKeysWithValues: TintRole.allCases.map { ($0, SendableImage(draw(NSColor(tint: $0).cgColor))) }
    )

    static func image(tint: TintRole) -> SendableImage { images[tint]! }

    /// 80×80 pixels, shown at 20×20 points so the thin antennae stay crisp. Laid out in units of the head's radius,
    /// 13 points wide in all: the optical size of the 14 pt Apple symbol beside it. Core Graphics' origin is the
    /// bottom left.
    static func draw(_ colour: CGColor) -> CGImage {
        let side: CGFloat = 80
        let context = CGContext(
            data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let r: CGFloat = 26
        // The head and antennae are 1.13 radii tall: centre them.
        let base = CGPoint(x: side / 2, y: (side - 1.13 * r) / 2)
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: base.x + x * r, y: base.y + y * r) }
        context.setFillColor(colour)
        context.setStrokeColor(colour)
        // The head: the top half of a circle, flat side down.
        context.move(to: at(-1, 0))
        context.addArc(center: base, radius: r, startAngle: .pi, endAngle: 0, clockwise: true)
        context.closePath()
        context.fillPath()
        // The antennae: thin, from inside the head, up and out.
        context.setLineWidth(0.075 * r)
        context.setLineCap(.round)
        context.move(to: at(-0.42, 0.77)); context.addLine(to: at(-0.64, 1.10))
        context.move(to: at(0.42, 0.77)); context.addLine(to: at(0.64, 1.10))
        context.strokePath()
        // The eyes, cut out of the head.
        context.setBlendMode(.clear)
        let eye = 0.08 * r
        for x in [-0.46, 0.46] {
            let centre = at(x, 0.38)
            context.fillEllipse(in: CGRect(x: centre.x - eye, y: centre.y - eye, width: 2 * eye, height: 2 * eye))
        }
        return context.makeImage()!
    }
}

private extension NSColor {
    convenience init(tint: TintRole) { self.init(tint.color) }
}
