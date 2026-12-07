import AppKit
import Testing
@testable import NotchUI

@Suite("Menu-bar glyph")
@MainActor
struct MenuBarGlyphTests {
    @Test func isATemplateOnTheStatusItemSquare() {
        let image = MenuBarGlyph.image()
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
    }

    /// Points are on the 18 pt canvas, from its top-left corner.
    @Test func archesOverAnOpenNicheWithTheLightStandingInIt() throws {
        let ink = try Ink(MenuBarGlyph.image())
        #expect(ink.at(9, 3.3), "the top of the arch")
        #expect(ink.at(3.4, 14.4), "the left leg")
        #expect(ink.at(14.6, 14.4), "the right leg")
        #expect(!ink.at(9, 6.4), "the niche under the arch")
        #expect(ink.at(9, 14.7), "the light")
        #expect(!ink.at(6.2, 14.7), "between the light and the left leg")
        #expect(!ink.at(9, 1.0), "above the arch")
        #expect(!ink.at(9, 16.9), "below the light")
    }
}

/// The glyph drawn at 4× into a bitmap, read for ink by point.
private struct Ink {
    let rep: NSBitmapImageRep
    static let scale: CGFloat = 4

    init(_ image: NSImage) throws {
        let side = Int(image.size.width * Self.scale)
        rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
    }

    func at(_ x: CGFloat, _ y: CGFloat) -> Bool {
        let alpha = rep.colorAt(x: Int(x * Self.scale), y: Int(y * Self.scale))?.alphaComponent ?? 0
        return alpha > 0.5
    }
}
