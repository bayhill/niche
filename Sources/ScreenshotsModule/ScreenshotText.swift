import CoreGraphics
import Foundation
import Vision

/// What reading a screenshot for its text found.
public enum RecognizedText: Sendable, Equatable {
    case text(String)
    /// The picture was read and holds no text.
    case noText
    /// The file could not be opened or decoded (gone, or its folder not allowed).
    case unreadable
}

/// Reads the text in a screenshot, on the device. Injected so tests and fixtures never read a real screenshot.
public protocol ScreenshotTextRecognizing: Sendable {
    /// Runs off the main actor, and only when the user chose Copy Text.
    func text(in url: URL) async -> RecognizedText
}

/// Vision's text recognition, run on a background task. Nothing leaves the Mac.
public struct VisionTextRecognizer: ScreenshotTextRecognizing {
    public init() {}

    public func text(in url: URL) async -> RecognizedText {
        await Task.detached(priority: .userInitiated) { Self.recognize(url) }.value
    }

    /// The request and its handler live and die on the calling thread; only the text comes back.
    nonisolated static func recognize(_ url: URL) -> RecognizedText {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(url: url).perform([request])
        } catch {
            return .unreadable
        }
        let lines = (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { TextLine(text: $0.string, box: observation.boundingBox) }
        }
        let text = TextLine.joined(lines)
        return text.isEmpty ? .noText : .text(text)
    }
}

/// Finds no text and reads nothing. For fixtures.
struct NoTextRecognizer: ScreenshotTextRecognizing {
    func text(in url: URL) async -> RecognizedText { .noText }
}

/// One line Vision found, with its box in the picture: 0 to 1 on both axes, the origin at the bottom left.
nonisolated struct TextLine: Equatable, Sendable {
    let text: String
    let box: CGRect

    /// The lines in reading order: rows from the top, and the pieces of one row (a label and its value, two
    /// columns) from the left, joined by a space. Rows are joined by line breaks. A piece belongs to a row when its
    /// middle lies within half a line's height of the row's first piece.
    static func joined(_ lines: [TextLine]) -> String {
        let pieces = lines
            .map { TextLine(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), box: $0.box) }
            .filter { !$0.text.isEmpty }
            .sorted { $0.box.midY > $1.box.midY }
        var rows: [[TextLine]] = []
        for piece in pieces {
            if let first = rows.last?.first, abs(first.box.midY - piece.box.midY) <= min(first.box.height, piece.box.height) / 2 {
                rows[rows.count - 1].append(piece)
            } else {
                rows.append([piece])
            }
        }
        return rows
            .map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }
            .joined(separator: "\n")
    }
}
