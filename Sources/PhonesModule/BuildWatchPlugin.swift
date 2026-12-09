import Foundation
import NotchCore

/// The build-watch plugin Niche ships (`Niche.app/Contents/Resources/BuildWatchPlugin`, a marketplace of one): set up
/// from Test devices' settings through `ClaudePluginInstaller`, and from then on refreshed from the app at each start,
/// so the plugin never falls behind the app it talks to.
enum BuildWatchPlugin {
    static let marketplace = "niche-build-watch"
    static let plugin = "build-watch"
    static let folderName = "build-watch-plugin"

    static let spec = ClaudePluginSpec(
        marketplace: marketplace, plugin: plugin, folderName: folderName, requiresOwnFolder: true,
        installedMessage: "Build tracking is set up. New Claude Code sessions report their builds to Niche; restart sessions that are already open.",
        removedMessage: "Build tracking is removed from Claude Code.",
        notRemovedLead: "Niche no longer keeps the plugin up to date, but",
        retryHint: "Use Remove Build Tracking to retry, or run the commands under \u{201C}What this changes\u{201D} in Terminal."
    )

    /// The installer the app uses: the app's copy, and `<appSupport>/build-watch-plugin`.
    static func installer(directories: AppDirectories, bundled: URL?) -> ClaudePluginInstaller {
        ClaudePluginInstaller(
            spec: spec,
            paths: .standard(
                directories: directories, bundledPlugin: bundled, folderName: folderName,
                // Its own: removing build tracking keeps only its newest backup, and must not prune the bridge's.
                backupsName: "build-watch-settings-backups", searchPath: ProcessInfo.processInfo.environment["PATH"]
            ),
            runner: SystemPluginCommandRunner()
        )
    }

    /// The folders Claude Code loads build-watch from by `CLAUDE_CODE_PLUGIN_DIRS`, the way it was set up before Niche
    /// shipped it: in `env` of `~/.claude/settings.json`, or in Niche's own environment. Such a copy takes the place of
    /// the one Niche keeps up to date, so it is named to the user, never changed. A folder counts when its
    /// `.claude-plugin/plugin.json` names the plugin.
    static func loadedTheOldWay(settings: URL, environment: [String: String], home: URL) -> [String] {
        var lists: [String] = []
        if let data = try? Data(contentsOf: settings),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let value = (json["env"] as? [String: Any])?["CLAUDE_CODE_PLUGIN_DIRS"] as? String {
            lists.append(value)
        }
        if let value = environment["CLAUDE_CODE_PLUGIN_DIRS"] { lists.append(value) }
        var found: [String] = []
        for folder in lists.flatMap({ $0.split(whereSeparator: { $0 == ":" || $0 == "," }) }) {
            let named = folder.trimmingCharacters(in: .whitespaces)
            guard !named.isEmpty, !found.contains(named) else { continue }
            let path = named == "~" ? home.path : named.hasPrefix("~/") ? home.path + named.dropFirst() : named
            let manifest = URL(filePath: path, directoryHint: .isDirectory).appending(path: ".claude-plugin/plugin.json")
            guard let data = try? Data(contentsOf: manifest),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  json["name"] as? String == plugin
            else { continue }
            found.append(named)
        }
        return found
    }
}
