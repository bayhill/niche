import Foundation
import NotchCore

/// Starts an update. Injected so the app's state can be tested without running one.
public protocol UpdateLaunching: Sendable {
    /// Whether the updater started. It goes on without the app, which it quits before installing.
    func launch() async -> Bool
    /// How the last update ended, or that it is still going; `nil` when none has run.
    func status() -> UpdateRunStatus?
    /// When `status()` last changed; `nil` when none has run.
    func statusChanged() -> Date?
    /// The built commit whose branch the updater last found to change the same lines as main; `nil` when none did, or
    /// when an update of that commit has worked since.
    func clashedCommit() -> String?
    /// What the updater wrote, for a person to read when it failed.
    var log: URL { get }
}

/// The one word `scripts/update.sh` leaves in its status file.
public enum UpdateRunStatus: String, Sendable, Equatable {
    case running, installed, failed
    /// It stopped before building: the branch the copy was built from and main change the same lines. Trying again
    /// ends the same way until the copy is built anew, so this is told apart from `failed`.
    case clashed
}

/// Runs `scripts/update.sh`, the copy in the app's bundle: main from the clone the app was built from (added to the
/// branch, for a copy built from one), built in the updater's own copy of the code.
///
/// The script detaches itself before it does anything, so this returns as soon as it has. It gets a bare environment
/// (it must work with one) plus what reaching the remote needs: the SSH agent's socket and the user's name.
public struct ScriptUpdateLauncher: UpdateLaunching {
    public let script: URL
    public let gitDir: URL
    /// The updater's own copy of the code, which it makes when missing and builds in.
    public let sourceDir: URL
    /// The folder whose `Niche.app` is replaced: the one the running app is in.
    public let installDir: URL
    public let log: URL
    public let statusFile: URL
    let home: URL
    let runner: any CommandRunning
    /// Variables passed on from the app's environment, and any the caller adds (`NICHE_RELAUNCH=0` in tests).
    let inherited: [String: String]

    public static let passedOn = ["SSH_AUTH_SOCK", "USER", "LOGNAME", "TMPDIR", "LANG"]

    public init(
        script: URL, gitDir: URL, sourceDir: URL, installDir: URL, log: URL, statusFile: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser, runner: any CommandRunning = ProcessCommandRunner(),
        environment: [String: String] = ProcessInfo.processInfo.environment.filter { ScriptUpdateLauncher.passedOn.contains($0.key) }
    ) {
        self.script = script; self.gitDir = gitDir; self.sourceDir = sourceDir; self.installDir = installDir
        self.log = log; self.statusFile = statusFile; self.home = home; self.runner = runner; self.inherited = environment
    }

    /// For the running app: its bundled script, its own folder, and the updater's copy of the code and its log in
    /// `caches`. `nil` when the app was not bundled with the script.
    public static func live(build: BuildInfo, caches: URL, bundle: Bundle = .main) -> ScriptUpdateLauncher? {
        guard bundle.bundleURL.pathExtension == "app",
              let script = bundle.url(forResource: "update", withExtension: "sh")
        else { return nil }
        return ScriptUpdateLauncher(
            script: script, gitDir: build.gitDir, sourceDir: caches.appending(path: "source", directoryHint: .isDirectory),
            installDir: bundle.bundleURL.deletingLastPathComponent(),
            log: caches.appending(path: "update.log"), statusFile: caches.appending(path: "update.status")
        )
    }

    var environment: [String: String] {
        inherited.merging([
            "HOME": home.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "NICHE_GIT_DIR": gitDir.path,
            "NICHE_SOURCE_DIR": sourceDir.path,
            "NICHE_INSTALL_DIR": installDir.path,
            "NICHE_UPDATE_LOG": log.path,
            "NICHE_UPDATE_STATUS": statusFile.path,
        ]) { _, new in new }
    }

    public func launch() async -> Bool {
        let result = await runner.run(
            URL(filePath: "/bin/bash"), arguments: [script.path], environment: environment, timeout: .seconds(15)
        )
        return result.succeeded
    }

    /// "running" is believed while the update's lock names a live process, or before it has taken the lock; an
    /// update that was killed leaves "running" behind and a dead process in its lock, and that reads as failed.
    public func status() -> UpdateRunStatus? {
        guard let text = try? String(contentsOf: statusFile, encoding: .utf8),
              let status = UpdateRunStatus(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        guard status == .running, let pid = lockHolder else { return status }
        return kill(pid, 0) == 0 || errno == EPERM ? .running : .failed
    }

    public func statusChanged() -> Date? {
        try? statusFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Read from the file `update.sh` keeps beside its status, which later updates do not overwrite as they do the
    /// status itself.
    public func clashedCommit() -> String? {
        guard let text = try? String(contentsOf: URL(filePath: statusFile.path + ".clashed"), encoding: .utf8) else { return nil }
        let commit = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return BuildInfo.isFullSHA(commit) ? commit : nil
    }

    /// The process `update.sh` wrote into its lock; `nil` while there is no lock.
    var lockHolder: pid_t? {
        let pidFile = URL(filePath: statusFile.path + ".lock/pid")
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0
        else { return nil }
        return pid
    }
}
