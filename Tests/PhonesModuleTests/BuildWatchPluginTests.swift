import Foundation
import Testing
import Synchronization
@testable import NotchCore
@testable import PhonesModule

/// The build-watch plugin is set up from Test devices and then kept up to date from the app, but only for whoever set
/// it up from Niche's copy.
@Suite struct BuildWatchPluginTests {
    /// A home and app-support folder of its own, with the app's plugin holding `version`.
    struct Rig {
        let root: URL
        let installer: ClaudePluginInstaller

        /// `runner`: with one, a `claude` it runs is found; without, none is, and running any command is a mistake.
        init(version: String = "new", runner: (any PluginCommandRunning)? = nil) throws {
            root = FileManager.default.temporaryDirectory.appending(path: "bw-\(UUID().uuidString)", directoryHint: .isDirectory)
            let bundled = root.appending(path: "Niche.app/Contents/Resources/BuildWatchPlugin", directoryHint: .isDirectory)
            try Self.write(version, to: bundled.appending(path: "plugins/build-watch/hooks/register.tsx"))
            try Self.write("{}", to: bundled.appending(path: ".claude-plugin/marketplace.json"))
            var searchPath = ""
            if runner != nil {
                let bin = root.appending(path: "bin", directoryHint: .isDirectory)
                try Self.write("", to: bin.appending(path: "claude"))
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "claude").path)
                searchPath = bin.path
            }
            installer = ClaudePluginInstaller(
                spec: BuildWatchPlugin.spec,
                paths: .standard(
                    directories: .rooted(at: root), bundledPlugin: bundled, folderName: BuildWatchPlugin.folderName,
                    searchPath: searchPath
                ),
                runner: runner ?? NoCLI()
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

    /// `claude plugin` saying everything is already there, as it does for a marketplace of the same name.
    struct AlreadyThere: PluginCommandRunning {
        func run(_ executable: URL, arguments: [String], environment: [String: String]) async throws -> PluginCommandResult {
            PluginCommandResult(status: 0, stdout: "already exists")
        }
    }

    /// A marketplace of the same name read from another folder makes both commands say "already there", but Niche's
    /// copy is not what Claude Code loads: Set Up says so rather than that it is set up, and changes nothing of theirs.
    @Test func setUpOverAMarketplaceFromAnotherFolderIsNotASuccess() async throws {
        let rig = try Rig(runner: AlreadyThere())
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let theirs = rig.root.appending(path: "theirs").path
        try rig.settings(path: theirs)
        let result = await rig.installer.install()
        #expect(!result.succeeded)
        #expect(result.message.contains("from another folder (\(theirs))"))
        #expect(result.message.contains("claude plugin marketplace remove niche-build-watch"))
        #expect(rig.installer.status() == .notInstalled)
        try rig.settings(enabled: false)
        let off = await rig.installer.install()
        #expect(!off.succeeded && off.message.contains("turned off"), "Niche's own folder, but turned off: said as such")
        try rig.settings()
        #expect(await rig.installer.install().succeeded, "from Niche's own folder: set up")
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

/// The refresh at start, Set Up and Remove all edit Claude Code's settings: each waits for the one before.
@MainActor
@Suite struct PluginWorkTests {
    /// An installer whose `prepare` holds until released, noting what ran in order.
    final class HeldInstaller: HookInstalling {
        let ran = Mutex<[String]>([])
        let held = Mutex<CheckedContinuation<Void, Never>?>(nil)

        func status() -> HookInstallStatus { .installed }
        func plan() -> InstallPlan {
            InstallPlan(cli: nil, installCommands: [], uninstallCommands: [], installSteps: [], uninstallSteps: [],
                        settingsFile: URL(filePath: "/nonexistent"), settingsBefore: "", settingsAfter: "")
        }
        func install() async -> InstallResult { ran.withLock { $0.append("install") }; return InstallResult(succeeded: true, message: "") }
        func uninstall() async -> InstallResult { ran.withLock { $0.append("uninstall") }; return InstallResult(succeeded: true, message: "") }
        func prepare() async -> [String] {
            ran.withLock { $0.append("prepare") }
            await withCheckedContinuation { c in held.withLock { $0 = c } }
            ran.withLock { $0.append("prepared") }
            return []
        }
        var isHolding: Bool { held.withLock { $0 != nil } }
        func release() { held.withLock { $0?.resume(); $0 = nil } }
    }

    @Test func removeWaitsForTheRefreshAtStart() async throws {
        let installer = HeldInstaller()
        let rig = try Rig(pluginInstaller: installer)
        defer { rig.cleanUp() }
        let start = Task { await rig.module.start(rig.env.context(for: .phones)) }
        await waitFor { installer.isHolding }
        #expect(rig.module.isChangingPlugin, "the buttons are off while the refresh runs")
        let remove = Task { await rig.module.removeBuildTracking() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(installer.ran.withLock { $0 } == ["prepare"], "Remove has not started")
        installer.release()
        await start.value
        await remove.value
        #expect(installer.ran.withLock { $0 } == ["prepare", "prepared", "uninstall"])
        #expect(!rig.module.isChangingPlugin)
    }
}
