import Foundation
import Testing
@testable import ClaudeAgentsModule

/// Invented transcript lines in the shape Claude Code writes when a background task ends.
@Suite struct TranscriptTaskTests {
    static func notice(_ id: String, _ status: String?, operation: String = "enqueue", summary: String = "Background command \\\"make build\\\" was stopped") -> String {
        let statusTag = status.map { "<status>\($0)</status>\\n" } ?? ""
        let content = "<task-notification>\\n<task-id>\(id)</task-id>\\n<tool-use-id>toolu_invented</tool-use-id>\\n<output-file>/tmp/invented/\(id).output</output-file>\\n\(statusTag)<summary>\(summary)</summary>\\n</task-notification>"
        return #"{"type":"queue-operation","operation":"\#(operation)","timestamp":"2027-01-15T08:00:00.000Z","sessionId":"s1","content":"\#(content)"}"# + "\n"
    }

    static let filler = #"{"type":"assistant","message":"invented filler text"}"# + "\n"

    struct Transcript {
        let folder: URL
        let file: URL
        func append(_ text: String) throws {
            if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd(); try handle.write(contentsOf: Data(text.utf8)); try handle.close()
        }
        func cleanUp() { try? FileManager.default.removeItem(at: folder) }
    }

    func transcript() throws -> Transcript {
        let folder = try Fixture.tempDir("transcript")
        return Transcript(folder: folder, file: folder.appending(path: "s1.jsonl"))
    }

    func task(_ line: String) -> String? { TranscriptTaskReader.stoppedTask(Data(line.dropLast().utf8)) }

    @Test func readsOnlyKilledAndStoppedNotices() {
        #expect(task(Self.notice("b1", "killed")) == "b1")
        #expect(task(Self.notice("a1", "stopped")) == "a1")
        #expect(task(Self.notice("b1", "completed")) == nil, "it wakes the session, which reports for itself")
        #expect(task(Self.notice("b1", "failed")) == nil)
        #expect(task(Self.notice("b1", nil)) == nil, "a monitor's event has no status")
        #expect(task(Self.notice("b1", "killed", operation: "remove")) == nil && task(Self.notice("b1", "killed", operation: "dequeue")) == nil)
        #expect(task(Self.notice("b1", "completed", summary: "ran echo <status>killed</status>")) == nil, "the summary can quote anything")
        #expect(task(Self.notice("", "killed")) == nil)
        // The same text quoted in a message or in tool output is not a notice.
        let quoted = #"{"type":"user","message":{"content":"<task-notification>\n<task-id>b1</task-id>\n<status>killed</status>"}}"# + "\n"
        #expect(task(quoted) == nil)
        let prompt = #"{"type":"queue-operation","operation":"enqueue","content":"see <task-notification>\n<task-id>b1</task-id>\n<status>killed</status>"}"# + "\n"
        #expect(task(prompt) == nil, "a queued prompt that mentions one")
        #expect(task("not json <task-notification>\n") == nil)
    }

    @Test func reportsEachNoticeOnceAndReadsOnlyWhatIsNew() throws {
        let t = try transcript()
        defer { t.cleanUp() }
        let reader = TranscriptTaskReader()
        func read() -> [String: Set<String>] { reader.stoppedTasks(in: [(id: "s1", url: t.file)]) }
        #expect(read() == [:], "no file yet")
        try t.append(Self.filler + Self.notice("b1", "killed") + Self.notice("b2", "completed") + Self.notice("b3", "stopped"))
        #expect(read() == ["s1": ["b1", "b3"]])
        #expect(read() == [:], "already reported")
        try t.append(Self.filler)
        #expect(read() == [:])
        // A line still being written is read once it is whole.
        let line = Self.notice("b4", "killed")
        try t.append(String(line.prefix(80)))
        #expect(read() == [:])
        try t.append(String(line.dropFirst(80)))
        #expect(read() == ["s1": ["b4"]])
        // A session that is no longer asked about is forgotten, and starts from the tail when asked again.
        #expect(reader.stoppedTasks(in: []) == [:])
        #expect(read() == ["s1": ["b1", "b3", "b4"]])
    }

    @Test func theFirstLookReadsOnlyTheTail() throws {
        let t = try transcript()
        defer { t.cleanUp() }
        let lines = Int(TranscriptTaskReader.tailBytes) / Self.filler.utf8.count + 10
        try t.append(Self.notice("old", "killed") + String(repeating: Self.filler, count: lines) + Self.notice("new", "killed"))
        let reader = TranscriptTaskReader()
        #expect(reader.stoppedTasks(in: [(id: "s1", url: t.file)]) == ["s1": ["new"]])
        // Cut short (as when the file is replaced): read from the tail again.
        try Data((Self.notice("b9", "killed")).utf8).write(to: t.file)
        #expect(reader.stoppedTasks(in: [(id: "s1", url: t.file)]) == ["s1": ["b9"]])
    }

    @Test func theTitleReaderHandsOverTheTranscriptItFound() throws {
        let projects = try Fixture.tempDir("projects")
        defer { try? FileManager.default.removeItem(at: projects) }
        let cwd = "/Users/dev/projects/demo"
        let dir = projects.appending(path: TranscriptTitleReader.slug(cwd), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(Self.notice("b1", "killed").utf8).write(to: dir.appending(path: "s1.jsonl"))
        let titles = TranscriptTitleReader(projects: projects)
        #expect(titles.transcript(of: "s1") == nil, "not asked about yet")
        _ = titles.titles(for: [("s1", cwd)], now: Fixture.t0)
        let url = try #require(titles.transcript(of: "s1"))
        #expect(TranscriptTaskReader().stoppedTasks(in: [(id: "s1", url: url)]) == ["s1": ["b1"]])
    }
}
