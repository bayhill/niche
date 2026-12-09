import Foundation

// MARK: - Running processes

public struct PluginCommandResult: Sendable, Equatable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
    public init(status: Int32, stdout: String = "", stderr: String = "") {
        self.status = status; self.stdout = stdout; self.stderr = stderr
    }
}

public protocol PluginCommandRunning: Sendable {
    func run(_ executable: URL, arguments: [String], environment: [String: String]) async throws -> PluginCommandResult
}

/// Runs a command with stdin closed and its output captured, killing it after `timeout`.
public struct SystemPluginCommandRunner: PluginCommandRunning {
    public var timeout: TimeInterval
    public init(timeout: TimeInterval = 120) { self.timeout = timeout }

    /// `Process` is not `Sendable`, but `terminate()` and `isRunning` are safe to call from any thread.
    private final class Box: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }
    }

    public func run(_ executable: URL, arguments: [String], environment: [String: String]) async throws -> PluginCommandResult {
        let fm = FileManager.default
        let outURL = fm.temporaryDirectory.appending(path: "niche-run-\(UUID().uuidString).out")
        let errURL = fm.temporaryDirectory.appending(path: "niche-run-\(UUID().uuidString).err")
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)
        defer { try? fm.removeItem(at: outURL); try? fm.removeItem(at: errURL) }
        let out = try FileHandle(forWritingTo: outURL)
        let err = try FileHandle(forWritingTo: errURL)

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        let box = Box(process)
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if box.process.isRunning { box.process.terminate() }
            }
        }
        try? out.close(); try? err.close()
        let stdout = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        let stderr = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        return PluginCommandResult(status: status, stdout: stdout, stderr: stderr)
    }
}

// MARK: - Plan and results

public enum HookInstallStatus: Sendable, Equatable {
    case notInstalled
    case installed
    /// Not installed, and no `claude` executable was found to install with.
    case cliNotFound
}

public struct PlannedCommand: Sendable, Equatable {
    public var executable: URL
    public var arguments: [String]
    public init(executable: URL, arguments: [String]) { self.executable = executable; self.arguments = arguments }

    /// The command as you would type it in a shell.
    public var display: String { ([executable.path] + arguments).map(Self.quote).joined(separator: " ") }

    static func quote(_ s: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "@%+=:,./-_"))
        if !s.isEmpty, s.unicodeScalars.allSatisfy(safe.contains) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public struct InstallPlan: Sendable, Equatable {
    /// The `claude` executable that will run the commands; `nil` when none was found.
    public var cli: URL?
    public var installCommands: [PlannedCommand]
    public var uninstallCommands: [PlannedCommand]
    /// What `install()` does on disk besides the commands, in order, in plain words.
    public var installSteps: [String]
    public var uninstallSteps: [String]
    public var settingsFile: URL
    /// The `enabledPlugins` and `extraKnownMarketplaces` part of settings.json, now and after installing.
    public var settingsBefore: String
    public var settingsAfter: String

    public init(
        cli: URL?, installCommands: [PlannedCommand], uninstallCommands: [PlannedCommand], installSteps: [String],
        uninstallSteps: [String], settingsFile: URL, settingsBefore: String, settingsAfter: String
    ) {
        self.cli = cli; self.installCommands = installCommands; self.uninstallCommands = uninstallCommands
        self.installSteps = installSteps; self.uninstallSteps = uninstallSteps; self.settingsFile = settingsFile
        self.settingsBefore = settingsBefore; self.settingsAfter = settingsAfter
    }
}

public struct InstallResult: Sendable, Equatable {
    public var succeeded: Bool
    /// One sentence for the user.
    public var message: String
    /// Each command with its exit status and output, and each file step.
    public var log: [String]
    public init(succeeded: Bool, message: String, log: [String] = []) {
        self.succeeded = succeeded; self.message = message; self.log = log
    }
}

/// The installer as the module sees it, so the sample module can use a fake that touches nothing.
public protocol HookInstalling: Sendable {
    func status() -> HookInstallStatus
    func plan() -> InstallPlan
    func install() async -> InstallResult
    func uninstall() async -> InstallResult
    /// Called at start: when installed, refresh the plugin copy from the app bundle, and have Claude Code take up a
    /// newer version. Returns what it did, for the log; empty when nothing needed doing.
    func prepare() async -> [String]
}

// MARK: - Installer

/// One plugin Niche ships inside the app, in a folder marketplace of its own, and what installing it says and does
/// besides the shared steps.
public struct ClaudePluginSpec: Sendable, Equatable {
    /// The marketplace's name, as in its `marketplace.json`.
    public var marketplace: String
    /// The plugin's name, as in its `plugin.json`.
    public var plugin: String
    public var id: String { "\(plugin)@\(marketplace)" }
    /// The folder under Application Support that Claude Code reads the marketplace from.
    public var folderName: String
    /// Files to make executable after a copy, relative to the plugin's own folder.
    public var executables: [String]
    /// Installed only when Claude Code reads it from `folderName`: a plugin of the same id from a marketplace of the
    /// user's own elsewhere is theirs, and never refreshed from the app.
    public var requiresOwnFolder: Bool
    /// What install and uninstall do besides the shared steps, in plain words, last.
    public var extraInstallSteps: [String]
    public var extraUninstallSteps: [String]
    /// What the user reads once it is installed, once it is removed, and before "Claude Code still lists the plugin"
    /// when removing it failed; then how to retry.
    public var installedMessage: String
    public var removedMessage: String
    public var notRemovedLead: String
    public var retryHint: String

    public init(
        marketplace: String, plugin: String, folderName: String, executables: [String] = [], requiresOwnFolder: Bool = false,
        extraInstallSteps: [String] = [], extraUninstallSteps: [String] = [], installedMessage: String,
        removedMessage: String, notRemovedLead: String, retryHint: String
    ) {
        self.marketplace = marketplace; self.plugin = plugin; self.folderName = folderName; self.executables = executables
        self.requiresOwnFolder = requiresOwnFolder; self.extraInstallSteps = extraInstallSteps
        self.extraUninstallSteps = extraUninstallSteps; self.installedMessage = installedMessage
        self.removedMessage = removedMessage; self.notRemovedLead = notRemovedLead; self.retryHint = retryHint
    }
}

/// Installs a plugin Niche ships (`spec`) into the user's Claude Code configuration via the `claude` CLI, only when
/// asked, and keeps the copy Claude Code reads up to date with the app's. Paths and the process runner are injected;
/// nothing here runs on its own.
public struct ClaudePluginInstaller: HookInstalling {
    public let spec: ClaudePluginSpec

    public struct Paths: Sendable, Equatable {
        /// `Niche.app/Contents/Resources/ClaudePlugin` (the marketplace root). `nil` outside the app bundle.
        public var bundledPlugin: URL?
        /// Stable copy that Claude Code loads in place: `<appSupport>/<spec.folderName>`.
        public var installedPlugin: URL
        /// Where the bridge drops events: `<appSupport>/claude-events`.
        /// Where a plugin drops events for Niche, removed on uninstall; `nil` for one that has none.
        public var spool: URL?
        /// Timestamped copies of settings.json taken before every change: `<appSupport>/<backupsName>`.
        public var backups: URL
        /// `~/.claude/settings.json`. Read here, written only by the `claude` CLI.
        public var claudeSettings: URL
        /// Where to look for the `claude` executable, in order.
        public var cliCandidates: [URL]
        /// `~/.claude/plugins/installed_plugins.json`: the version of each plugin Claude Code runs, from its own copy
        /// in its cache, not from `installedPlugin`. Read only.
        public var claudeInstalledPlugins: URL {
            claudeSettings.deletingLastPathComponent().appending(path: "plugins/installed_plugins.json")
        }

        public init(bundledPlugin: URL?, installedPlugin: URL, spool: URL?, backups: URL, claudeSettings: URL, cliCandidates: [URL]) {
            self.bundledPlugin = bundledPlugin; self.installedPlugin = installedPlugin; self.spool = spool
            self.backups = backups; self.claudeSettings = claudeSettings; self.cliCandidates = cliCandidates
        }

        public static func standard(
            directories: AppDirectories, bundledPlugin: URL?, folderName: String, spoolName: String? = nil,
            backupsName: String = "claude-settings-backups", searchPath: String? = nil
        ) -> Paths {
            let home = directories.home
            var candidates = [
                home.appending(path: ".local/bin/claude"), home.appending(path: ".claude/local/claude"),
                URL(filePath: "/opt/homebrew/bin/claude"), URL(filePath: "/usr/local/bin/claude"),
                home.appending(path: ".npm-global/bin/claude"), home.appending(path: ".bun/bin/claude"),
                home.appending(path: ".volta/bin/claude"),
            ]
            for dir in (searchPath ?? "").split(separator: ":") where !dir.isEmpty {
                let url = URL(filePath: String(dir), directoryHint: .isDirectory).appending(path: "claude")
                if !candidates.contains(url) { candidates.append(url) }
            }
            return Paths(
                bundledPlugin: bundledPlugin,
                installedPlugin: directories.appSupport.appending(path: folderName, directoryHint: .isDirectory),
                spool: spoolName.map { directories.appSupport.appending(path: $0, directoryHint: .isDirectory) },
                backups: directories.appSupport.appending(path: backupsName, directoryHint: .isDirectory),
                claudeSettings: home.appending(path: ".claude/settings.json"),
                cliCandidates: candidates
            )
        }
    }

    public let paths: Paths
    public let runner: any PluginCommandRunning
    public let now: @Sendable () -> Date
    public let baseEnvironment: [String: String]

    public init(
        spec: ClaudePluginSpec, paths: Paths, runner: any PluginCommandRunning, now: @escaping @Sendable () -> Date = { Date() },
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.spec = spec; self.paths = paths; self.runner = runner; self.now = now; self.baseEnvironment = baseEnvironment
    }

    // MARK: Status and plan

    public func locateCLI() -> URL? {
        paths.cliCandidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public func status() -> HookInstallStatus {
        if isInstalled(in: readSettings()) { return .installed }
        return locateCLI() == nil ? .cliNotFound : .notInstalled
    }

    public func plan() -> InstallPlan {
        let cli = locateCLI() ?? URL(filePath: "claude")
        let settings = readSettings()
        var before: [String: Any] = [:]
        for key in ["enabledPlugins", "extraKnownMarketplaces"] { if let v = settings?[key] { before[key] = v } }
        var after = before
        var enabled = after["enabledPlugins"] as? [String: Any] ?? [:]
        enabled[spec.id] = true
        after["enabledPlugins"] = enabled
        var markets = after["extraKnownMarketplaces"] as? [String: Any] ?? [:]
        markets[spec.marketplace] = ["source": ["source": "directory", "path": paths.installedPlugin.path]]
        after["extraKnownMarketplaces"] = markets

        let stamp = "<timestamp>"
        let fileName = settingsBackupName(stamp)
        return InstallPlan(
            cli: locateCLI(),
            installCommands: [
                PlannedCommand(executable: cli, arguments: ["plugin", "marketplace", "add", paths.installedPlugin.path, "--scope", "user"]),
                PlannedCommand(executable: cli, arguments: ["plugin", "install", spec.id, "--scope", "user"]),
            ],
            uninstallCommands: [
                PlannedCommand(executable: cli, arguments: ["plugin", "uninstall", spec.id, "--scope", "user"]),
                PlannedCommand(executable: cli, arguments: ["plugin", "marketplace", "remove", spec.marketplace, "--scope", "user"]),
            ],
            installSteps: [
                "Copy the plugin from the app to \(paths.installedPlugin.path)",
                "Back up \(paths.claudeSettings.path) to \(paths.backups.appending(path: fileName).path)",
                "Run the two commands below (if the second fails, the first is undone)",
            ] + spec.extraInstallSteps,
            uninstallSteps: spec.extraUninstallSteps + [
                "Back up \(paths.claudeSettings.path) to \(paths.backups.path)",
                "Run the two uninstall commands",
                "Remove \(paths.installedPlugin.path), and all but the newest settings backup",
            ],
            settingsFile: paths.claudeSettings,
            settingsBefore: settings == nil && FileManager.default.fileExists(atPath: paths.claudeSettings.path)
                ? "(settings.json could not be read)" : Self.render(before),
            settingsAfter: Self.render(after)
        )
    }

    // MARK: Install / uninstall

    /// Copies the plugin, backs up settings.json, then runs `marketplace add` and `plugin install`. Either being
    /// already present counts as success, so a retry after a partial failure works. If `plugin install` fails, the
    /// marketplace entry is removed again. It does not switch alerts on; the module does that on success.
    public func install() async -> InstallResult {
        var log: [String] = []
        guard let cli = locateCLI() else {
            return InstallResult(succeeded: false, message: "Claude Code's command-line tool (claude) was not found. Install Claude Code, then try again.")
        }
        guard let source = paths.bundledPlugin,
              FileManager.default.fileExists(atPath: source.appending(path: ".claude-plugin/marketplace.json").path)
        else {
            return InstallResult(succeeded: false, message: "The plugin is missing from the app bundle. Reinstall Niche and try again.")
        }
        let backup: URL?
        do {
            try copyPlugin(from: source)
            log.append("Copied plugin to \(paths.installedPlugin.path)")
            backup = try backupSettings()
            if let backup { log.append("Backed up settings.json to \(backup.path)") }
        } catch {
            return InstallResult(succeeded: false, message: "Could not prepare the plugin: \(error.localizedDescription)", log: log)
        }
        let note = backupNote(backup)
        let commands = plan().installCommands.map { PlannedCommand(executable: cli, arguments: $0.arguments) }
        guard let add = await run(commands[0], log: &log), add.status == 0 || Self.alreadyPresent(add) else {
            return InstallResult(succeeded: false, message: "Claude Code could not add the plugin's marketplace, so nothing was changed. Check the details below.\(note)", log: log)
        }
        if let install = await run(commands[1], log: &log), install.status == 0 || Self.alreadyPresent(install) {
            // "Already there" can mean a marketplace of the same name that Claude Code reads from another folder: the
            // user's own, never refreshed from the app, so not set up. Said, and left as it is.
            let settings = readSettings()
            if spec.requiresOwnFolder, !isInstalled(in: settings) {
                return InstallResult(succeeded: false, message: "\(notSetUp(settings))\(note)", log: log)
            }
            return InstallResult(
                succeeded: true,
                message: "\(spec.installedMessage)\(note)",
                log: log
            )
        }
        log.append("Rolling back")
        for command in plan().uninstallCommands {
            _ = await run(PlannedCommand(executable: cli, arguments: command.arguments), log: &log)
        }
        let rolledBack = !declaresMarketplace(in: readSettings()) && !isEnabled(in: readSettings())
        return InstallResult(
            succeeded: false,
            message: rolledBack
                ? "Claude Code could not install the plugin, so its marketplace entry was removed again. Check the details below.\(note)"
                : "Claude Code could not install the plugin, and removing its marketplace entry also failed. \(spec.retryHint)\(note)",
            log: log
        )
    }

    public func uninstall() async -> InstallResult {
        var log: [String] = []
        let fm = FileManager.default
        if let spool = paths.spool, fm.fileExists(atPath: spool.path) {
            try? fm.removeItem(at: spool)
            log.append("Removed \(spool.path)")
        }
        let backup = try? backupSettings()
        if let backup { log.append("Backed up settings.json to \(backup.path)") }
        let note = backupNote(backup)
        let cli = locateCLI()
        if let cli {
            for command in plan().uninstallCommands {
                _ = await run(PlannedCommand(executable: cli, arguments: command.arguments), log: &log)
            }
        }
        let settings = readSettings()
        if isEnabled(in: settings) || declaresMarketplace(in: settings) {
            let why = cli == nil ? "Claude Code's command-line tool was not found, so" : "Claude Code did not confirm the removal, so"
            return InstallResult(
                succeeded: false,
                message: "\(spec.notRemovedLead) \(why) Claude Code still lists the plugin. \(spec.retryHint)\(note)",
                log: log
            )
        }
        if fm.fileExists(atPath: paths.installedPlugin.path) {
            try? fm.removeItem(at: paths.installedPlugin)
            log.append("Removed \(paths.installedPlugin.path)")
        }
        // Each backup is a copy of settings.json, which can hold tokens: once the plugin is gone, keep only the newest.
        if fm.fileExists(atPath: paths.backups.path) {
            pruneBackups(keeping: 1, newest: backup)
            log.append("Kept only the newest settings.json backup in \(paths.backups.path)")
        }
        return InstallResult(
            succeeded: true, message: "\(spec.removedMessage)\(backupNote(backup, kept: 1))", log: log
        )
    }

    /// Refreshes the installed plugin copy from the app bundle when the plugin is registered and the copy differs.
    /// Never creates the spool: that is the module's job, and only while alerts are enabled.
    ///
    /// Claude Code 2.1.339 reads a plugin from a folder marketplace in place (a broken file in the folder fails the next
    /// session's load, whatever its cache holds), so the refreshed folder is the update. Older versions ran their own
    /// copy in the cache, at the version they installed, so when the version Claude Code has registered differs from
    /// the bundled one, the marketplace is also re-read and the plugin updated through the `claude` CLI, as install
    /// does. Open sessions take either up when they next start. Nothing registered, or no CLI: left as it is, and said
    /// in the log.
    public func prepare() async -> [String] {
        guard status() == .installed else { return [] }
        let fm = FileManager.default
        var log: [String] = []
        if let source = paths.bundledPlugin, fm.fileExists(atPath: source.path),
           !Self.sameContents(source, paths.installedPlugin) {
            do {
                try copyPlugin(from: source)
                log.append("refreshed the plugin copy from the app")
            } catch {
                log.append("could not refresh the plugin copy: \(error.localizedDescription)")
            }
        }
        guard let bundled = paths.bundledPlugin.flatMap(pluginVersion(in:)),
              let registered = registeredVersion(), registered != bundled
        else { return log }
        guard let cli = locateCLI() else {
            log.append("Claude Code runs \(spec.plugin) \(registered), the app has \(bundled), but the claude CLI was not found")
            return log
        }
        log.append("Claude Code runs \(spec.plugin) \(registered), the app has \(bundled): updating")
        for command in [
            PlannedCommand(executable: cli, arguments: ["plugin", "marketplace", "update", spec.marketplace]),
            PlannedCommand(executable: cli, arguments: ["plugin", "update", spec.id, "--scope", "user"]),
        ] {
            guard let result = await run(command, log: &log), result.status == 0 else { return log }
        }
        log.append("Claude Code now has \(spec.plugin) \(registeredVersion() ?? "at an unknown version")")
        return log
    }

    /// The version in a marketplace folder's `plugins/<plugin>/.claude-plugin/plugin.json`.
    public func pluginVersion(in root: URL) -> String? {
        let manifest = root.appending(path: "plugins/\(spec.plugin)/.claude-plugin/plugin.json")
        guard let data = try? Data(contentsOf: manifest),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["version"] as? String
    }

    /// The version of the plugin Claude Code has installed for the user, from `installed_plugins.json`; `nil` when the
    /// file, the entry or its version is missing.
    func registeredVersion() -> String? {
        guard let data = try? Data(contentsOf: paths.claudeInstalledPlugins),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = (json["plugins"] as? [String: Any])?[spec.id] as? [[String: Any]]
        else { return nil }
        let entry = entries.first { $0["scope"] as? String == "user" } ?? entries.first
        return entry?["version"] as? String
    }

    /// How many settings.json backups to keep.
    public static let backupsKept = 3

    // MARK: Helpers

    private func run(_ command: PlannedCommand, log: inout [String]) async -> PluginCommandResult? {
        var env = baseEnvironment
        let dirs = [command.executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        env["PATH"] = (dirs + (env["PATH"]?.split(separator: ":").map(String.init) ?? [])).reduce(into: [String]()) {
            if !$0.contains($1) { $0.append($1) }
        }.joined(separator: ":")
        do {
            let result = try await runner.run(command.executable, arguments: command.arguments, environment: env)
            let output = [result.stdout, result.stderr].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            log.append("$ \(command.display)  → exit \(result.status)" + (output.isEmpty ? "" : "\n" + output.joined(separator: "\n")))
            return result
        } catch {
            log.append("$ \(command.display)  → could not run: \(error.localizedDescription)")
            return nil
        }
    }

    private func readSettings() -> [String: Any]? {
        guard let data = try? Data(contentsOf: paths.claudeSettings),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object as? [String: Any]
    }

    func isEnabled(in settings: [String: Any]?) -> Bool {
        (settings?["enabledPlugins"] as? [String: Any])?[spec.id] as? Bool == true
    }

    /// Enabled, and for a plugin that `requiresOwnFolder`, from a folder marketplace at `paths.installedPlugin`
    /// (named with `~` or not, through symlinks or not).
    func isInstalled(in settings: [String: Any]?) -> Bool {
        guard isEnabled(in: settings) else { return false }
        guard spec.requiresOwnFolder else { return true }
        guard let path = marketplaceFolder(in: settings) else { return false }
        return Self.sameFolder(path, paths.installedPlugin)
    }

    /// Why the plugin is not set up from `paths.installedPlugin` after both commands said it was there.
    private func notSetUp(_ settings: [String: Any]?) -> String {
        if settings == nil {
            return "Claude Code\u{2019}s settings.json could not be read, so it is not clear the plugin was set up. Check the details below, then try again."
        }
        if let folder = marketplaceFolder(in: settings), !Self.sameFolder(folder, paths.installedPlugin) {
            return "Claude Code already has a \(spec.marketplace) marketplace from another folder (\(folder)), so Niche\u{2019}s copy was not set up. Remove that marketplace with \u{201C}claude plugin marketplace remove \(spec.marketplace)\u{201D} in Terminal, then try again."
        }
        if !isEnabled(in: settings) {
            return "The plugin is installed but turned off in Claude Code. Turn on \(spec.id) with \u{201C}claude plugin enable \(spec.id)\u{201D} in Terminal, or in Claude Code\u{2019}s /plugin menu."
        }
        return "Claude Code did not confirm the plugin was set up from Niche\u{2019}s copy. Check the details below, then try again."
    }

    /// Whether a folder named in settings.json (with `~` or not, through symlinks or not) is `url`.
    static func sameFolder(_ named: String, _ url: URL) -> Bool {
        func canonical(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        let folder = URL(filePath: (named as NSString).expandingTildeInPath, directoryHint: .isDirectory)
        return canonical(folder) == canonical(url)
    }

    /// The folder the spec's marketplace is read from, as settings.json names it; `nil` when it is not a folder
    /// marketplace or not there.
    func marketplaceFolder(in settings: [String: Any]?) -> String? {
        guard let market = (settings?["extraKnownMarketplaces"] as? [String: Any])?[spec.marketplace] as? [String: Any],
              let source = market["source"] as? [String: Any], source["source"] as? String == "directory"
        else { return nil }
        return source["path"] as? String
    }

    /// `claude plugin` reports an existing marketplace or install as already there (exit 0 in recent versions; older
    /// versions may exit 1 with the same words).
    static func alreadyPresent(_ result: PluginCommandResult) -> Bool {
        let text = (result.stdout + result.stderr).lowercased()
        return text.contains("already installed") || text.contains("already on disk") || text.contains("already exists")
            || text.contains("already added")
    }

    private func backupNote(_ backup: URL?, kept: Int = backupsKept) -> String {
        guard let backup else { return "" }
        if kept == 1 { return " The previous settings.json is saved as \(backup.path) (older copies are deleted)." }
        return " The previous settings.json is saved in \(paths.backups.path) (the last \(kept) are kept)."
    }

    func declaresMarketplace(in settings: [String: Any]?) -> Bool {
        (settings?["extraKnownMarketplaces"] as? [String: Any])?[spec.marketplace] != nil
    }

    private func settingsBackupName(_ stamp: String) -> String { "settings-\(stamp).json" }

    /// Copies settings.json into the backups folder, readable only by the user (it can hold tokens or an
    /// `apiKeyHelper`), and keeps only the newest `backupsKept`. Returns `nil` when there is no settings.json yet.
    @discardableResult
    func backupSettings() throws -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.claudeSettings.path) else { return nil }
        try fm.createDirectory(at: paths.backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.backups.path)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        var url = paths.backups.appending(path: settingsBackupName(f.string(from: now())))
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = paths.backups.appending(path: settingsBackupName(f.string(from: now()) + "-\(n)")); n += 1
        }
        let data = try Data(contentsOf: paths.claudeSettings)
        guard fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        pruneBackups(keeping: Self.backupsKept, newest: url)
        return url
    }

    /// Deletes all but `count` settings backups: `newest` when given, then the most recently created others.
    /// What is kept is made readable only by the user again.
    func pruneBackups(keeping count: Int, newest: URL? = nil) {
        let fm = FileManager.default
        let all = (try? fm.contentsOfDirectory(at: paths.backups, includingPropertiesForKeys: [.creationDateKey])) ?? []
        var backups = all.filter { $0.lastPathComponent.hasPrefix("settings-") && $0.pathExtension == "json" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return da != db ? da > db : a.lastPathComponent > b.lastPathComponent
            }
        if let newest, let i = backups.firstIndex(where: { $0.lastPathComponent == newest.lastPathComponent }) {
            backups.insert(backups.remove(at: i), at: 0)
        }
        for old in backups.dropFirst(count) { try? fm.removeItem(at: old) }
        for kept in backups.prefix(count) { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kept.path) }
    }

    /// Replaces the installed copy with the bundle's, via a staging folder so a half-copied plugin is never live.
    func copyPlugin(from source: URL) throws {
        let fm = FileManager.default
        let parent = paths.installedPlugin.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(path: ".\(spec.folderName)-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        // Gone once swapped in; after a failed copy or swap, not left for the next start to add another beside.
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: source, to: staging)
        for file in spec.executables {
            let script = staging.appending(path: "plugins/\(spec.plugin)/\(file)")
            if fm.fileExists(atPath: script.path) { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path) }
        }
        if fm.fileExists(atPath: paths.installedPlugin.path) {
            _ = try fm.replaceItemAt(paths.installedPlugin, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: paths.installedPlugin)
        }
    }

    static func sameContents(_ a: URL, _ b: URL) -> Bool { FolderContents.same(a, b) }

    public static func render(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }
}
