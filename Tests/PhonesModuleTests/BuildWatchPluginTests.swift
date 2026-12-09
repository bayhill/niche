import Foundation
import Testing
@testable import NotchCore
@testable import PhonesModule

/// The build-watch plugin is set up from Test devices and then kept up to date from the app, but only for whoever set
/// it up from Niche's copy.
@Suite struct BuildWatchPluginTests {
    /// A home and app-support folder of its own, with the app's plugin holding `version`.
    struct Rig {
        let root: URL
        let installer: ClaudePluginInstaller

        init(version: String = "new") throws {
            root = FileManager.default.temporaryDirectory.appending(path: "bw-\(UUID().uuidString)", directoryHint: .isDirectory)
            let bundled = root.appending(path: "Niche.app/Contents/Resources/BuildWatchPlugin", directoryHint: .isDirectory)
            try Self.write(version, to: bundled.appending(path: "plugins/build-watch/hooks/register.tsx"))
            try Self.write("{}", to: bundled.appending(path: ".claude-plugin/marketplace.json"))
            installer = ClaudePluginInstaller(
                spec: BuildWatchPlugin.spec,
                paths: .standard(directories: .rooted(at: root), bundledPlugin: bundled, folderName: BuildWatchPlugin.folderName, searchPath: ""),
                runner: NoCLI()
            )
        }

        static func write(_ text: String, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        var installed: URL { installer.paths.installedPlugin }

        /// Claude Code's settings, with the plugin enabled or not, from a folder marketplace at `path`.
        func settings(enabled: Bool = true, path: String? = nil, env: [String: String]? = nil) throws {
            var json: [String: Any] = [
                "enabledPlugins": [BuildWatchPlugin.spec.id: enabled],
                "extraKnownMarketplaces": [
                    BuildWatchPlugin.marketplace: ["source": ["source": "directory", "path": path ?? installed.path]],
                ],
            ]
            if let env { json["env"] = env }
            let url = installer.paths.claudeSettings
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: json).write(to: url)
        }

        var installedVersion: String? {
            try? String(contentsOf: installed.appending(path: "plugins/build-watch/hooks/register.tsx"), encoding: .utf8)
        }
    }

    /// No `claude` to run: a refresh needs none, and any command run is a mistake the test sees.
    struct NoCLI: PluginCommandRunning {
        func run(_ executable: URL, arguments: [String], environment: [String: String]) async throws -> PluginCommandResult {
            Issue.record("ran \(arguments)")
            return PluginCommandResult(status: 1)
        }
    }

    @Test func anInstalledCopyIsRefreshedFromTheApp() async throws {
        let rig = try Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        try rig.settings()
        try Rig.write("old", to: rig.installed.appending(path: "plugins/build-watch/hooks/register.tsx"))
        let gone = rig.installed.appending(path: "plugins/build-watch/hooks/removed.tsx")
        try Rig.write("a file the app no longer has", to: gone)
        #expect(rig.installer.status() == .installed)
        #expect(await rig.installer.prepare() == ["refreshed the plugin copy from the app"])
        #expect(rig.installedVersion == "new")
        #expect(!FileManager.default.fileExists(atPath: gone.path), "the copy is the app's, not the two merged")
        let left = try FileManager.default.contentsOfDirectory(atPath: rig.installed.deletingLastPathComponent().path)
        #expect(!left.contains { $0.contains("-staging-") }, "no staging folder left behind")
        #expect(await rig.installer.prepare().isEmpty, "the same already: nothing to do")
    }

    @Test func nothingIsTouchedForSomeoneWhoNeverSetItUp() async throws {
        let rig = try Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        #expect(await rig.installer.prepare().isEmpty, "no settings at all")
        try rig.settings(enabled: false)
        #expect(await rig.installer.prepare().isEmpty, "turned off in Claude Code")
        try rig.settings(path: rig.root.appending(path: "elsewhere").path)
        #expect(rig.installer.status() != .installed, "installed from a folder of the user's own: theirs")
        #expect(await rig.installer.prepare().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.installed.path))
    }

    @Test func thePlanSaysWhatSettingItUpChanges() throws {
        let rig = try Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let plan = rig.installer.plan()
        #expect(plan.installCommands.map(\.arguments) == [
            ["plugin", "marketplace", "add", rig.installed.path, "--scope", "user"],
            ["plugin", "install", "build-watch@niche-build-watch", "--scope", "user"],
        ])
        #expect(!plan.installSteps.contains { $0.contains("alerts") }, "no spool, no alerts: the bridge's steps are its own")
        #expect(plan.settingsAfter.contains("build-watch@niche-build-watch"))
    }

    /// The way it was loaded before Niche shipped it: a folder named in `CLAUDE_CODE_PLUGIN_DIRS`, which takes the
    /// place of the installed plugin. Only folders holding build-watch count.
    @Test func aCopyLoadedTheOldWayIsFound() throws {
        let rig = try Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let home = rig.root.appending(path: "home", directoryHint: .isDirectory)
        try Rig.write(#"{"name":"build-watch"}"#, to: home.appending(path: ".claude/mods/build-watch/.claude-plugin/plugin.json"))
        try Rig.write(#"{"name":"another"}"#, to: home.appending(path: "mods/another/.claude-plugin/plugin.json"))
        try rig.settings(env: ["CLAUDE_CODE_PLUGIN_DIRS": "~/mods/another:~/.claude/mods/build-watch"])
        let settings = rig.installer.paths.claudeSettings
        #expect(BuildWatchPlugin.loadedTheOldWay(settings: settings, environment: [:], home: home) == ["~/.claude/mods/build-watch"])
        try rig.settings()
        #expect(BuildWatchPlugin.loadedTheOldWay(settings: settings, environment: [:], home: home).isEmpty)
        let folder = home.appending(path: ".claude/mods/build-watch").path
        #expect(BuildWatchPlugin.loadedTheOldWay(settings: settings, environment: ["CLAUDE_CODE_PLUGIN_DIRS": folder], home: home) == [folder])
    }
}
