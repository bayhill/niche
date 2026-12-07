import AppKit

/// Niche's menu-bar icon: the n of the app icon, drawn in one colour as a template image, so the
/// menu bar tints it for light and dark bars and for a highlighted item. The amber light of the app
/// icon becomes a solid dot standing in the arch.
///
/// The shapes are the app icon's own, from the n and light layers of `Resources/AppIcon.icon` on
/// their 1024-unit grid, so the two always match. Drawn in code rather than shipped as an asset, so
/// it stays sharp at every scale and needs no resource bundle.
public enum MenuBarGlyph {
    /// The canvas, in points: the height of a square status item's image.
    public static let size = NSSize(width: 18, height: 18)

    /// How tall and wide the n stands on the canvas, in points; it is square.
    static let height: CGFloat = 15

    /// The n's bounds on the icon's grid: 522.24 units square, centred on (512, 512).
    static let span: CGFloat = 522.24
    static let centre = CGPoint(x: 512, y: 512)

    public static func image() -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            let place = NSAffineTransform()
            place.translateX(by: size.width / 2, yBy: size.height / 2)
            place.scale(by: height / span)
            place.translateX(by: -centre.x, yBy: -centre.y)
            place.concat()

            NSColor.black.setFill()
            n().fill()
            // The light, standing in the niche.
            NSBezierPath(ovalIn: NSRect(x: 512 - 66.56, y: 709.12 - 66.56, width: 133.12, height: 133.12)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Niche"
        return image
    }

    /// The n layer's path: two legs under an arch, its outer radius 261.12 and inner radius 128.
    private static func n() -> NSBezierPath {
        let arch = NSPoint(x: 512, y: 509.44)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 250.88, y: 775.68))
        path.line(to: NSPoint(x: 250.88, y: 509.44))
        path.appendArc(withCenter: arch, radius: 261.12, startAngle: 180, endAngle: 0, clockwise: false)
        path.line(to: NSPoint(x: 773.12, y: 775.68))
        path.line(to: NSPoint(x: 640, y: 775.68))
        path.line(to: NSPoint(x: 640, y: 509.44))
        path.appendArc(withCenter: arch, radius: 128, startAngle: 0, endAngle: 180, clockwise: true)
        path.line(to: NSPoint(x: 384, y: 775.68))
        path.close()
        return path
    }
}
