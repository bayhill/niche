import Foundation
import Synchronization
import Testing
@testable import ClaudeAgentsModule

/// Every request the fakes received, in order, from any thread.
final class EventLog: Sendable {
    private let entries = Mutex<[String]>([])
    func add(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }
}

/// Plays the window server: records what the activator asked for and answers from fixed tables. The editor comes to
/// the front only after `frontAfter` checks (never when `nil`), as a real editor does some time after being asked.
@MainActor
final class FakeWindowSystem: HostWindowSystem {
    let log: EventLog
    var apps: [Int32: URL] = [:]
    var bundleIDs: [Int32: String] = [:]
    var listening: Set<UInt16> = []
    var frontAfter: Int? = 0
    private var frontChecks = 0
    private(set) var opened: [(folder: URL, app: URL)] = []
    private(set) var activated: [Int32] = []
    private(set) var links: [URL] = []

    init(log: EventLog) { self.log = log }

    func isRegularApp(_ pid: Int32) -> Bool { apps[pid] != nil }
    func bundleURL(of pid: Int32) -> URL? { apps[pid] }
    func bundleIdentifier(of pid: Int32) -> String? { bundleIDs[pid] }
    func isListening(port: UInt16) -> Bool { listening.contains(port) }
    func frontmostApp() -> Int32? {
        frontChecks += 1
        let front = frontAfter.map { frontChecks > $0 } ?? false
        log.add(front ? "front" : "not front")
        return front ? apps.keys.first : nil
    }
    func open(folder: URL, withApplicationAt app: URL) { opened.append((folder, app)); log.add("folder") }
    func open(url: URL) { links.append(url); log.add("link") }
    func activate(_ pid: Int32) -> Bool { activated.append(pid); log.add("activate"); return apps[pid] != nil }
}

/// Plays Accessibility with fixed window titles; the focused window is the one raised, or the first.
final class FakeAccessibility: WindowAccessibility {
    struct State { var trusted = false; var titles: [String?] = []; var raised: Int?; var titleReads = 0 }
    let log: EventLog
    let state = Mutex(State())
    init(log: EventLog) { self.log = log }

    var isTrusted: Bool { state.withLock { $0.trusted } }
    func raiseWindow(of pid: Int32, pick: @Sendable ([String?]) -> Int?) -> Bool {
        let index = state.withLock { s -> Int? in s.titleReads += 1; let i = pick(s.titles); s.raised = i; return i }
        if index != nil { log.add("raise") }
        return index != nil
    }
    func focusedWindowTitle(of pid: Int32) -> String? {
        state.withLock { s in s.raised.map { s.titles[$0] } ?? s.titles.first ?? nil }
    }
}

@Suite struct WindowTargetTests {
    static let root = "/Users/dev/projects/app"
    static let worktree = "/Users/dev/projects/app-worktrees/fix-login"

    @Test func parsesALockAndKeepsOnlyWhatIsUsed() {
        let body = Data(#"{"pid":7001,"workspaceFolders":["/Users/dev/projects/app"],"ideName":"Visual Studio Code","transport":"ws","authToken":"secret"}"#.utf8)
        #expect(IDEWindowLock.parse(body, fileName: "15093.lock") == IDEWindowLock(port: 15093, pid: 7001, workspaceFolders: [Self.root]))
        #expect(IDEWindowLock.parse(body, fileName: "15093.json") == nil)
        #expect(IDEWindowLock.parse(body, fileName: "abc.lock") == nil)
        #expect(IDEWindowLock.parse(Data(#"{"workspaceFolders":[]}"#.utf8), fileName: "1.lock") == nil)
        #expect(IDEWindowLock.parse(Data("not json".utf8), fileName: "1.lock") == nil)
    }

    @Test func readsLocksFromItsFolderOnly() throws {
        let dir = try Fixture.tempDir("ide")
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"pid":7001,"workspaceFolders":["/a"]}"#.utf8).write(to: dir.appending(path: "100.lock"))
        try Data(#"{"pid":7001,"workspaceFolders":["/b"]}"#.utf8).write(to: dir.appending(path: "notes.txt"))
        #expect(IDELockReader(directory: dir).read() == [IDEWindowLock(port: 100, pid: 7001, workspaceFolders: ["/a"])])
        #expect(IDELockReader(directory: dir.appending(path: "missing")).read().isEmpty)
    }

    @Test func editorFolderNeedsALiveSingleFolderLockOfTheHost() {
        let locks = [
            IDEWindowLock(port: 1, pid: 7001, workspaceFolders: [Self.root]),
            IDEWindowLock(port: 2, pid: 7001, workspaceFolders: [Self.worktree]),
            IDEWindowLock(port: 3, pid: 7001, workspaceFolders: ["/Users/dev/projects/multi-a", "/Users/dev/projects/multi-b"]),
            IDEWindowLock(port: 4, pid: 9999, workspaceFolders: ["/Users/dev/projects/other-editor"]),
        ]
        let all: (UInt16) -> Bool = { _ in true }
        func folder(_ cwd: String, listening: @escaping (UInt16) -> Bool = all) -> String? {
            WindowTarget.editorFolder(cwd: cwd, hostPID: 7001, locks: locks, isListening: listening)
        }
        #expect(folder(Self.root) == Self.root)
        #expect(folder(Self.root + "/") == Self.root)
        #expect(folder(Self.root + "/src/auth") == Self.root, "a subfolder belongs to the window above it")
        #expect(folder(Self.worktree) == Self.worktree, "the worktree, not the main checkout, despite the shared prefix")
        #expect(folder("/Users/dev/projects/app-other") == nil, "a sibling sharing a prefix is not inside")
        #expect(folder("/Users/dev/projects/multi-a") == nil, "one folder of a multi-root window would open a new window")
        #expect(folder("/Users/dev/projects/other-editor") == nil, "another app's window")
        #expect(folder(Self.root, listening: { $0 != 1 }) == nil, "a lock left by a closed window")
        #expect(folder("") == nil && folder("relative/path") == nil)
    }

    @Test func deepestLiveFolderWins() {
        let locks = [
            IDEWindowLock(port: 1, pid: 7001, workspaceFolders: ["/Users/dev"]),
            IDEWindowLock(port: 2, pid: 7001, workspaceFolders: [Self.root]),
        ]
        #expect(WindowTarget.editorFolder(cwd: Self.root + "/src", hostPID: 7001, locks: locks, isListening: { _ in true }) == Self.root)
        #expect(WindowTarget.editorFolder(cwd: Self.root + "/src", hostPID: 7001, locks: locks, isListening: { $0 == 1 }) == "/Users/dev")
    }

    @Test func windowIndexMatchesOneWholeTitleSegment() {
        let titles: [String?] = [
            "Views.swift \u{2014} app-worktrees \u{2014} Visual Studio Code",
            nil,
            "README.md \u{2014} app \u{2014} Visual Studio Code",
        ]
        #expect(WindowTarget.windowIndex(titles: titles, folder: Self.root) == 2)
        #expect(WindowTarget.windowIndex(titles: titles, folder: "/Users/dev/projects/none") == nil)
        #expect(WindowTarget.windowIndex(titles: titles + ["app \u{2014} zsh \u{2014} 80\u{00D7}24"], folder: Self.root) == nil, "two windows name it")
        #expect(WindowTarget.windowIndex(titles: ["app - claude - 80x24"], folder: Self.root + "/") == 0)
        #expect(WindowTarget.windowIndex(titles: ["Visual Studio Code"], folder: "/") == nil)
    }

    @Test func extensionLinkNamesTheSessionForKnownEditorsOnly() {
        let id = "11111111-AAAA-4BBB-8CCC-000000000001"
        #expect(ExtensionLink.url(bundleID: "com.microsoft.VSCode", sessionID: id)?.absoluteString == "vscode://anthropic.claude-code/open?session=\(id)")
        #expect(ExtensionLink.url(bundleID: "com.microsoft.VSCodeInsiders", sessionID: id)?.scheme == "vscode-insiders")
        #expect(ExtensionLink.url(bundleID: "com.todesktop.230313mzl4w4u92", sessionID: id)?.scheme == "cursor")
        #expect(ExtensionLink.url(bundleID: "com.apple.Terminal", sessionID: id) == nil)
        #expect(ExtensionLink.url(bundleID: nil, sessionID: id) == nil)
        #expect(ExtensionLink.url(bundleID: "com.microsoft.VSCode", sessionID: "sample-1") == nil)
        #expect(ExtensionLink.url(bundleID: "com.microsoft.VSCode", sessionID: id + "&prompt=hi") == nil)
        let query = URLComponents(url: ExtensionLink.url(bundleID: "com.microsoft.VSCode", sessionID: id)!, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query == [URLQueryItem(name: "session", value: id)], "never a prompt")
    }
}

@MainActor
@Suite struct HostAppActivatorTests {
    static let editor: Int32 = 7001
    static let helper: Int32 = 7034
    static let claude: Int32 = 39236
    static let editorURL = URL(filePath: "/Applications/Editor.app", directoryHint: .isDirectory)
    static let sessionID = "11111111-aaaa-4bbb-8ccc-000000000004"
    static let lock = #"{"pid":7001,"workspaceFolders":["/Users/dev/projects/app"]}"#

    struct Rig {
        let activator: HostAppActivator
        let system: FakeWindowSystem
        let accessibility: FakeAccessibility
        let log: EventLog
        let dir: URL
        func cleanUp() { try? FileManager.default.removeItem(at: dir) }
    }

    /// claude → extension host (helper, not an app) → the editor app. Pauses only yield, so tests run instantly.
    func rig(locks: String?) throws -> Rig {
        let dir = try Fixture.tempDir("ide")
        if let locks { try Data(locks.utf8).write(to: dir.appending(path: "15093.lock")) }
        let log = EventLog()
        let system = FakeWindowSystem(log: log)
        system.apps = [Self.editor: Self.editorURL]
        system.bundleIDs = [Self.editor: "com.microsoft.VSCode"]
        system.listening = [15093]
        let accessibility = FakeAccessibility(log: log)
        let inspector = FakeInspector(parents: [Self.claude: Self.helper, Self.helper: Self.editor])
        let activator = HostAppActivator(inspector: inspector, locks: IDELockReader(directory: dir), system: system,
                                         accessibility: accessibility, pause: { _ in await Task.yield() })
        return Rig(activator: activator, system: system, accessibility: accessibility, log: log, dir: dir)
    }

    @Test func focusesTheEditorWindowThatHasTheFolder() async throws {
        let r = try rig(locks: Self.lock)
        defer { r.cleanUp() }
        #expect(r.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app/src", extensionSession: nil))
        await r.activator.pending?.value
        #expect(r.system.opened.map(\.folder.path) == ["/Users/dev/projects/app"])
        #expect(r.system.opened.map(\.app) == [Self.editorURL])
        #expect(r.log.all == ["folder"], "no link without an extension session")
    }

    @Test func revealsTheExtensionTabOnlyOnceItsWindowIsInFront() async throws {
        let r = try rig(locks: Self.lock)
        defer { r.cleanUp() }
        r.system.frontAfter = 3
        #expect(r.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app", extensionSession: Self.sessionID))
        #expect(r.log.all == ["folder"], "asking the editor is not yet the window being in front")
        await r.activator.pending?.value
        // Without Accessibility the app being in front is confirmed twice, around a settle for the window.
        #expect(r.log.all == ["folder", "not front", "not front", "not front", "front", "front", "link"])
        #expect(r.system.links.map(\.absoluteString) == ["vscode://anthropic.claude-code/open?session=\(Self.sessionID)"])
    }

    @Test func dropsTheLinkWhenTheWindowNeverComesForward() async throws {
        let r = try rig(locks: Self.lock)
        defer { r.cleanUp() }
        r.system.frontAfter = nil
        r.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app", extensionSession: Self.sessionID)
        await r.activator.pending?.value
        #expect(r.system.links.isEmpty)
        #expect(r.log.all.filter { $0 == "not front" }.count == r.activator.confirmPolls)
    }

    @Test func withAccessibilityTheFocusedWindowMustBeTheSessionsOwn() async throws {
        let r = try rig(locks: Self.lock)
        defer { r.cleanUp() }
        r.accessibility.state.withLock { $0.trusted = true; $0.titles = ["a.swift \u{2014} other \u{2014} Editor"] }
        r.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app", extensionSession: Self.sessionID)
        await r.activator.pending?.value
        #expect(r.system.links.isEmpty, "the editor is in front, but another window has focus")

        r.accessibility.state.withLock { $0.titles = ["a.swift \u{2014} app \u{2014} Editor"] }
        r.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app", extensionSession: Self.sessionID)
        await r.activator.pending?.value
        #expect(r.system.links.count == 1)
    }

    @Test func raisesByTitleOffTheMainActorThenReveals() async throws {
        let r = try rig(locks: nil)
        defer { r.cleanUp() }
        r.accessibility.state.withLock { $0.trusted = true; $0.titles = ["a.swift \u{2014} app-worktrees \u{2014} Editor", "b.swift \u{2014} app \u{2014} Editor"] }
        #expect(r.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app", extensionSession: Self.sessionID))
        #expect(r.log.all.isEmpty, "Accessibility is not called during the click itself")
        await r.activator.pending?.value
        #expect(r.accessibility.state.withLock { $0.raised } == 1)
        #expect(r.log.all == ["raise", "activate", "front", "link"])
        #expect(r.system.opened.isEmpty)
    }

    @Test func noLinkWhenTheWindowIsUnknownOrTheEditorIsNot() async throws {
        let r = try rig(locks: nil)
        defer { r.cleanUp() }
        #expect(r.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app", extensionSession: Self.sessionID))
        await r.activator.pending?.value
        #expect(r.log.all == ["activate"], "an unknown window might open the session again in a new tab")

        let o = try rig(locks: Self.lock)
        defer { o.cleanUp() }
        o.system.bundleIDs = [Self.editor: "com.example.SomeEditor"]
        #expect(o.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app", extensionSession: Self.sessionID))
        await o.activator.pending?.value
        #expect(o.log.all == ["folder"])
    }

    @Test func activatesTheAppWhenNoWindowIsProvenAndAccessibilityIsNotGranted() async throws {
        let r = try rig(locks: #"{"pid":7001,"workspaceFolders":["/Users/dev/projects/other"]}"#)
        defer { r.cleanUp() }
        r.accessibility.state.withLock { $0.titles = ["README.md \u{2014} app \u{2014} Visual Studio Code"] }
        #expect(r.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app", extensionSession: nil))
        await r.activator.pending?.value
        #expect(r.system.opened.isEmpty, "never opens a folder no window has")
        #expect(r.accessibility.state.withLock { $0.titleReads } == 0, "window titles are not read without Accessibility")
        #expect(r.system.activated == [Self.editor])
    }

    @Test func fallsBackToTheAppWhenTitlesAreAmbiguous() async throws {
        let r = try rig(locks: nil)
        defer { r.cleanUp() }
        r.accessibility.state.withLock { $0.trusted = true; $0.titles = ["app \u{2014} Editor", "app \u{2014} Editor"] }
        r.activator.activateHost(ofProcess: Self.claude, cwd: "/Users/dev/projects/app", extensionSession: Self.sessionID)
        await r.activator.pending?.value
        #expect(r.log.all == ["activate"])
    }

    @Test func reportsFailureWithoutAHostApp() throws {
        let r = try rig(locks: nil)
        defer { r.cleanUp() }
        #expect(!r.activator.activateHost(ofProcess: 12345, cwd: "/Users/dev/projects/app", extensionSession: nil))
        #expect(r.log.all.isEmpty)
    }

    /// A linked worktree's `.git` file points into the main checkout's `.git/worktrees/`: that is the project it came
    /// from, wherever the worktree lives. A repository's own folder, or none, is no worktree.
    @Test func aWorktreeLeadsBackToItsProject() {
        let main = "/Users/dev/Projects/app", tree = "/Users/dev/Projects/app-worktrees/PH-1-tablets"
        let disk: [String: WindowTarget.GitEntry] = [
            tree: .file("gitdir: \(main)/.git/worktrees/PH-1-tablets\n"), main: .folder,
            "/Users/dev/rel/wt": .file("gitdir: ../app/.git/worktrees/wt"),
        ]
        let git: (String) -> WindowTarget.GitEntry = { disk[$0] ?? .none }
        #expect(WindowTarget.mainCheckout(of: tree, git: git) == main)
        #expect(WindowTarget.mainCheckout(of: tree + "/src/screens", git: git) == main, "from a folder inside it too")
        #expect(WindowTarget.mainCheckout(of: main + "/src", git: git) == nil)
        #expect(WindowTarget.mainCheckout(of: "/tmp/loose", git: git) == nil)
        #expect(WindowTarget.mainCheckout(of: "/Users/dev/rel/wt", git: git) == "/Users/dev/rel/app")
        // The editor window of the project then matches as it would for the project itself.
        let lock = IDEWindowLock(port: 1234, pid: 7001, workspaceFolders: [main])
        let found = WindowTarget.mainCheckout(of: tree, git: git).flatMap {
            WindowTarget.editorFolder(cwd: $0, hostPID: 7001, locks: [lock], isListening: { _ in true })
        }
        #expect(found == main)
    }
}
