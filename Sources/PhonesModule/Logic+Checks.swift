import Foundation

// What a session file, or a phone's own list, may hand a command line: an app id is used only when it has the shape
// of one, so nothing it carries can read as an option or more than one argument.

extension PhonesLogic {
    /// An Android package: segments of letters, digits and underscores joined by dots, at least two, the first
    /// starting with a letter.
    public nonisolated static func isAndroidPackage(_ name: String) -> Bool {
        TextPattern.isWhole(#"[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+"#, name)
    }

    /// An iOS bundle id: letters, digits, dots and hyphens, starting with a letter or digit (never `-`).
    public nonisolated static func isBundleID(_ id: String) -> Bool {
        TextPattern.isWhole(#"[A-Za-z0-9][A-Za-z0-9.-]*"#, id)
    }

    /// A port an app server may listen on, or `nil`.
    nonisolated static func serverPort(_ port: Int?) -> Int? {
        port.flatMap { serverPortRange.contains($0) ? $0 : nil }
    }

    /// Whether `path` is `folder` or inside it (trailing slashes ignored).
    nonisolated static func isPath(_ path: String, within folder: String) -> Bool {
        let path = trimmedPath(path), folder = trimmedPath(folder)
        guard !path.isEmpty, !folder.isEmpty else { return false }
        return path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/")
    }
}

extension TextPattern {
    /// The pattern matches all of `text`; unlike `^…$`, a trailing newline is not let through.
    nonisolated static func isWhole(_ pattern: String, _ text: String) -> Bool {
        guard let regex = regex(pattern) else { return false }
        let length = (text as NSString).length
        guard let match = regex.firstMatch(in: text, options: [.anchored], range: NSRange(location: 0, length: length)) else {
            return false
        }
        return match.range.length == length
    }
}
