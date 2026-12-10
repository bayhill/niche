import Foundation
import NotchCore
import Testing
@testable import ClaudeAgentsModule
@testable import NotchCore

@Suite struct InstallerTests {
    struct Setup {
        let root: URL
        let dirs: AppDirectories
        let cli: URL
        let paths: HookInstaller.Paths
        let settings: URL

        init(withCLI: Bool = true, settingsJSON: String? = #"{"model":"opus","enabledPlugins":{"formatter@team-tools":true},"permissions":{"allow":["Bash(ls)"]}}"#) throws {
            root = try Fixture.tempDir("installer")
            dirs = .rooted(at: root)
            let fm = FileManager.default
            for d in [dirs.appSupport, dirs.home.appending(path: ".claude"), dirs.home.appending(path: ".local/bin")] {
                try fm.createDirectory(at: d, withIntermediateDirectories: true)
            }
            cli = dirs.home.appending(path: ".local/bin/claude")
            if withCLI {
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cli)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
            }
            settings = dirs.home.appending(path: ".claude/settings.json")
            if let settingsJSON { try Data(settingsJSON.utf8).write(to: settings) }
            paths = .standard(directories: dirs, bundledPlugin: Fixture.repoRoot.appending(path: "Support/ClaudePlugin"), searchPath: "")
        }

        func installer(_ runner: RecordingRunner) -> HookInstaller {
            HookInstaller(paths: paths, runner: runner, now: { Fixture.t0 }, baseEnvironment: ["PATH": "/usr/bin:/bin"])
        }

        func settingsObject() throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func planShowsExactCommandsAndSettingsChange() throws {
        let s = try Setup()
        defer { s.cleanUp() }
        let plan = s.installer(RecordingRunner(settings: s.settings)).plan()
        let pluginDir = s.dirs.appSupport.appending(path: "claude-plugin").path
        #expect(plan.cli == s.cli)
        #expect(plan.installCommands == [
            PlannedCommand(executable: s.cli, arguments: ["plugin", "marketplace", "add", pluginDir, "--scope", "user"]),
            PlannedCommand(executable: s.cli, arguments: ["plugin", "install", "niche-bridge@niche-local", "--scope", "user"]),
        ])
        #expect(plan.uninstallCommands.map(\.arguments) == [
            ["plugin", "uninstall", "niche-bridge@niche-local", "--scope", "user"],
            ["plugin", "marketplace", "remove", "niche-local", "--scope", "user"],
        ])
        #expect(plan.settingsBefore == """
        {
          "enabledPlugins" : {
            "formatter@team-tools" : true
          }
        }
        """)
        #expect(plan.settingsAfter == """
        {
          "enabledPlugins" : {
            "formatter@team-tools" : true,
            "niche-bridge@niche-local" : true
          },
          "extraKnownMarketplaces" : {
            "niche-local" : {
              "source" : {
                "path" : "\(pluginDir)",
                "source" : "directory"
              }
            }
          }
        }
        """)
        #expect(!plan.settingsBefore.contains("permissions"), "only the relevant keys are shown")
        #expect(PlannedCommand(executable: s.cli, arguments: ["add", "/a b/it's"]).display == "\(s.cli.path) add '/a b/it'\\''s'")
    }

    @Test func installCopiesBacksUpAndRunsButLeavesTheSpoolToTheModule() async throws {
        let s = try Setup()
        defer { s.cleanUp() }
        let runner = RecordingRunner(settings: s.settings)
        let installer = s.installer(runner)
        #expect(installer.status() == .notInstalled)
        let originalSettings = try Data(contentsOf: s.settings)

        let result = await installer.install()
        #expect(result.succeeded, "\(result.message) \(result.log)")
        let calls = await runner.calls
        #expect(calls.map(\.arguments) == installer.plan().installCommands.map(\.arguments))
        #expect(calls.allSatisfy { $0.executable == s.cli })

        let fm = FileManager.default
        #expect(fm.fileExists(atPath: s.paths.installedPlugin.appending(path: ".claude-plugin/marketplace.json").path))
        #expect(fm.isExecutableFile(atPath: s.paths.installedPlugin.appending(path: "plugins/niche-bridge/scripts/forward.sh").path))
        #expect(!fm.fileExists(atPath: s.paths.spool!.path), "the module creates the spool, only with alerts enabled")
        let backups = try fm.contentsOfDirectory(atPath: s.paths.backups.path)
        #expect(backups.count == 1 && backups[0].hasPrefix("settings-") && backups[0].hasSuffix(".json"))
        #expect(try Data(contentsOf: s.paths.backups.appending(path: backups[0])) == originalSettings)
        #expect(result.message.contains(s.paths.backups.path), "the result says where the backup is")
        #expect(installer.status() == .installed)
        let after = try s.settingsObject()
        #expect(after["model"] as? String == "opus", "other keys untouched by our (simulated) CLI")
        #expect(HookInstaller.sameContents(s.paths.bundledPlugin!, s.paths.installedPlugin))
    }

    @Test func uninstallReversesEverything() async throws {
        let s = try Setup()
        defer { s.cleanUp() }
        let runner = RecordingRunner(settings: s.settings)
        let installer = s.installer(runner)
        _ = await installer.install()
        try installer.backupSettings()
        try installer.backupSettings()
        let installed = try Data(contentsOf: s.settings)
        let result = await installer.uninstall()
        #expect(result.succeeded, "\(result.message) \(result.log)")
        let calls = await runner.calls
        #expect(calls.suffix(2).map(\.arguments) == installer.plan().uninstallCommands.map(\.arguments))
        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: s.paths.spool!.path))
        #expect(!fm.fileExists(atPath: s.paths.installedPlugin.path))
        let left = try fm.contentsOfDirectory(atPath: s.paths.backups.path)
        #expect(left.count == 1, "only the newest backup is kept once the plugin is gone")
        let kept = s.paths.backups.appending(path: try #require(left.first))
        #expect(try Data(contentsOf: kept) == installed, "the copy taken just before the uninstall")
        #expect(try fm.attributesOfItem(atPath: kept.path)[.posixPermissions] as? Int == 0o600)
        #expect(result.message.contains(kept.path))
        #expect(installer.status() == .notInstalled)
        let settings = try s.settingsObject()
        #expect((settings["enabledPlugins"] as? [String: Any])?["niche-bridge@niche-local"] == nil)
        #expect((settings["enabledPlugins"] as? [String: Any])?["formatter@team-tools"] as? Bool == true)
    }

    @Test func cliNotFound() async throws {
        let s = try Setup(withCLI: false)
        defer { s.cleanUp() }
        let runner = RecordingRunner(settings: s.settings)
        let installer = s.installer(runner)
        #expect(installer.status() == .cliNotFound)
        #expect(installer.plan().cli == nil)
        let result = await installer.install()
        #expect(!result.succeeded && result.message.contains("not found"))
        #expect(await runner.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: s.paths.spool!.path))
        #expect(!FileManager.default.fileExists(atPath: s.paths.installedPlugin.path))
    }

    @Test func failedPluginInstallRollsBackTheMarketplace() async throws {
        let s = try Setup()
        defer { s.cleanUp() }
        let runner = RecordingRunner(settings: s.settings, failOn: "install")
        let installer = s.installer(runner)
        let result = await installer.install()
        #expect(!result.succeeded && result.message.contains("removed again"))
        #expect(result.log.contains { $0.contains("exit 1") && $0.contains("boom") })
        let calls = await runner.calls.map(\.arguments)
        #expect(calls.first == ["plugin", "marketplace", "add", s.paths.installedPlugin.path, "--scope", "user"])
        #expect(calls.last == ["plugin", "marketplace", "remove", "niche-local", "--scope", "user"])
        let settings = try s.settingsObject()
        #expect((settings["extraKnownMarketplaces"] as? [String: Any])?["niche-local"] == nil, "no marketplace entry left behind")
        #expect(installer.status() == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: s.paths.spool!.path))
    }

    @Test func retryAfterPartialInstallSucceeds() async throws {
        let s = try Setup(settingsJSON: #"{"extraKnownMarketplaces":{"niche-local":{"source":{"source":"directory","path":"/x"}}}}"#)
        defer { s.cleanUp() }
        let installer = s.installer(RecordingRunner(settings: s.settings))
        let result = await installer.install()
        #expect(result.succeeded)
        #expect(installer.status() == .installed)
        #expect(HookInstaller.alreadyPresent(ProcessResult(status: 1, stderr: "Marketplace 'niche-local' already exists")))
        #expect(HookInstaller.alreadyPresent(ProcessResult(status: 0, stdout: "Plugin \"x\" is already installed (scope: user)")))
        #expect(!HookInstaller.alreadyPresent(ProcessResult(status: 1, stderr: "boom")))
    }

    @Test func backupsArePrivateAndFew() throws {
        let s = try Setup()
        defer { s.cleanUp() }
        let installer = s.installer(RecordingRunner(settings: s.settings))
        var made: [URL] = []
        for _ in 0..<5 { made.append(try #require(try installer.backupSettings())) }
        let fm = FileManager.default
        let left = try fm.contentsOfDirectory(atPath: s.paths.backups.path).sorted()
        #expect(left.count == HookInstaller.backupsKept)
        #expect(Set(left) == Set(made.suffix(3).map(\.lastPathComponent)), "the newest are kept")
        for name in left {
            let perms = try fm.attributesOfItem(atPath: s.paths.backups.appending(path: name).path)[.posixPermissions] as? Int
            #expect(perms == 0o600)
        }
        #expect(try fm.attributesOfItem(atPath: s.paths.backups.path)[.posixPermissions] as? Int == 0o700)
    }

    @Test func uninstallWithoutCLIStillSilencesAndSaysWhatIsLeft() async throws {
        let s = try Setup(withCLI: false, settingsJSON: #"{"enabledPlugins":{"niche-bridge@niche-local":true},"extraKnownMarketplaces":{"niche-local":{"source":{"source":"directory","path":"/x"}}}}"#)
        defer { s.cleanUp() }
        try FileManager.default.createDirectory(at: s.paths.spool!, withIntermediateDirectories: true)
        let installer = s.installer(RecordingRunner(settings: s.settings))
        #expect(installer.status() == .installed)
        let result = await installer.uninstall()
        #expect(!result.succeeded && result.message.contains("not found"))
        #expect(!FileManager.default.fileExists(atPath: s.paths.spool!.path))
        try installer.backupSettings()
        _ = await installer.uninstall()
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.paths.backups.path).count == HookInstaller.backupsKept,
                "a failed removal keeps the usual backups, for a retry or a restore")
    }

    @Test func prepareRefreshesAnOutdatedCopyOnlyWhenInstalled() async throws {
        let s = try Setup()
        defer { s.cleanUp() }
        let runner = RecordingRunner(settings: s.settings)
        let installer = s.installer(runner)
        _ = await installer.install()
        let script = s.paths.installedPlugin.appending(path: "plugins/niche-bridge/scripts/forward.sh")
        try Data("old".utf8).write(to: script)
        _ = await installer.prepare()
        #expect(HookInstaller.sameContents(s.paths.bundledPlugin!, s.paths.installedPlugin))
        #expect(!FileManager.default.fileExists(atPath: s.paths.spool!.path), "prepare never switches alerts on")

        let fresh = try Setup()
        defer { fresh.cleanUp() }
        _ = await fresh.installer(RecordingRunner(settings: fresh.settings)).prepare()
        #expect(!FileManager.default.fileExists(atPath: fresh.paths.installedPlugin.path), "not installed: prepare touches nothing")
    }

    /// Claude Code runs its own copy of the plugin, at the version it installed: an older one is updated through the
    /// CLI. The same version, or nothing registered, runs nothing.
    @Test func prepareUpdatesWhatClaudeCodeRunsWhenItsVersionDiffers() async throws {
        let s = try Setup()
        defer { s.cleanUp() }
        let runner = RecordingRunner(settings: s.settings)
        let installer = s.installer(runner)
        _ = await installer.install()
        let installedCalls = await runner.calls.count
        let bundled = try #require(installer.pluginVersion(in: s.paths.bundledPlugin!))

        func register(_ version: String?) throws {
            let registry = s.paths.claudeInstalledPlugins
            try FileManager.default.createDirectory(at: registry.deletingLastPathComponent(), withIntermediateDirectories: true)
            let entry = version.map { #"[{"scope":"user","installPath":"/x/\#($0)","version":"\#($0)"}]"# } ?? "[]"
            try Data(#"{"version":2,"plugins":{"niche-bridge@niche-local":\#(entry)}}"#.utf8).write(to: registry)
        }

        #expect(await installer.prepare().isEmpty, "no installed_plugins.json: nothing to compare, nothing run")
        try register(nil)
        #expect(await installer.prepare().isEmpty)
        try register(bundled)
        #expect(await installer.prepare().isEmpty, "already at the bundled version")
        #expect(await runner.calls.count == installedCalls)

        try register("1.0.1")
        let log = await installer.prepare()
        let calls = await runner.calls.dropFirst(installedCalls).map(\.arguments)
        #expect(calls == [
            ["plugin", "marketplace", "update", "niche-local"],
            ["plugin", "update", "niche-bridge@niche-local", "--scope", "user"],
        ])
        #expect(await runner.calls.last?.executable == s.cli)
        #expect(log.first == "Claude Code runs niche-bridge 1.0.1, the app has \(bundled): updating")
        #expect(log.count == 4, "both commands and what Claude Code has now")
    }

    @Test func prepareStopsAtAFailedUpdateAndWithoutTheCLI() async throws {
        let s = try Setup()
        defer { s.cleanUp() }
        let runner = RecordingRunner(settings: s.settings, failOn: "update")
        let installer = s.installer(runner)
        _ = await installer.install()
        let before = await runner.calls.count
        let registry = s.paths.claudeInstalledPlugins
        try FileManager.default.createDirectory(at: registry.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"plugins":{"niche-bridge@niche-local":[{"scope":"user","version":"1.0.1"}]}}"#.utf8).write(to: registry)
        let log = await installer.prepare()
        #expect(await runner.calls.count == before + 1, "the marketplace failed: the plugin is not updated")
        #expect(log.last?.contains("exit 1") == true)

        try FileManager.default.removeItem(at: s.cli)
        let without = await installer.prepare()
        #expect(await runner.calls.count == before + 1)
        #expect(without.last?.hasSuffix("but the claude CLI was not found") == true)
    }

    @Test func missingSettingsFileIsFine() throws {
        let s = try Setup(settingsJSON: nil)
        defer { s.cleanUp() }
        let installer = s.installer(RecordingRunner(settings: s.settings))
        #expect(installer.status() == .notInstalled)
        #expect(installer.plan().settingsBefore == "{\n\n}" || installer.plan().settingsBefore == "{}")
        #expect(try installer.backupSettings() == nil)
    }
}
