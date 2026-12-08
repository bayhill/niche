import Foundation
import Synchronization

/// Reads the automatic session title that Claude Code shows on a VS Code tab: the last
/// `{"type":"ai-title","aiTitle":…}` line of `~/.claude/projects/<slug>/<sessionId>.jsonl`.
///
/// Transcripts can be tens of megabytes, so only the tail is read, the whole file at most once per session (streamed,
/// keeping only the matching line), and a file is looked at again only when its size or modification date changed,
/// at most every `recheck`. Only the title is kept; no other transcript content is held or logged. Never writes.
/// Call it off the main actor.
public final class TranscriptTitleReader: Sendable {
    public let projects: URL
    let recheck: TimeInterval
    static let tailBytes = 256 * 1024
    static let maxLength = 80
    static let marker = Data(#""type":"ai-title""#.utf8)

    struct Entry: Sendable {
        var url: URL?
        var size: UInt64?
        var modified: Date?
        var title: String?
        var checkedAt: Date
        var scannedWhole = false
    }

    private struct State: Sendable {
        var entries: [String: Entry] = [:]
        var folders: [URL] = []
        var foldersListedAt: Date?
    }

    private let state = Mutex(State())

    public init(projects: URL, recheck: TimeInterval = 30) { self.projects = projects; self.recheck = recheck }

    /// The title for each session that has one. Sessions not asked for are forgotten.
    public func titles(for sessions: [(id: String, cwd: String)], now: Date) -> [String: String] {
        var out: [String: String] = [:]
        var kept: [String: Entry] = [:]
        for (id, cwd) in sessions where Self.isSafe(id) {
            let entry = refreshed(state.withLock { $0.entries[id] }, id: id, cwd: cwd, now: now)
            kept[id] = entry
            if let title = entry.title { out[id] = title }
        }
        state.withLock { $0.entries = kept }
        return out
    }

    /// The transcript found for a session `titles(for:now:)` was last asked about, if it has one.
    public func transcript(of id: String) -> URL? { state.withLock { $0.entries[id]?.url } }

    private func refreshed(_ cached: Entry?, id: String, cwd: String, now: Date) -> Entry {
        if let cached, now.timeIntervalSince(cached.checkedAt) < recheck { return cached }
        var entry = cached ?? Entry(checkedAt: now)
        entry.checkedAt = now
        if entry.url == nil || !FileManager.default.fileExists(atPath: entry.url!.path) {
            entry = Entry(url: locate(id: id, cwd: cwd, now: now), checkedAt: now)
        }
        guard let url = entry.url,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value
        else { return entry }
        let modified = attributes[.modificationDate] as? Date
        if entry.size == size, entry.modified == modified, entry.scannedWhole || entry.title != nil { return entry }
        let shrank = entry.size.map { size < $0 } ?? false
        entry.size = size; entry.modified = modified
        if let title = Self.lastTitle(inTailOf: url, size: size) {
            entry.title = title
        } else if !entry.scannedWhole || shrank {
            entry.title = Self.lastTitle(scanning: url)
            entry.scannedWhole = true
        }
        return entry
    }

    /// `<projects>/<slug of cwd>/<id>.jsonl`, else the first project folder that has `<id>.jsonl`.
    private func locate(id: String, cwd: String, now: Date) -> URL? {
        let fm = FileManager.default
        let name = "\(id).jsonl"
        if !cwd.isEmpty {
            let direct = projects.appending(path: Self.slug(cwd), directoryHint: .isDirectory).appending(path: name)
            if fm.fileExists(atPath: direct.path) { return direct }
        }
        let folders = state.withLock { s -> [URL] in
            if let at = s.foldersListedAt, now.timeIntervalSince(at) < recheck { return s.folders }
            s.folders = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
            s.foldersListedAt = now
            return s.folders
        }
        return folders.lazy.map { $0.appending(path: name) }.first { fm.fileExists(atPath: $0.path) }
    }

    /// The folder Claude Code keeps a working directory's transcripts in: every UTF-16 unit that is not an ASCII letter
    /// or digit becomes "-", as its `replace(/[^a-zA-Z0-9]/g, "-")` does. Claude Code cuts a slug longer than 200
    /// and adds a hash of its own; such a folder is found by the search through every project folder.
    static func slug(_ cwd: String) -> String {
        String(decoding: cwd.utf16.map { unit -> UInt16 in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: unit
            default: 0x2D
            }
        }, as: UTF16.self)
    }

    /// A session id is used as a file name: nothing that could leave the folder.
    static func isSafe(_ id: String) -> Bool {
        !id.isEmpty && !id.contains("/") && !id.hasPrefix(".")
    }

    static func lastTitle(inTailOf url: URL, size: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.read(upToCount: tailBytes) else { return nil }
        var title: String?
        // The first line of a tail that starts mid-file is cut off; it fails to parse and is skipped.
        for line in data.split(separator: UInt8(ascii: "\n")) where line.range(of: marker) != nil {
            if let parsed = parse(Data(line)) { title = parsed }
        }
        return title
    }

    /// Streams the whole file in chunks, holding only the current partial line and the last title.
    static func lastTitle(scanning url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var title: String?
        var carry = Data()
        while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            carry.append(chunk)
            guard let last = carry.lastIndex(of: UInt8(ascii: "\n")) else { continue }
            for line in carry[..<last].split(separator: UInt8(ascii: "\n")) where line.range(of: marker) != nil {
                if let parsed = parse(Data(line)) { title = parsed }
            }
            carry = Data(carry[carry.index(after: last)...])
        }
        if carry.range(of: marker) != nil, let parsed = parse(carry) { title = parsed }
        return title
    }

    /// Decodes one line and keeps only `aiTitle`, on one line and at most `maxLength` characters.
    static func parse(_ line: Data) -> String? {
        guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              json["type"] as? String == "ai-title", let raw = json["aiTitle"] as? String
        else { return nil }
        let title = raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return title.count > maxLength ? String(title.prefix(maxLength - 1)) + "\u{2026}" : title
    }
}
