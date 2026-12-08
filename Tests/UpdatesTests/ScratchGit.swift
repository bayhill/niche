import Foundation
import NotchCore
@testable import Updates

/// Git repositories made for one test under the temporary folder, and removed with it: a bare `origin` standing in for
/// GitHub, `upstream`, a checkout that merges pull requests into it, and `clone`, the user's clone Niche was built from.
/// Git reads no configuration of the person running the tests (no signing, no hooks, no identity).
final class ScratchGit {
    let root: URL
    var origin: URL { root.appending(path: "origin.git", directoryHint: .isDirectory) }
    var upstream: URL { root.appending(path: "upstream", directoryHint: .isDirectory) }
    var clone: URL { root.appending(path: "clone", directoryHint: .isDirectory) }
    var cloneGitDir: URL { clone.appending(path: ".git", directoryHint: .isDirectory) }

    /// The environment every git here runs with, the checks under test included.
    let environment: [String: String]

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "niche-updates-\(UUID().uuidString)", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        environment = [
            "HOME": root.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
            "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.com",
        ]
        try run(["init", "--quiet", "--bare", "-b", "main", origin.path], in: root)
        try run(["init", "--quiet", "-b", "main", upstream.path], in: root)
        try commit("First commit", file: "README", in: upstream)
        try run(["remote", "add", "origin", origin.path], in: upstream)
        try run(["push", "--quiet", "origin", "main"], in: upstream)
        try run(["clone", "--quiet", origin.path, clone.path], in: root)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// `git <arguments>` in `dir`; its trimmed output. Throws when git fails.
    @discardableResult
    func run(_ arguments: [String], in dir: URL) throws -> String {
        let process = Process()
        process.executableURL = Git.executable
        process.arguments = ["-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "-C", dir.path] + arguments
        process.environment = environment
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ScratchError.git(arguments, process.terminationStatus)
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Writes `file` with fresh content and commits it; the new commit.
    @discardableResult
    func commit(_ message: String, file: String, in dir: URL) throws -> String {
        try UUID().uuidString.write(to: dir.appending(path: file), atomically: true, encoding: .utf8)
        try run(["add", file], in: dir)
        try run(["commit", "--quiet", "-m", message], in: dir)
        return try head(dir)
    }

    func head(_ dir: URL) throws -> String { try run(["rev-parse", "HEAD"], in: dir) }

    /// Merges a new branch with one commit into main upstream the way GitHub does, and pushes main; the merge.
    @discardableResult
    func mergePullRequest(_ number: Int, title: String) throws -> String {
        let branch = "pr-\(number)"
        try run(["checkout", "--quiet", "-b", branch, "main"], in: upstream)
        try commit(title, file: "\(branch).txt", in: upstream)
        return try mergeIntoMain(branch, number: number, title: title)
    }

    /// Merges a branch upstream already has into main with GitHub's message, and pushes main; the merge.
    @discardableResult
    func mergeIntoMain(_ branch: String, number: Int, title: String) throws -> String {
        try run(["checkout", "--quiet", "main"], in: upstream)
        try run([
            "merge", "--quiet", "--no-ff", branch, "-m", "Merge pull request #\(number) from bayhill/\(branch)", "-m", title,
        ], in: upstream)
        try run(["push", "--quiet", "origin", "main"], in: upstream)
        return try head(upstream)
    }

    /// The check as the app runs it, against `clone`, for a build of `commit` on `branch` (`nil` for a detached one).
    /// The scratch origin is a folder, which has no public address; `publicURL` gives it one.
    func check(
        built commit: String, branch: String? = "main", dirty: Bool = false, combinedMain: String? = nil,
        runner: any CommandRunning = ProcessCommandRunner(),
        publicURL: @escaping @Sendable (String) -> String? = PublicRemote.gitHubURL(forOrigin:)
    ) -> GitUpdateCheck {
        let build = BuildInfo(commit: commit, gitDir: cloneGitDir, branch: branch, dirty: dirty, combinedMain: combinedMain)
        return GitUpdateCheck(
            build: build, git: Git(gitDir: cloneGitDir, runner: runner, baseEnvironment: environment), publicURL: publicURL
        )
    }

    /// What a fetch nobody asked for must leave alone in the clone: a `FETCH_HEAD` of the user's own, and a hook that
    /// runs on every change of a ref. `untouched` says whether both were.
    func watchClone() throws {
        try "the user's own fetch\n".write(to: fetchHead, atomically: true, encoding: .utf8)
        let hooks = cloneGitDir.appending(path: "hooks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        let hook = hooks.appending(path: "reference-transaction")
        try "#!/bin/sh\ntouch '\(hookRan.path)'\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    }

    var fetchHead: URL { cloneGitDir.appending(path: "FETCH_HEAD") }
    var hookRan: URL { root.appending(path: "hook-ran") }
    var cloneWasLeftAlone: Bool {
        (try? String(contentsOf: fetchHead, encoding: .utf8)) == "the user's own fetch\n"
            && !FileManager.default.fileExists(atPath: hookRan.path)
    }

    /// Makes the clone's origin an SSH address, and its `core.sshCommand` a stand-in that notes each call in
    /// `sshCalls` and then runs the git command it was given here, as the far end would. No network, no real ssh.
    func reachOriginOverSSH() throws {
        let ssh = root.appending(path: "their-ssh")
        try """
            #!/bin/bash
            echo "$@" >> '\(sshCalls.path)'
            [ "$1" != "-G" ] || exit 1
            eval "${@: -1}"

            """.write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        try run(["remote", "set-url", "origin", "ssh://localhost\(origin.path)"], in: clone)
        try run(["config", "core.sshCommand", ssh.path], in: clone)
    }

    var sshCalls: URL { root.appending(path: "ssh-calls") }
}

enum ScratchError: Error { case git([String], Int32) }
