import Foundation
import NotchCore

/// The build-watch plugin Niche ships (`Niche.app/Contents/Resources/BuildWatchPlugin`, a marketplace of one), kept up
/// to date for whoever installed it. Claude Code reads a plugin from a folder marketplace in place (seen in 2.1.339: a
/// broken file in the folder fails the next session's load, whatever its cached copy holds), so replacing that folder
/// is the whole update: each session started after it runs the new plugin, one already open keeps the old.
///
/// Nothing is installed here. The copy is refreshed only when Claude Code's settings say the user accepted it: the
/// plugin enabled, from this marketplace, read from `installed`. Anything else (never installed, turned off, or
/// installed from another folder) is left as it is.
struct BuildWatchPlugin: Sendable {
    static let marketplace = "niche-build-watch"
    static let id = "build-watch@\(marketplace)"

    /// The app's copy; `nil` outside the app bundle.
    let bundled: URL?
    /// The copy Claude Code reads: `<appSupport>/build-watch-plugin`.
    let installed: URL
    /// `~/.claude/settings.json`. Read only.
    let claudeSettings: URL

    init(bundled: URL?, installed: URL, claudeSettings: URL) {
        self.bundled = bundled; self.installed = installed; self.claudeSettings = claudeSettings
    }

    init(directories: AppDirectories, bundled: URL?) {
        self.init(
            bundled: bundled,
            installed: directories.appSupport.appending(path: "build-watch-plugin", directoryHint: .isDirectory),
            claudeSettings: directories.home.appending(path: ".claude/settings.json")
        )
    }

    /// The plugin is enabled in Claude Code, from this marketplace, and that marketplace is the `installed` folder.
    func isAccepted() -> Bool {
        guard let data = try? Data(contentsOf: claudeSettings),
              let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (settings["enabledPlugins"] as? [String: Any])?[Self.id] as? Bool == true,
              let market = (settings["extraKnownMarketplaces"] as? [String: Any])?[Self.marketplace] as? [String: Any],
              let source = market["source"] as? [String: Any], source["source"] as? String == "directory",
              let path = source["path"] as? String
        else { return false }
        let expanded = (path as NSString).expandingTildeInPath
        return URL(filePath: expanded, directoryHint: .isDirectory).standardizedFileURL.resolvingSymlinksInPath().path
            == installed.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Replaces the installed copy with the app's when the user accepted it and the two differ. Returns what it did,
    /// for the log; `nil` when nothing needed doing.
    func refresh() -> String? {
        guard isAccepted(), let bundled, FileManager.default.fileExists(atPath: bundled.path),
              !FolderContents.same(bundled, installed)
        else { return nil }
        do {
            try replace(with: bundled)
            return "refreshed the build-watch plugin from the app"
        } catch {
            return "could not refresh the build-watch plugin: \(error.localizedDescription)"
        }
    }

    /// Via a staging folder beside it, so a session starting meanwhile never reads a half-copied plugin.
    private func replace(with source: URL) throws {
        let fm = FileManager.default
        let parent = installed.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(path: ".build-watch-plugin-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        // Gone once swapped in; after a failed copy or swap, not left for the next start to add another beside.
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: source, to: staging)
        if fm.fileExists(atPath: installed.path) {
            _ = try fm.replaceItemAt(installed, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: installed)
        }
    }
}
