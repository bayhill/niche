import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// A QR code of a short text, drawn with CoreImage's generator: dark modules on light, with the four-module light
/// margin a camera needs to find it.
enum QRCode {
    /// One context for every code: making one is costly, and a context is safe to share across threads.
    private static let context = CIContext()

    /// The code at `scale` pixels per module; `nil` if the generator fails (a text too long for a code).
    static func image(for text: String, scale: CGFloat = 8) -> CGImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(text.utf8)
        generator.correctionLevel = "M"
        guard let code = generator.outputImage else { return nil }
        // The generator leaves a one-module light margin; stretching its edge widens that to four.
        let margined = code.clampedToExtent().cropped(to: code.extent.insetBy(dx: -3, dy: -3))
        let scaled = margined.samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(scaled, from: scaled.extent)
    }
}
