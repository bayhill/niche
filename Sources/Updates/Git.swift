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

    let gitDir: URL
    let runner: any CommandRunning
    /// The app's own environment, which the variables below are added to rather than replacing it: an SSH remote
    /// needs `SSH_AUTH_SOCK` to reach the agent.
    let baseEnvironment: [String: String]

    init(gitDir: URL, runner: any CommandRunning, baseEnvironment: [String: String] = ProcessInfo.processInfo.environment) {
        self.gitDir = gitDir; self.runner = runner; self.baseEnvironment = baseEnvironment
    }

    /// Git with no way to ask anything: no terminal prompt, SSH in batch mode, and no pager.
    static func environment(from base: [String: String]) -> [String: String] {
        var env = base
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes"
        env["GIT_PAGER"] = "cat"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["LC_ALL"] = "C"
        return env
    }

    /// `git --git-dir=<dir> <arguments>`; the whole result, whatever the exit status.
    func run(_ arguments: [String]) async -> CommandResult {
        await runner.run(
            Self.executable, arguments: ["--git-dir=\(gitDir.path)"] + arguments,
            environment: Self.environment(from: baseEnvironment), timeout: Self.timeout
        )
    }

    /// The trimmed output of a call that succeeded, else `nil`.
    func output(_ arguments: [String]) async -> String? {
        let result = await run(arguments)
        guard result.succeeded else { return nil }
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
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
