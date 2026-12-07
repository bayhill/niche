import Foundation
import NotchCoreTesting
import Testing
@testable import ClaudeAgentsModule

@MainActor
final class FakeHostNaming: HostAppNaming {
    var names: [Int32: String] = [:]
    var asked: [Int32] = []
    func appName(hosting pid: Int32) -> String? { asked.append(pid); return names[pid] }
}

/// The app a session runs in: named from the process tree, never from the real one in tests.
@MainActor
@Suite struct HostAppNameTests {
    @Test func namesAppsAsPeopleCallThem() {
        #expect(HostAppName.display(bundleID: "com.googlecode.iterm2", localizedName: "iTerm2") == "iTerm")
        #expect(HostAppName.display(bundleID: "com.microsoft.VSCode", localizedName: "Code") == "VS Code")
        #expect(HostAppName.display(bundleID: "com.mitchellh.ghostty", localizedName: "Ghostty") == "Ghostty")
        #expect(HostAppName.display(bundleID: nil, localizedName: " Warp ") == "Warp")
        #expect(HostAppName.display(bundleID: nil, localizedName: "") == nil)
        #expect(HostAppName.display(bundleID: "org.example.unnamed", localizedName: nil) == nil)
    }

    @Test func walksUpToTheFirstRegularApp() {
        // claude (500) ← zsh (400) ← login (300) ← iTerm2 (200) ← launchd (1)
        let inspector = FakeInspector(parents: [500: 400, 400: 300, 300: 200, 200: 1, 600: 1])
        let apps: [Int32: LiveHostAppNaming.AppInfo] = [200: .init(bundleID: "com.googlecode.iterm2", name: "iTerm2")]
        let naming = LiveHostAppNaming(inspector: inspector, app: { apps[$0] })
        #expect(naming.appName(hosting: 500) == "iTerm")
        #expect(naming.appName(hosting: 600) == nil, "no app above: over ssh, or under launchd")
        #expect(naming.appName(hosting: 999) == nil, "a process that has gone")
    }

    @Test func theModuleLooksUpEachSessionOnceAndForgetsEndedOnes() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        let ms = Int(started.timeIntervalSince1970 * 1000)
        let sessions = env.directories.home.appending(path: ".claude/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        func register(_ pid: Int32, _ id: String, _ entrypoint: String) throws {
            try Data(#"{"pid":\#(pid),"sessionId":"\#(id)","cwd":"/Users/dev/projects/\#(id)","startedAt":\#(ms),"status":"busy","statusUpdatedAt":\#(ms),"entrypoint":"\#(entrypoint)"}"#.utf8)
                .write(to: sessions.appending(path: "\(pid).json"))
        }
        try register(4242, "term", "cli")
        try register(4343, "desk", "claude-desktop")
        let naming = FakeHostNaming()
        naming.names = [4242: "iTerm", 4343: "Claude"]
        let inspector = FakeInspector(starts: [4242: started, 4343: started])
        let module = ClaudeAgentsModule(
            directories: nil, bundledPlugin: nil, clock: { started.addingTimeInterval(5) }, inspector: inspector,
            runner: RecordingRunner(settings: env.directories.home.appending(path: ".claude/settings.json")),
            activator: RecordingActivator(), hostNaming: naming, pollInterval: .seconds(60)
        )
        await module.start(env.context(for: .claudeAgents))
        await module.refresh()
        await module.refresh()
        module.stop()
        #expect(module.sessions.count == 2)
        #expect(module.hostApps == ["term": "iTerm"], "the desktop app is not looked up")
        #expect(naming.asked == [4242], "once per session")

        try FileManager.default.removeItem(at: sessions.appending(path: "4242.json"))
        await module.start(env.context(for: .claudeAgents))
        await module.refresh()
        module.stop()
        #expect(module.hostApps.isEmpty)
    }
}
