import CoreGraphics
import CoreText
import Foundation
import NotchCoreTesting
import Testing
@testable import ScreenshotsModule

@Suite("Screenshots: text")
struct TextTests {
    /// Reading order: rows from the top, a row's pieces from the left; whatever order Vision reports them in.
    @Test func linesAreJoinedInReadingOrder() {
        func line(_ text: String, x: CGFloat, y: CGFloat, height: CGFloat = 0.04) -> TextLine {
            TextLine(text: text, box: CGRect(x: x, y: y, width: 0.2, height: height))
        }
        let lines = [
            line("Total", x: 0.1, y: 0.2),
            line("€42", x: 0.6, y: 0.21),
            line("Invoice", x: 0.1, y: 0.8),
            line("  ", x: 0.1, y: 0.5),
            line(" Due today ", x: 0.1, y: 0.5),
        ]
        #expect(TextLine.joined(lines) == "Invoice\nDue today\nTotal €42")
        #expect(TextLine.joined([]) == "")
        // Lines further apart than half their height are separate rows.
        #expect(TextLine.joined([line("b", x: 0, y: 0.47), line("a", x: 0.5, y: 0.5)]) == "a\nb")
    }

    /// On a picture this test draws into a temporary folder: never a real screenshot.
    @Test func visionReadsTheTextInAPicture() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "niche-text-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let words = try TestImage.write(Self.picture(of: "Niche 2048"), to: dir.appending(path: "words.png"))
        guard case .text(let text) = await VisionTextRecognizer().text(in: words) else {
            Issue.record("no text found")
            return
        }
        #expect(text.lowercased().contains("niche") && text.contains("2048"))

        let blank = try TestImage.write(TestImage.solid(width: 400, height: 200, red: 1, green: 1, blue: 1), to: dir.appending(path: "blank.png"))
        #expect(await VisionTextRecognizer().text(in: blank) == .noText)
        #expect(await VisionTextRecognizer().text(in: dir.appending(path: "gone.png")) == .unreadable)
    }

    /// Black text on white, large enough to read.
    static func picture(of text: String) throws -> CGImage {
        let width = 800, height = 200
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 72, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ])
        context.textPosition = CGPoint(x: 40, y: 70)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        return try #require(context.makeImage())
    }
}
