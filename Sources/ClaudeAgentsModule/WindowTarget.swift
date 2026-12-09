import Foundation

/// One editor window running the Claude Code extension, from `~/.claude/ide/<port>.lock`. Only the fields used
/// here are kept; the lock's auth token is never read into memory beyond the JSON parse.
public struct IDEWindowLock: Sendable, Equatable {
    /// The extension's local server, from the file name.
    public var port: UInt16
    /// The editor's app process (the one `ProcessAncestry` finds), shared by all its windows.
    public var pid: Int32
    public var workspaceFolders: [String]

    public init(port: UInt16, pid: Int32, workspaceFolders: [String]) {
        self.port = port; self.pid = pid; self.workspaceFolders = workspaceFolders
    }

    /// `fileName` is `<port>.lock`; anything else, or a body without a pid and folders, is not a lock.
    public static func parse(_ data: Data, fileName: String) -> IDEWindowLock? {
        guard fileName.hasSuffix(".lock"), let port = UInt16(fileName.dropLast(5)),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pid = (json["pid"] as? NSNumber)?.int32Value, pid > 1,
              let folders = json["workspaceFolders"] as? [String]
        else { return nil }
        return IDEWindowLock(port: port, pid: pid, workspaceFolders: folders)
    }
}

/// Reads the lock folder; a missing folder is no locks.
public struct IDELockReader: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func read() -> [IDEWindowLock] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard url.pathExtension == "lock", let data = try? Data(contentsOf: url) else { return nil }
            return IDEWindowLock.parse(data, fileName: url.lastPathComponent)
        }
    }
}

/// Pure decisions about which window belongs to a session.
public enum WindowTarget {
    /// The folder to hand the editor so that it focuses the window already showing it, or `nil` when no lock proves
    /// such a window exists (the editor would then open a new one).
    ///
    /// A lock counts when it belongs to the host app, its server still answers (a window that closed without
    /// removing its lock does not), and it has exactly one folder: an editor focuses a window only for the folder or
    /// workspace file it was opened with, so one folder of a multi-root window would open a new window. The cwd must
    /// be that folder or inside it; the deepest folder wins.
    public static func editorFolder(cwd: String, hostPID: Int32, locks: [IDEWindowLock], isListening: (UInt16) -> Bool) -> String? {
        let path = normalised(cwd)
        guard !path.isEmpty else { return nil }
        let candidates = locks.compactMap { lock -> (folder: String, port: UInt16)? in
            guard lock.pid == hostPID, lock.workspaceFolders.count == 1 else { return nil }
            let folder = normalised(lock.workspaceFolders[0])
            guard folder.count > 1, path == folder || path.hasPrefix(folder + "/") else { return nil }
            return (folder, lock.port)
        }
        return candidates.sorted { $0.folder.count > $1.folder.count }.first { isListening($0.port) }?.folder
    }

    /// What a folder's `.git` is: nothing, a repository's own folder, or a linked worktree's file ("gitdir: …").
    public enum GitEntry: Sendable, Equatable { case none, folder, file(String) }

    /// The main checkout a linked worktree belongs to: its `.git` file points into `<main>/.git/worktrees/<name>`.
    /// Walks up from `cwd` to the first folder with a `.git`; `nil` when that is a repository's own (no worktree), or
    /// there is none. Lets a session that moved into a worktree find the editor window of the project it came from.
    public static func mainCheckout(of cwd: String, git: (String) -> GitEntry) -> String? {
        var dir = normalised(cwd)
        while !dir.isEmpty, dir != "/" {
            switch git(dir) {
            case .folder: return nil
            case .file(let text):
                guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
                var target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                if !target.hasPrefix("/") { target = dir + "/" + target }
                guard let marker = target.range(of: "/.git/worktrees/") else { return nil }
                let main = normalised(String(target[..<marker.lowerBound]))
                return main.isEmpty || main == dir ? nil : main
            case .none:
                dir = URL(filePath: dir).deletingLastPathComponent().path(percentEncoded: false)
                dir = normalised(dir)
            }
        }
        return nil
    }

    /// `GitEntry` as the disk has it.
    public static func gitEntry(_ dir: String) -> GitEntry {
        let path = dir + "/.git"
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return .none }
        if isFolder.boolValue { return .folder }
        return (try? String(contentsOfFile: path, encoding: .utf8)).map { .file($0) } ?? .none
    }

    /// The index of the one window whose title names the folder as a whole segment ("file — folder — App"), or `nil`
    /// when none or several do. A prefix is not a match: "app" does not name "app-worktrees".
    public static func windowIndex(titles: [String?], folder: String) -> Int? {
        let name = URL(filePath: normalised(folder)).lastPathComponent
        guard !name.isEmpty, name != "/" else { return nil }
        let hits = titles.indices.filter { i in
            guard let title = titles[i] else { return false }
            return segments(of: title).contains(name)
        }
        return hits.count == 1 ? hits[0] : nil
    }

    /// Title parts split on the separators editors and terminals use.
    static func segments(of title: String) -> [String] {
        var parts = [title]
        for separator in [" \u{2014} ", " \u{2013} ", " - "] {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// An absolute, standardised path without a trailing slash; empty for anything else.
    static func normalised(_ path: String) -> String {
        guard path.hasPrefix("/") else { return "" }
        let standard = URL(filePath: path).standardizedFileURL.path(percentEncoded: false)
        return standard.count > 1 && standard.hasSuffix("/") ? String(standard.dropLast()) : standard
    }
}

/// The Claude Code extension's link that reveals a session's own tab in the editor window that receives it.
public enum ExtensionLink {
    /// URL schemes of the editors known to route `<scheme>://anthropic.claude-code/...` to the extension.
    static let schemes: [String: String] = [
        "com.microsoft.VSCode": "vscode",
        "com.microsoft.VSCodeInsiders": "vscode-insiders",
        "com.todesktop.230313mzl4w4u92": "cursor",
    ]

    /// `nil` for an unknown editor or a session id that is not a UUID. Never carries a prompt.
    public static func url(bundleID: String?, sessionID: String) -> URL? {
        guard let bundleID, let scheme = schemes[bundleID], UUID(uuidString: sessionID) != nil else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "anthropic.claude-code"
        components.path = "/open"
        components.queryItems = [URLQueryItem(name: "session", value: sessionID)]
        return components.url
    }
}
