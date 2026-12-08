import Foundation
import NotchCore
import Synchronization
import Testing
@testable import Updates

/// The git subcommand among a call's arguments: the first that is neither an option nor a `-c` setting's value.
func gitSubcommand(_ arguments: [String]) -> String? {
    var skip = false
    for argument in arguments {
        if skip { skip = false; continue }
        if argument == "-c" { skip = true; continue }
        if !argument.hasPrefix("-") { return argument }
    }
    return nil
}

/// Runs commands for real and remembers each: its arguments and the environment it was given.
final class RecordingRunner: CommandRunning {
    struct Call { var arguments: [String]; var environment: [String: String] }
    private let recorded = Mutex<[Call]>([])
    private let real = ProcessCommandRunner()

    var calls: [Call] { recorded.withLock { $0 } }
    var subcommands: [String] { calls.compactMap { gitSubcommand($0.arguments) } }
    /// The calls of one subcommand.
    func calls(_ subcommand: String) -> [Call] { calls.filter { gitSubcommand($0.arguments) == subcommand } }
    /// The calls that went to a remote.
    var remoteCalls: [Call] { calls.filter { call in gitSubcommand(call.arguments) == "fetch" || (gitSubcommand(call.arguments) == "ls-remote" && !call.arguments.contains("--get-url")) } }

    func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
        recorded.withLock { $0.append(Call(arguments: arguments, environment: environment ?? [:])) }
        return await real.run(executable, arguments: arguments, environment: environment, timeout: timeout)
    }
}

/// Runs commands for real and remembers them, except `ssh -G`, which answers that every host is `hostName`.
final class SSHConfigRunner: CommandRunning {
    let hostName: String
    let recording = RecordingRunner()
    private let asked = Mutex<[[String]]>([])
    var sshCalls: [[String]] { asked.withLock { $0 } }
    init(hostName: String) { self.hostName = hostName }

    func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
        if executable.path == "/usr/bin/ssh" {
            asked.withLock { $0.append(arguments) }
            return CommandResult(status: 0, stdout: Data("user git\nhostname \(hostName)\nport 22\n".utf8))
        }
        return await recording.run(executable, arguments: arguments, environment: environment, timeout: timeout)
    }
}

/// Runs commands for real, except one git subcommand, which fails.
struct FailingRunner: CommandRunning {
    let subcommand: String
    private let real = ProcessCommandRunner()

    func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
        let fails = gitSubcommand(arguments) == subcommand
        return await real.run(fails ? URL(filePath: "/usr/bin/false") : executable, arguments: fails ? [] : arguments, environment: environment, timeout: timeout)
    }
}

/// Runs commands for real and remembers them, except that asking `url` for main ends as `answer` says, as GitHub's
/// answer to nobody would for a repository that is not public, or as no network would.
final class AnonymousAnswerRunner: CommandRunning {
    let url: String
    let answer: CommandResult
    let recording = RecordingRunner()
    init(url: String, answer: CommandResult) { self.url = url; self.answer = answer }

    func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
        if gitSubcommand(arguments) == "ls-remote", !arguments.contains("--get-url"), arguments.contains(url) {
            _ = await recording.run(URL(filePath: "/usr/bin/true"), arguments: arguments, environment: environment, timeout: timeout)
            return answer
        }
        return await recording.run(executable, arguments: arguments, environment: environment, timeout: timeout)
    }
}

/// One test at a time: `ScratchGit` waits for each git it starts on a thread of the concurrency pool, and a dozen of
/// these at once hold every thread of a small machine, so tests elsewhere that wait on the clock time out.
@Suite("Update check, against scratch git repositories", .serialized)
struct UpdateCheckTests {
    @Test func aBuildOnMainIsOfferedTheMergesSinceWithTheirTitles() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "Add a colour picker")
        let newest = try git.mergePullRequest(2, title: "Fix the shelf")

        let notice = try #require(await git.check(built: built).check().notice)
        #expect(notice.path == .oneClick)
        #expect(notice.canInstall)
        #expect(notice.mainCommit == newest)
        #expect(notice.newestMerge == newest)
        #expect(notice.merges.map(\.title) == ["Fix the shelf", "Add a colour picker"])
        #expect(notice.countText == "2 updates")
        // The new main was fetched into the clone's origin/main.
        #expect(try git.run(["rev-parse", "refs/remotes/origin/main"], in: git.clone) == newest)
    }

    @Test func itFetchesOnlyWhenTheRemoteMainIsNewToTheClone() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")

        let first = RecordingRunner()
        _ = await git.check(built: built, runner: first).check().notice
        #expect(first.subcommands.contains("ls-remote"))
        #expect(first.subcommands.contains("fetch"))

        let second = RecordingRunner()
        let notice = await git.check(built: built, runner: second).check().notice
        #expect(notice?.merges.count == 1)
        #expect(second.subcommands.contains("ls-remote"))
        #expect(!second.subcommands.contains("fetch"))
    }

    // MARK: Asking as nobody

    /// The clone's origin cannot be reached at all here: the check never asks it.
    @Test func aPublicOriginIsAskedAsNobodyAndTheClonesOwnRemoteIsNeverUsed() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        let newest = try git.mergePullRequest(1, title: "One")
        let ownOrigin = "git@github.com:bayhill/niche.git"
        try git.run(["remote", "set-url", "origin", ownOrigin], in: git.clone)
        try git.watchClone()
        let publicURL = git.origin.path

        let runner = RecordingRunner()
        let check = git.check(built: built, runner: runner) { origin in origin == ownOrigin ? publicURL : nil }
        #expect(await check.check().notice?.merges.map(\.title) == ["One"])
        #expect(try git.run(["rev-parse", "refs/remotes/origin/main"], in: git.clone) == newest, "fetched into origin/main all the same")

        #expect(runner.remoteCalls.count == 2, "asked, then fetched")
        for call in runner.remoteCalls {
            #expect(call.arguments.contains(publicURL))
            #expect(!call.arguments.contains("origin"), "\(call.arguments)")
            #expect(call.arguments.contains("credential.helper="), "no credential helper, so no keychain")
            #expect(!call.arguments.contains { $0.hasPrefix("core.sshCommand") })
            #expect(call.environment["GIT_ASKPASS"] == "", "no askpass program either")
            #expect(call.environment["GIT_TERMINAL_PROMPT"] == "0")
            #expect(call.environment["GIT_SSH_COMMAND"] == nil)
        }
        #expect(git.cloneWasLeftAlone)
    }

    @Test func theAddressGitHubGivesAnyoneIsWorkedOutFromTheOrigin() {
        let expected = "https://github.com/bayhill/niche.git"
        for origin in [
            "git@github.com:bayhill/niche.git", "git@github.com:bayhill/niche", "github.com:bayhill/niche.git",
            "ssh://git@github.com/bayhill/niche.git", "ssh://git@github.com:22/bayhill/niche",
            "ssh://git@ssh.github.com:443/bayhill/niche.git", "https://github.com/bayhill/niche.git",
            "https://github.com/bayhill/niche", "https://github.com/bayhill/niche/", "https://GitHub.com/bayhill/niche.git",
            "https://someone:a-token@github.com/bayhill/niche.git", "git://github.com/bayhill/niche.git\n",
        ] {
            #expect(PublicRemote.gitHubURL(forOrigin: origin) == expected, "\(origin)")
        }
        for origin in [
            "git@gitlab.com:bayhill/niche.git", "https://github.example.com/bayhill/niche.git", "work:bayhill/niche.git",
            "/Users/someone/niche.git", "../niche.git", "file:///Users/someone/niche.git", "https://github.com/bayhill",
            "https://github.com/bayhill/niche/tree/main", "git@github.com:bayhill/ni che.git", "https://github.com.evil.example/bayhill/niche.git",
            "https://evil.example/github.com/bayhill/niche.git", "",
        ] {
            #expect(PublicRemote.gitHubURL(forOrigin: origin) == nil, "\(origin)")
        }
    }

    /// An SSH origin names a host that may be an alias in `~/.ssh/config`; the origin is written again for the host it
    /// stands for. Only a plain name is looked up: `ssh -G` would read one starting with `-` as an option.
    @Test func anSSHOriginsHostCanBeLookedUp() throws {
        for (origin, host, rewritten) in [
            ("git@github-work:bayhill/niche.git", "github-work", "ssh://github.com/bayhill/niche.git"),
            ("github-work:bayhill/niche", "github-work", "ssh://github.com/bayhill/niche"),
            ("ssh://git@github-work:2222/bayhill/niche.git", "github-work", "ssh://github.com/bayhill/niche.git"),
        ] {
            let ssh = try #require(PublicRemote.sshHost(ofOrigin: origin), "\(origin)")
            #expect(ssh.host == host)
            #expect(ssh.rewritten("github.com") == rewritten)
            #expect(PublicRemote.gitHubURL(forOrigin: ssh.rewritten("github.com")) == "https://github.com/bayhill/niche.git")
        }
        for origin in ["https://github-work/bayhill/niche.git", "-oProxyCommand=x:bayhill/niche", "/Users/someone/niche.git", "file:///x/y"] {
            #expect(PublicRemote.sshHost(ofOrigin: origin) == nil, "\(origin)")
        }
        #expect(PublicRemote.hostName(fromSSHConfig: "user git\nhostname github.com\nport 22\n") == "github.com")
        #expect(PublicRemote.hostName(fromSSHConfig: "user git\n") == nil)
    }

    /// An alias for GitHub is asked as nobody, like `git@github.com:…`: never through SSH and its agent.
    @Test func anAliasForGitHubIsAskedAsNobody() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        _ = try git.mergePullRequest(1, title: "One")
        try git.run(["remote", "set-url", "origin", "git@github-work:bayhill/niche.git"], in: git.clone)
        try git.watchClone()
        let publicURL = git.origin.path
        let runner = SSHConfigRunner(hostName: "github.com")
        let check = git.check(built: built, runner: runner) { origin in
            PublicRemote.gitHubURL(forOrigin: origin) == "https://github.com/bayhill/niche.git" ? publicURL : nil
        }
        #expect(await check.check().notice?.merges.map(\.title) == ["One"])
        #expect(runner.sshCalls == [["-G", "github-work"]], "the config read once, nothing connected to")
        #expect(runner.recording.remoteCalls.allSatisfy { !$0.arguments.contains("origin") })

        let elsewhere = SSHConfigRunner(hostName: "gitlab.example.com")
        let other = git.check(built: built, runner: elsewhere) { _ in publicURL }
        #expect(await other.anonymousURL(forOrigin: "git@work:bayhill/niche.git") == publicURL, "the closure decides first")
        let strict = git.check(built: built, runner: elsewhere)
        #expect(await strict.anonymousURL(forOrigin: "git@work:bayhill/niche.git") == nil, "an alias for another host stays SSH")
    }

    /// An ssh of the user's own can read another config, or be another ssh: what `/usr/bin/ssh -G` says about an
    /// alias is then not where git goes, so the alias is not looked up and origin is asked the clone's own way.
    @Test func anAliasIsNotLookedUpWhenTheUserChoseTheirOwnSSH() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.run(["config", "core.sshCommand", "ssh -F ~/.ssh/work_config"], in: git.clone)
        let runner = SSHConfigRunner(hostName: "github.com")
        let check = git.check(built: built, runner: runner)
        #expect(await check.anonymousURL(forOrigin: "git@github-work:bayhill/niche.git") == nil)
        #expect(runner.sshCalls.isEmpty, "the default ssh's config says nothing about the user's")
    }

    /// A private fork: GitHub tells nobody about it, so it is asked the way the clone asks.
    @Test func aRepositoryThatTurnsNobodyAwayIsAskedTheClonesOwnWay() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")
        let refusal = CommandResult(
            status: 128, stderr: Data("fatal: could not read Username for 'https://github.com': terminal prompts disabled\n".utf8)
        )
        let runner = AnonymousAnswerRunner(url: "https://github.com/someone/private.git", answer: refusal)
        let check = git.check(built: built, runner: runner) { _ in "https://github.com/someone/private.git" }
        #expect(await check.check().notice?.merges.count == 1)
        #expect(runner.recording.remoteCalls.map { $0.arguments.contains("origin") } == [false, true, true])
    }

    /// No network, or a time-out: asking the clone's own remote next would bring SSH into every wake without one.
    @Test func aPublicOriginThatCannotBeReachedIsNotAskedAnotherWay() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")
        for answer in [
            CommandResult(status: 128, stderr: Data("fatal: unable to access 'https://github.com/bayhill/niche.git/': Could not resolve host: github.com\n".utf8)),
            CommandResult(status: 15, stderr: Data("fatal: could not read Username".utf8), timedOut: true),
        ] {
            let runner = AnonymousAnswerRunner(url: "https://github.com/bayhill/niche.git", answer: answer)
            let check = git.check(built: built, runner: runner) { _ in "https://github.com/bayhill/niche.git" }
            #expect(await check.check() == .couldNotCheck)
            #expect(runner.recording.remoteCalls.count == 1)
        }
    }

    /// `url.<base>.insteadOf` can turn the https address into an SSH one: then it is not an anonymous question.
    @Test func aPublicAddressGitWouldRewriteIsNotUsed() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")
        try git.run(["config", "url.git@github.com:.insteadOf", "https://github.com/"], in: git.clone)

        let runner = RecordingRunner()
        let check = git.check(built: built, runner: runner) { _ in "https://github.com/bayhill/niche.git" }
        #expect(await check.check().notice?.merges.count == 1, "the clone's own origin answered")
        #expect(runner.remoteCalls.allSatisfy { $0.arguments.contains("origin") })
        #expect(!runner.remoteCalls.isEmpty)
    }

    // MARK: The clone is the user's

    @Test func theFetchLeavesTheUsersFetchHeadHooksAndTidyingAlone() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        let newest = try git.mergePullRequest(1, title: "One")
        try git.watchClone()

        let runner = RecordingRunner()
        #expect(await git.check(built: built, runner: runner).check().notice != nil)
        #expect(try git.run(["rev-parse", "refs/remotes/origin/main"], in: git.clone) == newest)
        #expect(git.cloneWasLeftAlone)
        let fetch = try #require(runner.calls("fetch").first?.arguments)
        #expect(fetch.contains("--no-write-fetch-head"))
        for setting in ["gc.auto=0", "maintenance.auto=false", "core.hooksPath=/dev/null"] {
            let at = try #require(fetch.firstIndex(of: setting), "\(setting)")
            #expect(fetch[at - 1] == "-c")
        }
    }

    /// The user's own `git pull` holds `origin/main` at this moment.
    @Test func aRefTheUsersOwnGitHoldsFailsTheCheckOnce() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        let before = try git.run(["rev-parse", "refs/remotes/origin/main"], in: git.clone)
        try git.mergePullRequest(1, title: "One")
        let lock = git.cloneGitDir.appending(path: "refs/remotes/origin/main.lock")
        try "".write(to: lock, atomically: true, encoding: .utf8)

        let runner = RecordingRunner()
        #expect(await git.check(built: built, runner: runner).check() == .couldNotCheck)
        #expect(runner.calls("fetch").count == 1, "not tried again")
        #expect(try git.run(["rev-parse", "refs/remotes/origin/main"], in: git.clone) == before)
        #expect(FileManager.default.fileExists(atPath: lock.path), "their lock is theirs")

        try FileManager.default.removeItem(at: lock)
        #expect(await git.check(built: built).check().notice != nil, "the next check finds it")
    }

    // MARK: SSH

    @Test func sshIsToldNotToAskOnlyWhereTheUserChoseNoSSHCommand() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")

        let plain = RecordingRunner()
        _ = await git.check(built: built, runner: plain).check()
        #expect(plain.remoteCalls.count == 2)
        for call in plain.remoteCalls {
            let at = try #require(call.arguments.firstIndex(of: "core.sshCommand=ssh -o BatchMode=yes"))
            #expect(call.arguments[at - 1] == "-c")
            #expect(call.environment["GIT_SSH_COMMAND"] == nil, "which would replace a core.sshCommand")
        }

        try git.run(["config", "core.sshCommand", "ssh -i ~/.ssh/work"], in: git.clone)
        let chosen = RecordingRunner()
        _ = await git.check(built: built, runner: chosen).check()
        #expect(!chosen.remoteCalls.isEmpty)
        #expect(chosen.remoteCalls.allSatisfy { call in !call.arguments.contains { $0.hasPrefix("core.sshCommand") } })

        let fromShell = Git(gitDir: git.cloneGitDir, runner: ProcessCommandRunner(), baseEnvironment: git.environment.merging(["GIT_SSH": "/usr/bin/ssh"]) { $1 })
        try git.run(["config", "--unset", "core.sshCommand"], in: git.clone)
        #expect(await fromShell.sshSettings().isEmpty)
    }

    /// An origin reached over SSH with a `core.sshCommand` of the user's (the key they chose): it is what runs.
    @Test func theUsersOwnSSHCommandIsWhatReachesTheirOrigin() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")
        try git.reachOriginOverSSH()

        #expect(await git.check(built: built).check().notice?.merges.count == 1)
        #expect(FileManager.default.fileExists(atPath: git.sshCalls.path))
    }

    @Test func aBuildFromABranchIsOfferedMainAddedToIt() async throws {
        let git = try ScratchGit()
        try git.run(["checkout", "--quiet", "-b", "feature"], in: git.clone)
        let built = try git.commit("Unmerged work", file: "feature.txt", in: git.clone)
        try git.run(["checkout", "--quiet", "main"], in: git.clone)
        try git.mergePullRequest(1, title: "Someone else's change")

        let notice = try #require(await git.check(built: built, branch: "feature").check().notice)
        #expect(notice.path == .withBranch)
        #expect(notice.canInstall)
        #expect(notice.path.reason == nil)
        #expect(notice.path.note == "Built from your branch. Update keeps your changes and adds these updates.")
        #expect(notice.merges.map(\.title) == ["Someone else's change"])
    }

    /// A branch build the updater added main to: counted from that main, not from the branch commit.
    @Test func aBuildCombinedWithMainCountsFromThatMain() async throws {
        let git = try ScratchGit()
        try git.run(["checkout", "--quiet", "-b", "feature"], in: git.clone)
        let built = try git.commit("Unmerged work", file: "feature.txt", in: git.clone)
        try git.run(["checkout", "--quiet", "main"], in: git.clone)
        let combined = try git.mergePullRequest(1, title: "Already added")

        #expect(await git.check(built: built, branch: "feature", combinedMain: combined).check() == .upToDate)
        try git.mergePullRequest(2, title: "New since")
        let notice = try #require(await git.check(built: built, branch: "feature", combinedMain: combined).check().notice)
        #expect(notice.merges.map(\.title) == ["New since"])
        #expect(notice.path == .withBranch)
    }

    @Test func aBranchBuildWithUncommittedChangesIsToldOnly() async throws {
        let git = try ScratchGit()
        try git.run(["checkout", "--quiet", "-b", "feature"], in: git.clone)
        let built = try git.commit("Unmerged work", file: "feature.txt", in: git.clone)
        try git.mergePullRequest(1, title: "One")
        let notice = try #require(await git.check(built: built, branch: "feature", dirty: true).check().notice)
        #expect(notice.path == .builtWithChanges)
        #expect(!notice.canInstall)
    }

    /// The owner builds their branch, then it is merged: that merge brings nothing the build lacks.
    @Test func aMergeOfWhatTheBuildAlreadyHasIsNotCounted() async throws {
        let git = try ScratchGit()
        try git.run(["checkout", "--quiet", "-b", "mine"], in: git.clone)
        let built = try git.commit("My change", file: "mine.txt", in: git.clone)
        try git.run(["push", "--quiet", "origin", "mine"], in: git.clone)
        try git.run(["checkout", "--quiet", "main"], in: git.clone)
        try git.run(["fetch", "--quiet", "origin", "mine:mine"], in: git.upstream)

        let own = try git.mergeIntoMain("mine", number: 7, title: "My change")
        #expect(await git.check(built: built).check().notice == nil, "only the build's own pull request was merged")

        try git.mergePullRequest(8, title: "Another change")
        let notice = try #require(await git.check(built: built).check().notice)
        #expect(notice.merges.map(\.title) == ["Another change"])
        #expect(!notice.merges.contains { $0.commit == own })
        // Main now contains the build, so updating to it loses nothing.
        #expect(notice.path == .oneClick)
    }

    @Test func aBuildWithUncommittedChangesIsToldOnly() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")
        let notice = try #require(await git.check(built: built, dirty: true).check().notice)
        #expect(notice.path == .builtWithChanges)
    }

    @Test func whatTheCloneIsDoingDoesNotStopOneClick() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")
        try git.run(["checkout", "--quiet", "-b", "elsewhere"], in: git.clone)
        try "scratch".write(to: git.clone.appending(path: "untracked.txt"), atomically: true, encoding: .utf8)
        #expect(await git.check(built: built).check().notice?.path == .oneClick)
    }

    @Test func aCurrentBuildHasNothingToTell() async throws {
        let git = try ScratchGit()
        try git.mergePullRequest(1, title: "One")
        try git.run(["pull", "--quiet", "--ff-only"], in: git.clone)
        #expect(await git.check(built: try git.head(git.clone)).check() == .upToDate)
    }

    @Test func mainMovingWithoutAPullRequestIsNotAnUpdate() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.commit("Direct push", file: "direct.txt", in: git.upstream)
        try git.run(["push", "--quiet", "origin", "main"], in: git.upstream)
        #expect(await git.check(built: built).check() == .upToDate)
    }

    @Test func anUnreachableRemoteCannotCheck() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")
        try git.run(["remote", "set-url", "origin", git.root.appending(path: "gone.git").path], in: git.clone)
        #expect(await git.check(built: built).check() == .couldNotCheck)
        // Not even for a commit the clone lacks: without the remote, nothing is said about the build.
        #expect(await git.check(built: String(repeating: "a", count: 40)).check() == .couldNotCheck)
    }

    /// A branch deleted and cleaned out of the clone: asking again never helps, so it is not "could not check".
    @Test func aBuildTheCloneNoLongerHasSaysSo() async throws {
        let git = try ScratchGit()
        try git.mergePullRequest(1, title: "One")
        let result = await git.check(built: String(repeating: "a", count: 40), branch: "gone").check()
        #expect(result == .buildNotInClone)
        #expect(result.notice == nil, "there is nothing to offer")
        #expect(result.line == "The commit this copy was built from is no longer in your clone; build it again.")
    }

    /// Git failing to list the merges is not main having none.
    @Test func aLogThatFailsCannotCheck() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")
        #expect(await git.check(built: built, runner: FailingRunner(subcommand: "log")).check() == .couldNotCheck)
        #expect(await git.check(built: built).check().notice != nil, "the same check finds the merge when the log works")
    }

    /// A clone that was moved or deleted: asking again never helps, so it says where it looked.
    @Test func aCloneThatIsGoneSaysWhereItWas() async throws {
        let build = BuildInfo(commit: String(repeating: "b", count: 40), gitDir: URL(filePath: "/nonexistent/niche/.git", directoryHint: .isDirectory))
        let result = await GitUpdateCheck(build: build).check()
        #expect(result == .cloneMissing(path: "/nonexistent/niche"))
        #expect(result.line == "The copy of the code Niche was built from is no longer at /nonexistent/niche; build Niche again from your clone.")
        #expect(result.notice == nil)

        // Under the person's home, which is written ~.
        let gone = "niche-gone-\(UUID().uuidString)"
        let underHome = BuildInfo(commit: build.commit, gitDir: URL(filePath: NSHomeDirectory()).appending(path: "\(gone)/.git", directoryHint: .isDirectory))
        #expect(await GitUpdateCheck(build: underHome).check() == .cloneMissing(path: "~/\(gone)"))

        // A folder that is there but is no longer a clone.
        let emptied = FileManager.default.temporaryDirectory.appending(path: "niche-emptied-\(UUID().uuidString)/.git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: emptied, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptied.deletingLastPathComponent()) }
        guard case .cloneMissing(let path) = await GitUpdateCheck(build: BuildInfo(commit: build.commit, gitDir: emptied)).check() else {
            Issue.record("not missing"); return
        }
        #expect(path.hasSuffix(emptied.deletingLastPathComponent().lastPathComponent))
    }

    @Test func aCloneWithNoOriginSaysSo() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        try git.mergePullRequest(1, title: "One")
        try git.run(["remote", "remove", "origin"], in: git.clone)

        let runner = RecordingRunner()
        let result = await git.check(built: built, runner: runner).check()
        #expect(result == .noOrigin(path: git.clone.path))
        #expect(result.line == "The copy of the code Niche was built from, at \(git.clone.path), has no origin; build Niche again from a clone that has one.")
        #expect(runner.remoteCalls.isEmpty)
    }

    /// Git that cannot be asked at all says nothing about the clone.
    @Test func aGitThatCannotAnswerAboutTheOriginCannotCheck() async throws {
        let git = try ScratchGit()
        let built = try git.head(git.clone)
        struct TimesOut: CommandRunning {
            func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
                CommandResult(status: 15, timedOut: true)
            }
        }
        #expect(await git.check(built: built, runner: TimesOut()).check() == .couldNotCheck)
    }
}

@Suite("Update path")
struct UpdatePathTests {
    @Test func onlyWhatTheBuildIsMadeOfDecides() {
        #expect(UpdatePath.classify(builtOnMain: false, builtDirty: true) == .builtWithChanges)
        #expect(UpdatePath.classify(builtOnMain: true, builtDirty: true) == .builtWithChanges)
        #expect(UpdatePath.classify(builtOnMain: false, builtDirty: false) == .withBranch)
        #expect(UpdatePath.classify(builtOnMain: true, builtDirty: false) == .oneClick)
    }

    @Test func onlyAPathWithoutUpdateSaysWhyAndOnlyABranchSaysWhatUpdateDoes() {
        #expect(UpdatePath.clashesWithMain.reason == "Your branch and main change the same lines. Merge main into your branch, then build again.")
        for line in [UpdatePath.builtWithChanges.reason, UpdatePath.clashesWithMain.reason, UpdatePath.withBranch.note] {
            let text = line ?? ""
            #expect(text.hasSuffix("."))
            #expect(!text.contains("!"))
        }
        #expect(UpdatePath.oneClick.reason == nil && UpdatePath.withBranch.reason == nil)
        #expect(UpdatePath.oneClick.note == nil && UpdatePath.builtWithChanges.note == nil && UpdatePath.clashesWithMain.note == nil)
    }
}

@Suite("Merge log")
struct MergeLogTests {
    @Test func theTitleIsTheBodysFirstLineAndTheSubjectOtherwise() {
        let text = [
            "aaa\u{1f}p1 p2\u{1f}Merge pull request #4 from bayhill/x\u{1f}\nAdd the shelf\n\nMore detail\n\u{1e}",
            "\nbbb\u{1f}p3 p4\u{1f}Merge branch 'y'\u{1f}\u{1e}",
            "\nccc\u{1f}p5\u{1f}Not a merge\u{1f}Body\u{1e}",
        ].joined()
        let merges = MergeLog.parse(text)
        #expect(merges == [
            Merge(commit: "aaa", mergedTip: "p2", title: "Add the shelf"),
            Merge(commit: "bbb", mergedTip: "p4", title: "Merge branch 'y'"),
        ])
    }
}

@Suite("Build info")
struct BuildInfoTests {
    static let sha = "0123456789abcdef0123456789abcdef01234567"

    @Test func itIsReadFromWhatBundleShWrote() {
        let info: [String: Any] = [
            "NicheBuildCommit": Self.sha, "NicheGitDir": "/Users/someone/code/niche/.git",
            "NicheBuildBranch": "main", "NicheBuildDirty": false,
        ]
        #expect(BuildInfo(infoDictionary: info) == BuildInfo(
            commit: Self.sha, gitDir: URL(filePath: "/Users/someone/code/niche/.git", directoryHint: .isDirectory), branch: "main", dirty: false
        ))
    }

    @Test func aBuildWithoutItOrWithARelativeDirectoryHasNone() {
        #expect(BuildInfo(infoDictionary: [:]) == nil)
        #expect(BuildInfo(infoDictionary: ["NicheBuildCommit": Self.sha]) == nil)
        #expect(BuildInfo(infoDictionary: ["NicheBuildCommit": Self.sha, "NicheGitDir": ".git"]) == nil)
        #expect(BuildInfo(infoDictionary: ["NicheBuildCommit": "HEAD", "NicheGitDir": "/x/.git"]) == nil)
    }

    @Test func aBuildTheUpdaterCombinedWithMainSaysWhichMain() {
        let main = "fedcba9876543210fedcba9876543210fedcba98"
        let info: [String: Any] = ["NicheBuildCommit": Self.sha, "NicheGitDir": "/x/.git", "NicheBuildMain": main.uppercased()]
        #expect(BuildInfo(infoDictionary: info)?.combinedMain == main)
        #expect(BuildInfo(infoDictionary: ["NicheBuildCommit": Self.sha, "NicheGitDir": "/x/.git", "NicheBuildMain": "HEAD"])?.combinedMain == nil)
    }

    @Test func aDetachedHeadHasNoBranch() {
        let info: [String: Any] = ["NicheBuildCommit": Self.sha, "NicheGitDir": "/x/.git", "NicheBuildBranch": ""]
        #expect(BuildInfo(infoDictionary: info)?.branch == nil)
        #expect(BuildInfo(infoDictionary: info)?.dirty == false)
    }
}
