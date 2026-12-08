import Foundation

/// One merge on main's first-parent line: a pull request, as GitHub records it.
public struct Merge: Sendable, Equatable, Identifiable {
    public var id: String { commit }
    public var commit: String
    /// The merged branch's tip: the merge's second parent.
    public var mergedTip: String
    /// What the pull request was called.
    public var title: String

    public init(commit: String, mergedTip: String, title: String) {
        self.commit = commit; self.mergedTip = mergedTip; self.title = title
    }
}

/// Reads `git log` output in `MergeLog.format`.
///
/// GitHub writes a pull request's merge as "Merge pull request #N from owner/branch", with the pull request's title as
/// the first line of the body. So the title is the body's first non-empty line, and the subject only when the body is
/// empty (a merge made by hand).
enum MergeLog {
    /// Commit, parents, subject and body, separated by unit separators; each record ends with a record separator.
    static let format = "--format=%H%x1f%P%x1f%s%x1f%b%x1e"

    static func parse(_ text: String) -> [Merge] {
        text.split(separator: "\u{1e}").compactMap { record in
            let fields = record.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 4 else { return nil }
            let commit = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let parents = fields[1].split(separator: " ").map(String.init)
            guard !commit.isEmpty, parents.count >= 2 else { return nil }
            let body = fields[3...].joined(separator: "\u{1f}")
            return Merge(commit: commit, mergedTip: parents[1], title: title(subject: fields[2], body: body))
        }
    }

    static func title(subject: String, body: String) -> String {
        let firstLine = body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return firstLine ?? subject.trimmingCharacters(in: .whitespaces)
    }
}
