import Foundation
import NotchCore
import Synchronization
import Testing
@testable import Updates

/// Runs commands for real and remembers the git subcommand of each.
final class RecordingRunner: CommandRunning {
    private let calls = Mutex<[[String]]>([])
    private let real = ProcessCommandRunner()

    var subcommands: [String] {
        calls.withLock { $0 }.compactMap { args in args.first { !$0.hasPrefix("-") } }
    }

    func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
        calls.withLock { $0.append(arguments) }
        return await real.run(executable, arguments: arguments, environment: environment, timeout: timeout)
    }
}

/// Runs commands for real, except one git subcommand, which fails.
struct FailingRunner: CommandRunning {
    let subcommand: String
    private let real = ProcessCommandRunner()

    func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
        let name = arguments.first { !$0.hasPrefix("-") }
        let fails = name == subcommand
        return await real.run(fails ? URL(filePath: "/usr/bin/false") : executable, arguments: fails ? [] : arguments, environment: environment, timeout: timeout)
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

    @Test func aMissingCloneCannotCheck() async throws {
        let build = BuildInfo(commit: String(repeating: "b", count: 40), gitDir: URL(filePath: "/nonexistent/niche/.git"))
        #expect(await GitUpdateCheck(build: build).check() == .couldNotCheck)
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
