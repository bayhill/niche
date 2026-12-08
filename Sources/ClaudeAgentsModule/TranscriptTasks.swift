import Foundation
import Synchronization

/// Finds background tasks that were killed or stopped, from a session's transcript.
///
/// No hook fires when the user stops a background task, but Claude Code queues a notice for the session and writes
/// it to the transcript as a line `{"type":"queue-operation","operation":"enqueue","content":"<task-notification>…"}`,
/// whose content names the task (`<task-id>`) and how it ended (`<status>`: completed, failed, killed or stopped). A
/// task that completed or failed wakes the session, which then reports for itself; one that was killed or stopped
/// does not, so those are the ones read here. Seen for shell tasks; an agent's notice has the same shape when it
/// completes, and is read the same way should it say killed or stopped.
///
/// Only sessions that wait on background work are looked at, and only what was appended since the last look (the
/// tail of the file on the first). Only the task's id is kept; no other transcript content is held or logged. Never
/// writes. Call it off the main actor.
public final class TranscriptTaskReader: Sendable {
    /// How far back the first look at a transcript goes: a wait is first looked at seconds after it began.
    static let tailBytes: UInt64 = 1024 * 1024
    static let marker = Data("<task-notification>".utf8)
    static let stoppedStatuses: Set<String> = ["killed", "stopped"]

    /// Session id → the transcript and how far into it has been read.
    private let offsets = Mutex<[String: (url: URL, offset: UInt64)]>([:])

    public init() {}

    /// The ids of the tasks each transcript newly says were killed or stopped, by session id. Each notice is reported
    /// once. Sessions not asked for are forgotten.
    public func stoppedTasks(in transcripts: [(id: String, url: URL)]) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        var kept: [String: (url: URL, offset: UInt64)] = [:]
        let known = offsets.withLock { $0 }
        for (id, url) in transcripts {
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            guard let size = try? handle.seekToEnd() else { continue }
            var offset = size > Self.tailBytes ? size - Self.tailBytes : 0
            // Carry on from the last look, unless the file is another one, was cut, or grew by more than a tail.
            if let last = known[id], last.url == url, last.offset <= size, last.offset >= offset { offset = last.offset }
            guard (try? handle.seek(toOffset: offset)) != nil else { continue }
            let data = (try? handle.readToEnd()) ?? Data()  // `nil` at the end of the file: nothing new
            // A line still being written is left for the next look.
            let end = data.lastIndex(of: UInt8(ascii: "\n")).map { data.index(after: $0) } ?? data.startIndex
            // The first line of a tail that starts mid-file is cut off; it fails to parse and is skipped.
            for line in data[..<end].split(separator: UInt8(ascii: "\n")) where line.range(of: Self.marker) != nil {
                if let task = Self.stoppedTask(Data(line)) { out[id, default: []].insert(task) }
            }
            kept[id] = (url, offset + UInt64(end - data.startIndex))
        }
        offsets.withLock { $0 = kept }
        return out
    }

    /// The task id of one transcript line, when the line is a queued notice that a task was killed or stopped.
    /// The notice must be the line's own content: transcripts also quote such notices inside messages and tool output.
    static func stoppedTask(_ line: Data) -> String? {
        guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              json["type"] as? String == "queue-operation", json["operation"] as? String == "enqueue",
              let content = json["content"] as? String, content.hasPrefix("<task-notification>")
        else { return nil }
        // The id and status come before the summary, which can quote anything (a command, say).
        let head = content.range(of: "<summary>").map { content[..<$0.lowerBound] } ?? content[...]
        guard let id = tag("task-id", in: head), !id.isEmpty, id.count <= 200,
              let status = tag("status", in: head), stoppedStatuses.contains(status.lowercased())
        else { return nil }
        return id
    }

    private static func tag(_ name: String, in text: Substring) -> String? {
        guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex)
        else { return nil }
        return text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
