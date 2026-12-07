import Foundation
import NotchCore
import NotchCoreTesting
import Synchronization
import Testing
@testable import ClaudeAgentsModule

/// Plays macOS's Automation records and the terminal app's answer to the script.
final class FakeAutomation: TerminalAutomation {
    struct State { var permission: AutomationPermission = .notAsked; var finds = true; var selected: [(tty: String, app: TerminalApp)] = [] }
    let log: EventLog
    let state = Mutex(State())
    init(log: EventLog) { self.log = log }

    func permission(for app: TerminalApp) -> AutomationPermission {
        log.add("permission \(app.name)")
        return state.withLock { $0.permission }
    }
    func select(tty: String, in app: TerminalApp) async -> Bool {
        log.add("script")
        return state.withLock { $0.selected.append((tty, app)); return $0.finds }
    }
    func requestPermission(for app: TerminalApp) -> AutomationPermission { state.withLock { $0.permission } }
}

@Suite struct TerminalScriptTests {
    @Test func onlyAWellFormedTTYIsHandedToAScript() async {
        for tty in ["/dev/ttys0", "/dev/ttys012", "/dev/ttys9999"] { #expect(TerminalScript.isValidTTY(tty), "\(tty)") }
        let runner = ScriptedCommandRunner { _ in CommandResult(status: 0, stdout: Data("true\n".utf8)) }
        let automation = LiveTerminalAutomation(scripts: OsascriptRunner(runner: runner))
        for tty in ["", "/dev/ttys", "/dev/ttys12345", "/dev/tty012", "/dev/console", "ttys012", "/dev/ttys01\" & do shell script \"x",
                    "/dev/ttys012\n", " /dev/ttys012", "-e"] {
            #expect(!TerminalScript.isValidTTY(tty), "\(tty)")
            #expect(await !automation.select(tty: tty, in: .terminal))
        }
        #expect(runner.calls.isEmpty)
    }

    /// The tty goes to `osascript` as the script's argument, after "--"; the script's text never holds it.
    @Test func theTTYIsTheScriptsArgumentAndNeverItsText() async throws {
        let runner = ScriptedCommandRunner { _ in CommandResult(status: 0, stdout: Data("true\n".utf8)) }
        let automation = LiveTerminalAutomation(scripts: OsascriptRunner(runner: runner))
        #expect(await automation.select(tty: "/dev/ttys012", in: .terminal))
        #expect(await automation.select(tty: "/dev/ttys012", in: .iTerm))
        let (terminal, iTerm) = (runner.calls[0], runner.calls[1])
        #expect(terminal.executable.path == "/usr/bin/osascript")
        #expect(terminal.arguments == ["-e", TerminalScript.select(in: .terminal), "--", "/dev/ttys012"])
        #expect(iTerm.arguments == ["-e", TerminalScript.select(in: .iTerm), "--", "/dev/ttys012"])
        for app in TerminalApp.allCases { #expect(!TerminalScript.select(in: app).contains("ttys")) }
    }

    @Test func scriptsSelectTheTabOnTheirArgument() {
        let terminal = TerminalScript.select(in: .terminal)
        #expect(terminal.hasPrefix("on run argv\n    set wanted to item 1 of argv"))
        #expect(terminal.contains(#"tell application id "com.apple.Terminal""#))
        #expect(terminal.contains("if tty of t is wanted then"))
        #expect(terminal.contains("set selected of t to true") && terminal.contains("set index of w to 1"))
        let iTerm = TerminalScript.select(in: .iTerm)
        #expect(iTerm.contains(#"tell application id "com.googlecode.iterm2""#))
        #expect(iTerm.contains("if tty of s is wanted then") && iTerm.contains("select s"))
    }

    /// Only the app's "true" counts as found; "false", an error or the timeout falls back to the next way.
    @Test func onlyTrueMeansTheTabWasFound() async {
        let answers: [(CommandResult, Bool)] = [
            (CommandResult(status: 0, stdout: Data("true\n".utf8)), true),
            (CommandResult(status: 0, stdout: Data("false\n".utf8)), false),
            (CommandResult(status: 1, stderr: Data("execution error: Not authorized to send Apple events to Terminal. (-1743)".utf8)), false),
            (CommandResult(status: 15, stdout: Data("true\n".utf8), timedOut: true), false),
        ]
        for (answer, found) in answers {
            let automation = LiveTerminalAutomation(scripts: OsascriptRunner(runner: ScriptedCommandRunner { _ in answer }))
            #expect(await automation.select(tty: "/dev/ttys012", in: .terminal) == found, "\(answer)")
        }
    }

    /// macOS cannot say whether Niche may control an app that is not running; until the first read, nothing shows.
    @Test func settingsRowSaysWhyItCannotTellAndShowsNothingBeforeItHasRead() {
        #expect(TerminalControlRow(.granted) == .allowed && TerminalControlRow(.granted).note(app: "Terminal") == nil)
        #expect(TerminalControlRow(.notAsked) == .canAsk && TerminalControlRow(.notAsked).note(app: "Terminal") == nil)
        #expect(TerminalControlRow(.denied).note(app: "Terminal") == "Turned off in System Settings \u{203A} Privacy & Security \u{203A} Automation")
        #expect(TerminalControlRow(.unknown) == .appNotOpen)
        #expect(TerminalControlRow(.unknown).note(app: "iTerm") == "Checked while iTerm is open")
        #expect(TerminalControlRow(nil) == .reading && TerminalControlRow(nil).note(app: "Terminal") == nil)
    }

    @Test func knowsTerminalsByBundleID() {
        #expect(TerminalApp(bundleID: "com.apple.Terminal") == .terminal)
        #expect(TerminalApp(bundleID: "com.googlecode.iterm2") == .iTerm)
        #expect(TerminalApp(bundleID: "com.microsoft.VSCode") == nil && TerminalApp(bundleID: nil) == nil)
    }

    @Test func systemInspectorReportsADevicePathOrNothing() {
        let tty = SystemProcessInspector().tty(of: ProcessInfo.processInfo.processIdentifier)
        #expect(tty == nil || tty!.hasPrefix("/dev/"))
        #expect(SystemProcessInspector().tty(of: -1) == nil)
    }
}

@MainActor
@Suite struct TerminalActivationTests {
    static let terminal: Int32 = 500
    static let shell: Int32 = 501
    static let claude: Int32 = 502
    static let cwd = "/Users/dev/projects/app"

    struct Rig {
        let activator: HostAppActivator
        let system: FakeWindowSystem
        let accessibility: FakeAccessibility
        let automation: FakeAutomation
        let log: EventLog
    }

    /// claude → login shell → Terminal, on /dev/ttys012 unless `tty` says otherwise.
    func rig(bundleID: String = "com.apple.Terminal", tty: String? = "/dev/ttys012") -> Rig {
        let log = EventLog()
        let system = FakeWindowSystem(log: log)
        system.apps = [Self.terminal: URL(filePath: "/System/Applications/Utilities/Terminal.app")]
        system.bundleIDs = [Self.terminal: bundleID]
        let accessibility = FakeAccessibility(log: log)
        let automation = FakeAutomation(log: log)
        var inspector = FakeInspector(parents: [Self.claude: Self.shell, Self.shell: Self.terminal])
        if let tty { inspector.ttys = [Self.claude: tty] }
        let activator = HostAppActivator(inspector: inspector, locks: nil, system: system, accessibility: accessibility,
                                         automation: automation, pause: { _ in await Task.yield() })
        return Rig(activator: activator, system: system, accessibility: accessibility, automation: automation, log: log)
    }

    func click(_ r: Rig) async {
        #expect(r.activator.activateHost(ofProcess: Self.claude, cwd: Self.cwd, extensionSession: nil))
        await r.activator.pending?.value
    }

    @Test func selectsTheTabOnTheSessionsTTYOnceAllowed() async {
        let r = rig()
        r.automation.state.withLock { $0.permission = .granted }
        await click(r)
        #expect(r.log.all == ["permission Terminal", "script"], "the script activates Terminal itself")
        #expect(r.automation.state.withLock { $0.selected.map(\.tty) } == ["/dev/ttys012"])
    }

    @Test func iTermGetsItsOwnScript() async {
        let r = rig(bundleID: "com.googlecode.iterm2")
        r.automation.state.withLock { $0.permission = .granted }
        await click(r)
        #expect(r.automation.state.withLock { $0.selected.map(\.app) } == [.iTerm])
    }

    @Test func neverAsksFromAClickAndFallsBackInOrder() async {
        for permission in [AutomationPermission.notAsked, .denied, .unknown] {
            let r = rig()
            r.automation.state.withLock { $0.permission = permission }
            await click(r)
            #expect(r.log.all == ["permission Terminal", "activate"], "\(permission)")
        }
        let r = rig()
        r.automation.state.withLock { $0.permission = .notAsked }
        r.accessibility.state.withLock { $0.trusted = true; $0.titles = ["app \u{2014} claude \u{2014} 80\u{00D7}24"] }
        await click(r)
        #expect(r.log.all == ["permission Terminal", "raise", "activate"], "Accessibility comes next")
    }

    @Test func aTabThatIsNotFoundFallsBackToTheApp() async {
        let r = rig()
        r.automation.state.withLock { $0.permission = .granted; $0.finds = false }
        await click(r)
        #expect(r.log.all == ["permission Terminal", "script", "activate"])
    }

    @Test func noTTYOrAnotherAppSkipsAppleEvents() async {
        for r in [rig(tty: nil), rig(tty: "/dev/console"), rig(bundleID: "com.example.OtherTerminal")] {
            r.automation.state.withLock { $0.permission = .granted }
            await click(r)
            #expect(r.log.all == ["activate"])
        }
    }
}
