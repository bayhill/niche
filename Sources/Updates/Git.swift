import Foundation
import NotchCore

/// Runs `/usr/bin/git` against one clone's shared git directory, never interactively.
///
/// A Finder-launched app has no shell `PATH`, so git is called by its full path. It must never wait for a person: no
/// password prompt in a terminal that does not exist, no SSH passphrase prompt, and a time-out on every call. A
/// failure of any kind comes back as `nil` and is not reported: the update notice is a convenience.
struct Git: Sendable {
    static let executable = URL(filePath: "/usr/bin/git")
    static let timeout: Duration = .seconds(30)

    /// Settings (`-c`) for a fetch nobody asked for, into a clone that is the user's and may be in use: it starts no gc
    /// or maintenance there and runs none of the clone's hooks (`reference-transaction` runs on every fetch).
    static let unattended = ["gc.auto=0", "maintenance.auto=false", "core.hooksPath=/dev/null"]
    /// Settings for asking a public remote as nobody: no credential helper is consulted, so no keychain is opened.
    static let anonymous = ["credential.helper="]
    /// With `anonymous`: an empty `GIT_ASKPASS` stands in for every askpass program (`core.askPass`, `SSH_ASKPASS`),
    /// so a remote that wants a name after all is refused rather than asked about in a window.
    static let anonymousEnvironment = ["GIT_ASKPASS": ""]
    /// SSH that fails rather than wait for a passphrase. Given as a setting, never as `GIT_SSH_COMMAND`, which would
    /// replace the `core.sshCommand` a person chose their key with; see `sshSettings()`.
    static let batchSSH = "core.sshCommand=ssh -o BatchMode=yes"

    let gitDir: URL
    let runner: any CommandRunning
    /// The app's own environment, which the variables below are added to rather than replacing it: an SSH remote
    /// needs `SSH_AUTH_SOCK` to reach the agent.
    let baseEnvironment: [String: String]

    init(gitDir: URL, runner: any CommandRunning, baseEnvironment: [String: String] = ProcessInfo.processInfo.environment) {
        self.gitDir = gitDir; self.runner = runner; self.baseEnvironment = baseEnvironment
    }

    /// Git with no way to ask anything in a terminal, and no pager. How SSH is kept from asking is `sshSettings()`.
    static func environment(from base: [String: String]) -> [String: String] {
        var env = base
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_PAGER"] = "cat"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["LC_ALL"] = "C"
        return env
    }

    /// `git --git-dir=<dir> -c <setting>… <arguments>`; the whole result, whatever the exit status.
    func run(_ arguments: [String], settings: [String] = [], environment extra: [String: String] = [:]) async -> CommandResult {
        await runner.run(
            Self.executable, arguments: ["--git-dir=\(gitDir.path)"] + settings.flatMap { ["-c", $0] } + arguments,
            environment: Self.environment(from: baseEnvironment).merging(extra) { _, new in new }, timeout: Self.timeout
        )
    }

    /// The trimmed output of a call that succeeded, else `nil`.
    func output(_ arguments: [String], settings: [String] = [], environment extra: [String: String] = [:]) async -> String? {
        let result = await run(arguments, settings: settings, environment: extra)
        guard result.succeeded else { return nil }
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What reaching the clone's own remote over SSH needs: batch mode, but only where the user has chosen no ssh
    /// command of their own (`core.sshCommand`, `GIT_SSH_COMMAND` or `GIT_SSH`), which is then left whole.
    func sshSettings() async -> [String] {
        guard baseEnvironment["GIT_SSH_COMMAND"] == nil, baseEnvironment["GIT_SSH"] == nil else { return [] }
        let chosen = await run(["config", "--get", "core.sshCommand"])
        // 1 is git's "not set"; anything else is a setting, or a git that could not say, and nothing is put over it.
        return chosen.status == 1 && !chosen.timedOut ? [Self.batchSSH] : []
    }

    /// Whether `ancestor` is reachable from `descendant`; `nil` when git cannot say (an unknown commit).
    func isAncestor(_ ancestor: String, of descendant: String) async -> Bool? {
        let result = await run(["merge-base", "--is-ancestor", ancestor, descendant])
        guard !result.timedOut else { return nil }
        switch result.status {
        case 0: return true
        case 1: return false
        default: return nil
        }
    }
}
