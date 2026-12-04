import Foundation
import Synchronization

// Small text helpers for porting register.tsx's regular expressions. Each pattern is compiled once and kept, by its
// text and options: the readers run every few seconds with the same few dozen patterns. Character classes are spelt
// out (`[0-9]`, `[A-Za-z0-9_]`) where JavaScript's ASCII-only `\d` and `\w` matter, since ICU's are Unicode.

enum TextPattern {
    private struct Key: Hashable {
        var pattern: String
        var options: UInt
    }

    /// `NSRegularExpression` is immutable once made and safe to use from any thread; the lock guards the dictionary.
    private static let compiled = Mutex<[Key: NSRegularExpression]>([:])

    nonisolated static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = Key(pattern: pattern, options: options.rawValue)
        if let known = compiled.withLock({ $0[key] }) { return known }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        compiled.withLock { $0[key] = regex }
        return regex
    }

    /// The capture groups of the first match (index 0 is the whole match), or nil.
    nonisolated static func first(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [String?]? {
        all(pattern, in: text, options: options, limit: 1).first
    }

    /// The capture groups of every match, in order.
    nonisolated static func all(
        _ pattern: String, in text: String, options: NSRegularExpression.Options = [], limit: Int = .max
    ) -> [[String?]] {
        guard let regex = regex(pattern, options: options) else {
            assertionFailure("bad pattern \(pattern)")
            return []
        }
        let ns = text as NSString
        var found: [[String?]] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            found.append((0..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : ns.substring(with: range)
            })
            if found.count >= limit { break }
        }
        return found
    }

    nonisolated static func matches(_ pattern: String, _ text: String, options: NSRegularExpression.Options = []) -> Bool {
        first(pattern, in: text, options: options) != nil
    }

    /// `text.split('\n')`, empty lines kept.
    nonisolated static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// `squashName`: a package.json name without its scope, lowercased, letters and digits only.
    nonisolated static func squashName(_ projectName: String) -> String {
        var name = projectName.lowercased()
        if let scope = first(#"^@[^/]+/"#, in: name)?[0] { name.removeFirst(scope.count) }
        return asciiAlphanumerics(name)
    }

    /// `.replace(/[^a-z0-9]/g, '')` on an already lowercased string.
    nonisolated static func asciiAlphanumerics(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) }))
    }
}
