import Foundation
import NotchCore
import Testing
@testable import PhonesModule

/// The build-watch plugin's copy is kept up to date from the app, but only for whoever installed it from Niche.
@Suite struct BuildWatchPluginTests {
    /// A home and app-support folder of its own, with the app's plugin holding `version`.
    struct Rig {
        let root: URL
        let plugin: BuildWatchPlugin

        init(version: String = "new") throws {
            root = FileManager.default.temporaryDirectory.appending(path: "bw-\(UUID().uuidString)", directoryHint: .isDirectory)
            let dirs = AppDirectories.rooted(at: root)
            let bundled = root.appending(path: "Niche.app/Contents/Resources/BuildWatchPlugin", directoryHint: .isDirectory)
            try Self.write(version, to: bundled.appending(path: "plugins/build-watch/hooks/register.tsx"))
            plugin = BuildWatchPlugin(directories: dirs, bundled: bundled)
        }

        static func write(_ text: String, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        /// Claude Code's settings, with the plugin enabled or not, from a folder marketplace at `path`.
        func settings(enabled: Bool = true, path: String? = nil) throws {
            let json: [String: Any] = [
                "enabledPlugins": [BuildWatchPlugin.id: enabled],
                "extraKnownMarketplaces": [
                    BuildWatchPlugin.marketplace: ["source": ["source": "directory", "path": path ?? plugin.installed.path]],
                ],
            ]
            try FileManager.default.createDirectory(at: plugin.claudeSettings.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: json).write(to: plugin.claudeSettings)
        }

        var installedVersion: String? {
            try? String(contentsOf: plugin.installed.appending(path: "plugins/build-watch/hooks/register.tsx"), encoding: .utf8)
        }
    }

    @Test func anInstalledCopyIsRefreshedFromTheApp() throws {
        let rig = try Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        try rig.settings()
        try Rig.write("old", to: rig.plugin.installed.appending(path: "plugins/build-watch/hooks/register.tsx"))
        let gone = rig.plugin.installed.appending(path: "plugins/build-watch/hooks/removed.tsx")
        try Rig.write("a file the app no longer has", to: gone)
        #expect(rig.plugin.refresh() == "refreshed the build-watch plugin from the app")
        #expect(rig.installedVersion == "new")
        #expect(!FileManager.default.fileExists(atPath: gone.path), "the copy is the app's, not the two merged")
        let left = try FileManager.default.contentsOfDirectory(atPath: rig.plugin.installed.deletingLastPathComponent().path)
        #expect(!left.contains { $0.hasPrefix(".build-watch-plugin-staging") }, "no staging folder left behind")
        #expect(rig.plugin.refresh() == nil, "the same already: nothing to do")
    }

    @Test func nothingIsInstalledForSomeoneWhoNeverAccepted() throws {
        let rig = try Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        #expect(rig.plugin.refresh() == nil, "no settings at all")
        try rig.settings(enabled: false)
        #expect(rig.plugin.refresh() == nil, "turned off in Claude Code")
        try rig.settings(path: rig.root.appending(path: "elsewhere").path)
        #expect(rig.plugin.refresh() == nil, "installed from another folder")
        #expect(!FileManager.default.fileExists(atPath: rig.plugin.installed.path))
    }
}
