import Foundation
import NotchCore

/// The `niche-bridge` plugin: the alerts' half in Claude Code, shipped in `Contents/Resources/ClaudePlugin`.
public typealias HookInstaller = ClaudePluginInstaller

extension ClaudePluginInstaller {
    public static let marketplace = "niche-local"
    public static let plugin = "niche-bridge"
    public static var pluginID: String { "\(plugin)@\(marketplace)" }

    /// The bridge, with the spool it drops events in, at `paths`.
    public static func bridge(paths: Paths) -> ClaudePluginSpec {
        ClaudePluginSpec(
            marketplace: marketplace, plugin: plugin, folderName: "claude-plugin", executables: ["scripts/forward.sh"],
            extraInstallSteps: paths.spool.map { ["While Niche runs with alerts on, keep \($0.path) for the plugin to drop events in"] } ?? [],
            extraUninstallSteps: paths.spool.map { ["Turn alerts off and remove \($0.path) (nothing more is collected)"] } ?? [],
            installedMessage: "Alerts are on. New sessions report to Niche; run /reload-plugins in sessions that are already open.",
            removedMessage: "Alerts are off and the plugin is removed from Claude Code.",
            notRemovedLead: "Alerts are off and nothing is collected, but",
            retryHint: "Use Remove from Claude Code to retry, or run the commands under \u{201C}What this changes\u{201D} in Terminal."
        )
    }

    /// The bridge's installer: its spool, and its copy in `<appSupport>/claude-plugin`, as before.
    public init(
        paths: Paths, runner: any ProcessRunning, now: @escaping @Sendable () -> Date = { Date() },
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.init(spec: Self.bridge(paths: paths), paths: paths, runner: runner, now: now, baseEnvironment: baseEnvironment)
    }
}

extension ClaudePluginInstaller.Paths {
    /// The bridge's paths: `<appSupport>/claude-plugin`, and its spool `<appSupport>/claude-events`.
    public static func standard(directories: AppDirectories, bundledPlugin: URL?, searchPath: String? = nil) -> Self {
        standard(
            directories: directories, bundledPlugin: bundledPlugin, folderName: "claude-plugin", spoolName: "claude-events",
            searchPath: searchPath
        )
    }
}

/// The names the installer's process types had while it lived here.
public typealias ProcessResult = PluginCommandResult
public typealias ProcessRunning = PluginCommandRunning
public typealias SystemProcessRunner = SystemPluginCommandRunner
