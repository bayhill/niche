import Foundation
import Testing
@testable import ClaudeAgentsModule

/// Invented transcripts in temp folders, in the shape of `~/.claude/projects/<slug>/<sessionId>.jsonl`.
@Suite struct TranscriptTitleTests {
    static let id = "22222222-aaaa-4bbb-8ccc-000000000001"
    static let cwd = "/Users/dev/projects/Shop.Web"
    static let t0 = Fixture.t0

    static func titleLine(_ title: String) -> String {
        #"{"type":"ai-title","aiTitle":"\#(title)","sessionId":"\#(id)"}"# + "\n"
    }

    static let filler = #"{"type":"assistant","message":"invented filler text"}"# + "\n"

    struct Root {
        let projects: URL
        let file: URL
        func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
        func append(_ text: String) throws {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd(); try handle.write(contentsOf: Data(text.utf8)); try handle.close()
        }
        func cleanUp() { try? FileManager.default.removeItem(at: projects) }
    }

    func root(folder: String = TranscriptTitleReader.slug(cwd)) throws -> Root {
        let projects = try Fixture.tempDir("projects")
        let dir = projects.appending(path: folder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Root(projects: projects, file: dir.appending(path: "\(Self.id).jsonl"))
    }

    func read(_ reader: TranscriptTitleReader, at offset: TimeInterval = 0, cwd: String = cwd) -> String? {
        reader.titles(for: [(Self.id, cwd)], now: Self.t0.addingTimeInterval(offset))[Self.id]
    }

    @Test func slugMatchesClaudeCode() {
        #expect(TranscriptTitleReader.slug("/Users/dev/Development/Acme.HarbourApp") == "-Users-dev-Development-Acme-HarbourApp")
        // Every character outside ASCII letters and digits, one "-" per UTF-16 unit, as JavaScript counts them.
        #expect(TranscriptTitleReader.slug("/Users/dev/My Projects/harbour_app-2") == "-Users-dev-My-Projects-harbour-app-2")
        #expect(TranscriptTitleReader.slug("/Users/dev/Café (old)") == "-Users-dev-Caf---old-")
        #expect(TranscriptTitleReader.slug("/Users/dev/🚢") == "-Users-dev---")
    }

    @Test func lastTitleInTheTailWins() throws {
        let r = try root()
        defer { r.cleanUp() }
        try r.write(Self.titleLine("First idea") + Self.filler + Self.titleLine("HB-1 tidy the settings") + Self.filler)
        #expect(read(TranscriptTitleReader(projects: r.projects)) == "HB-1 tidy the settings")
    }

    @Test func titleOnlyBeforeTheTailIsFoundByAFullScan() throws {
        let r = try root()
        defer { r.cleanUp() }
        let padding = String(repeating: Self.filler, count: TranscriptTitleReader.tailBytes / Self.filler.utf8.count + 100)
        try r.write(Self.titleLine("Early title") + padding)
        #expect(TranscriptTitleReader.lastTitle(inTailOf: r.file, size: UInt64(try Data(contentsOf: r.file).count)) == nil)
        let reader = TranscriptTitleReader(projects: r.projects)
        #expect(read(reader) == "Early title")
        try r.append(Self.filler)
        #expect(read(reader, at: 31) == "Early title", "a growing file without a new title keeps the scanned one")
    }

    @Test func rereadsOnlyAfterTheIntervalAndOnlyWhenTheFileChanged() throws {
        let r = try root()
        defer { r.cleanUp() }
        try r.write(Self.titleLine("Aaaa"))
        // A whole-second date: a date read back from the file can carry more precision than one set on it.
        let modified = Date(timeIntervalSince1970: 1_800_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: r.file.path)
        let reader = TranscriptTitleReader(projects: r.projects)
        #expect(read(reader) == "Aaaa")

        try r.write(Self.titleLine("Bbbb"))  // same size
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: r.file.path)
        #expect(read(reader, at: 31) == "Aaaa", "same size and date: the file is not read again")

        try r.write(Self.titleLine("Cccc") + Self.titleLine("Dddd"))
        #expect(read(reader, at: 40) == "Aaaa", "within the interval nothing is looked at")
        #expect(read(reader, at: 62) == "Dddd")
    }

    @Test func malformedLinesAreIgnoredAndLongTitlesCapped() throws {
        let r = try root()
        defer { r.cleanUp() }
        let long = String(repeating: "x", count: 200)
        try r.write(Self.titleLine("Good title") + #"{"type":"ai-title","aiTitle":"broken"# + "\n"
                    + #"{"type":"ai-title","aiTitle":42}"# + "\n" + #"{"type":"ai-title","aiTitle":"  "}"# + "\n")
        #expect(read(TranscriptTitleReader(projects: r.projects)) == "Good title")
        try r.write(Self.titleLine(long))
        let capped = try #require(read(TranscriptTitleReader(projects: r.projects)))
        #expect(capped.count == TranscriptTitleReader.maxLength && capped.hasSuffix("\u{2026}"))
        #expect(TranscriptTitleReader.parse(Data(#"{"type":"user","aiTitle":"not a title line"}"#.utf8)) == nil)
    }

    @Test func findsTheTranscriptInAnotherProjectFolder() throws {
        let r = try root(folder: "-some-other-slug")
        defer { r.cleanUp() }
        try r.write(Self.titleLine("Moved project"))
        #expect(read(TranscriptTitleReader(projects: r.projects)) == "Moved project")
        #expect(TranscriptTitleReader(projects: r.projects).titles(for: [("../escape", Self.cwd)], now: Self.t0).isEmpty)
    }

    @Test func titleOrderPutsTheTabNameAfterARename() {
        let derived = Fixture.record(status: "idle", at: 0, name: "shop-web-5f", nameSource: "derived")
        let renamed = Fixture.record(status: "idle", at: 0, name: "My rename", nameSource: "user")
        let cwd = Self.cwd
        #expect(SessionReducer.title(renamed, aiTitle: "Tab", hookTitle: "Hook", cwd: cwd) == "My rename")
        #expect(SessionReducer.title(derived, aiTitle: "Tab", hookTitle: "Hook", cwd: cwd) == "Tab")
        #expect(SessionReducer.title(derived, aiTitle: nil, hookTitle: "Hook", cwd: cwd) == "Hook")
        #expect(SessionReducer.title(derived, aiTitle: "", hookTitle: nil, cwd: cwd) == "Shop.Web")

        var reducer = SessionReducer()
        reducer.applyRegistry(RegistrySnapshot(records: [derived], available: true), now: Self.t0)
        reducer.applyAITitles([derived.sessionID: "Tab"])
        #expect(reducer.sessions(now: Self.t0).first?.title == "Tab")
    }
}
