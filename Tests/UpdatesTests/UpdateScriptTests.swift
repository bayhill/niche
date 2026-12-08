import CryptoKit
import Foundation
import NotchCore
import Testing
@testable import Updates

/// Runs the real `scripts/update.sh` and `scripts/install.sh` against scratch repositories, a scratch folder for the
/// updater's own copy of the code and a scratch install folder, as the app launches them (detached, with a bare
/// environment). Only the build is a stand-in: a tiny signed bundle that records the commit it was built from, or a
/// failure when the commit carries a `FAIL_BUILD` file.
@Suite("Updater script", .serialized)
struct UpdateScriptTests {
    static let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let stubBuild = """
        #!/bin/bash
        set -euo pipefail
        cd "$(dirname "$0")/.."
        if [ -f FAIL_BUILD ]; then echo "stub: the build fails"; exit 1; fi
        APP=build/Niche.app
        rm -rf "$APP"
        mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
        printf '#!/bin/sh\\nexit 0\\n' > "$APP/Contents/MacOS/Niche"
        chmod +x "$APP/Contents/MacOS/Niche"
        printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Niche</string><key>CFBundleIdentifier</key><string>test.niche.stub</string></dict></plist>' > "$APP/Contents/Info.plist"
        git rev-parse HEAD > "$APP/Contents/Resources/head"
        echo "${NICHE_BUILD_COMMIT:-$(git rev-parse HEAD)}" > "$APP/Contents/Resources/commit"
        echo "${NICHE_BUILD_MAIN:-unset}" > "$APP/Contents/Resources/main"
        plutil -insert NicheBuildCommit -string "${NICHE_BUILD_COMMIT:-$(git rev-parse HEAD)}" "$APP/Contents/Info.plist"
        plutil -insert NicheBuildBranch -string "${NICHE_BUILD_BRANCH-$(git symbolic-ref --quiet --short HEAD || true)}" "$APP/Contents/Info.plist"
        if [ -n "${NICHE_BUILD_MAIN:-}" ]; then plutil -insert NicheBuildMain -string "$NICHE_BUILD_MAIN" "$APP/Contents/Info.plist"; fi
        echo "${INSTALL:-unset}" > "$APP/Contents/Resources/install"
        echo "${NICHE_BUILD_GIT_DIR:-unset}" > "$APP/Contents/Resources/gitdir"
        echo "${NICHE_SIGN_IDENTITY:-unset} ${NICHE_SIGN_REQUIRED:-unset}" > "$APP/Contents/Resources/signing"
        codesign --force --sign - "$APP" 2>/dev/null
        """

    /// A clone whose main carries the stand-in build and the real install script, and an installed copy of it.
    struct Setup {
        let git: ScratchGit
        let installDir: URL
        let sourceDir: URL
        let caches: URL
        /// The updater as the app launches it, with no git configuration of the person running the tests.
        var launcher: ScriptUpdateLauncher { launcher(adding: [:]) }

        /// The launcher with more in its environment, or something else in place of what it has.
        func launcher(adding extra: [String: String]) -> ScriptUpdateLauncher {
            let environment = ["NICHE_RELAUNCH": "0", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
            return ScriptUpdateLauncher(
                script: UpdateScriptTests.repo.appending(path: "scripts/update.sh"), gitDir: git.cloneGitDir,
                sourceDir: sourceDir, installDir: installDir, log: caches.appending(path: "update.log"),
                statusFile: caches.appending(path: "update.status"), home: git.root,
                environment: environment.merging(extra) { _, new in new }
            )
        }

        init() throws {
            git = try ScratchGit()
            let scripts = git.upstream.appending(path: "scripts", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
            try UpdateScriptTests.stubBuild.write(to: scripts.appending(path: "bundle.sh"), atomically: true, encoding: .utf8)
            for name in ["install.sh", "sign-identity.sh"] {
                try FileManager.default.copyItem(
                    at: UpdateScriptTests.repo.appending(path: "scripts/\(name)"), to: scripts.appending(path: name)
                )
            }
            for name in ["bundle.sh", "install.sh", "sign-identity.sh"] {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scripts.appending(path: name).path)
            }
            try "build/\n".write(to: git.upstream.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
            try git.run(["add", "."], in: git.upstream)
            try git.run(["commit", "--quiet", "-m", "Add the build"], in: git.upstream)
            try git.run(["push", "--quiet", "origin", "main"], in: git.upstream)
            try git.run(["pull", "--quiet", "--ff-only"], in: git.clone)

            installDir = git.root.appending(path: "Applications", directoryHint: .isDirectory)
            caches = git.root.appending(path: "Caches", directoryHint: .isDirectory)
            sourceDir = caches.appending(path: "source", directoryHint: .isDirectory)
            // What is installed now: a build of the clone as it is.
            try installBuildOfClone()
        }

        /// Builds the clone as it is checked out now and installs that, as a person does by hand.
        func installBuildOfClone() throws {
            let built = try run("/bin/bash", [git.clone.appending(path: "scripts/bundle.sh").path])
            #expect(built == 0)
            try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
            let app = installDir.appending(path: "Niche.app")
            if FileManager.default.fileExists(atPath: app.path) { try FileManager.default.removeItem(at: app) }
            try FileManager.default.copyItem(at: git.clone.appending(path: "build/Niche.app"), to: app)
        }

        /// What the installed copy's Info.plist says about its build, as the app reads it.
        var installedBuild: BuildInfo? {
            let plist = installDir.appending(path: "Niche.app/Contents/Info.plist")
            guard var info = NSDictionary(contentsOf: plist) as? [String: Any] else { return nil }
            info["NicheGitDir"] = git.cloneGitDir.path
            return BuildInfo(infoDictionary: info)
        }

        var installedCommit: String? { installed("commit") }

        /// Changes what the installed copy's Info.plist says about its build.
        func record(_ key: String, _ type: String, _ value: String) throws {
            let plist = installDir.appending(path: "Niche.app/Contents/Info.plist")
            #expect(try UpdateScriptTests.runTool("/usr/bin/plutil", ["-replace", key, "-\(type)", value, plist.path]) == 0)
        }

        /// The local branches of the updater's copy of the code.
        var updaterBranches: [String] {
            get throws {
                try git.run(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: sourceDir)
                    .split(separator: "\n").map(String.init)
            }
        }

        /// A global git configuration that gets in an updater's way, were it listened to: a protocol that does not
        /// give out commits by hash, merges only of signed commits, hooks that fail, and a template with one.
        func hostileGitConfig() throws -> URL {
            let hooks = git.root.appending(path: "hostile-hooks", directoryHint: .isDirectory)
            let template = git.root.appending(path: "hostile-template", directoryHint: .isDirectory)
            let templateHooks = template.appending(path: "hooks", directoryHint: .isDirectory)
            for dir in [hooks, templateHooks] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for name in ["post-checkout", "post-merge", "pre-merge-commit", "prepare-commit-msg", "commit-msg"] {
                    let hook = dir.appending(path: name)
                    try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
                }
            }
            let config = git.root.appending(path: "hostile.gitconfig")
            try """
                [protocol]
                \tversion = 0
                [merge]
                \tverifySignatures = true
                [core]
                \thooksPath = \(hooks.path)
                [init]
                \ttemplateDir = \(template.path)
                [fetch]
                \tpruneTags = true

                """.write(to: config, atomically: true, encoding: .utf8)
            return config
        }

        /// A line the stand-in build left in the installed copy's Resources.
        func installed(_ name: String) -> String? {
            try? String(contentsOf: installDir.appending(path: "Niche.app/Contents/Resources/\(name)"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var logText: String { (try? String(contentsOf: launcher.log, encoding: .utf8)) ?? "" }

        /// Launches the updater and waits for it to finish.
        func update(adding extra: [String: String] = [:]) async throws -> UpdateRunStatus? {
            let launcher = launcher(adding: extra)
            #expect(await launcher.launch())
            let deadline = Date.now.addingTimeInterval(60)
            while launcher.status() == .running, Date.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            return launcher.status()
        }

        private func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            process.environment = git.environment
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
    }

    @Test func itBuildsMainInItsOwnCopyAndPutsTheNewCopyInPlace() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        #expect(setup.installedCommit == old)
        let main = try setup.git.mergePullRequest(1, title: "A change")

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == main)
        #expect(setup.installed("install") == "0", "it builds without installing, then installs itself")
        #expect(setup.installedBuild?.branch == "main", "no branch is checked out in its copy, and the build is still told main")
        #expect(try setup.updaterBranches.isEmpty)
        #expect(setup.installed("gitdir") == setup.git.cloneGitDir.path, "the build names the clone, not its own copy")
        #expect(setup.installed("signing") == "unset unset", "an ad-hoc copy asks for no identity")
        #expect(try setup.git.head(setup.git.clone) == old, "the clone's checkout is not pulled")
        #expect(try setup.git.run(["rev-parse", "origin/main"], in: setup.git.clone) == main, "only main is fetched")
        #expect(setup.logText.contains("==> Done"))

        // Again, from the copy it already has.
        let next = try setup.git.mergePullRequest(2, title: "Another change")
        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == next)
        #expect(!setup.logText.contains("Making the updater's copy"))

        // And with that copy gone, as when the caches are cleared.
        try FileManager.default.removeItem(at: setup.sourceDir)
        let last = try setup.git.mergePullRequest(3, title: "A third change")
        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == last)
    }

    /// The clone is the user's, perhaps in use: the one fetch into it moves origin/main and leaves the rest be.
    @Test func theFetchIntoTheCloneLeavesTheUsersFetchHeadAndHooksAlone() async throws {
        let setup = try Setup()
        let main = try setup.git.mergePullRequest(1, title: "A change")
        try setup.git.watchClone()

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == main)
        #expect(try setup.git.run(["rev-parse", "origin/main"], in: setup.git.clone) == main)
        #expect(setup.git.cloneWasLeftAlone)
    }

    /// A ref the user's own git holds at that moment: the update stops, once, and says so.
    @Test func aRefTheUsersOwnGitHoldsStopsTheUpdate() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        try setup.git.mergePullRequest(1, title: "A change")
        try "".write(to: setup.git.cloneGitDir.appending(path: "refs/remotes/origin/main.lock"), atomically: true, encoding: .utf8)

        #expect(try await setup.update() == .failed)
        #expect(setup.installedCommit == old)
        #expect(setup.logText.contains("Fetching main did not succeed."))
        #expect(setup.logText.components(separatedBy: "==> Fetching main").count == 2, "not tried again")
    }

    /// An origin reached over SSH with a `core.sshCommand` of the user's (the key they chose): it is what runs.
    @Test func theUsersOwnSSHCommandIsWhatFetchesMain() async throws {
        let setup = try Setup()
        let main = try setup.git.mergePullRequest(1, title: "A change")
        try setup.git.reachOriginOverSSH()

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == main)
        #expect(FileManager.default.fileExists(atPath: setup.git.sshCalls.path))
    }

    @Test func aCloneWithNoOriginOrThatIsGoneStopsTheUpdateAndSaysWhich() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        try setup.git.mergePullRequest(1, title: "A change")
        let clone = setup.git.clone.path

        try setup.git.run(["remote", "remove", "origin"], in: setup.git.clone)
        #expect(try await setup.update() == .failed)
        #expect(setup.logText.contains("The copy of the code Niche was built from, at \(clone), has no origin; build Niche again from a clone that has one."))

        try FileManager.default.moveItem(at: setup.git.clone, to: setup.git.root.appending(path: "moved"))
        #expect(try await setup.update() == .failed)
        #expect(setup.logText.contains("The copy of the code Niche was built from is no longer at \(clone); build Niche again from your clone."))
        #expect(setup.logText.contains("The installed Niche was not changed."))
        #expect(setup.installedCommit == old)
    }

    /// A copy signed ad-hoc has no certificate to keep: it is updated, and the log says what that costs.
    @Test func aCopySignedAdHocIsUpdatedAndTheLogSaysMacOSWillAskAgain() async throws {
        let setup = try Setup()
        let main = try setup.git.mergePullRequest(1, title: "A change")
        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == main)
        #expect(setup.installed("signing") == "unset unset", "no certificate is asked for, and none is required")
        #expect(setup.logText.contains("The installed copy is signed ad-hoc"))
        #expect(setup.logText.contains("macOS will ask for"))
    }

    /// A copy built from an unmerged branch: Update adds main to that branch, and the next check knows the result.
    @Test func aCopyBuiltFromABranchKeepsItsChangesAndGetsMain() async throws {
        let setup = try Setup()
        let git = setup.git
        try git.run(["checkout", "--quiet", "-b", "feature"], in: git.clone)
        let mine = try git.commit("My unmerged work", file: "feature.txt", in: git.clone)
        try setup.installBuildOfClone()
        try git.run(["checkout", "--quiet", "main"], in: git.clone)
        let main = try git.mergePullRequest(1, title: "Someone else's change")

        let notice = try #require(await git.check(built: mine).check().notice)
        #expect(notice.path == .withBranch)
        #expect(notice.canInstall)

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        let head = try #require(setup.installed("head"))
        #expect(setup.installedCommit == mine, "the build names the branch commit, which the clone knows")
        #expect(setup.installed("main") == main)
        // The updater's copy holds the merge of the branch and main; the clone is not changed.
        #expect(try git.run(["rev-parse", "\(head)^1", "\(head)^2"], in: setup.sourceDir) == "\(mine)\n\(main)")
        #expect(try setup.updaterBranches.isEmpty, "it builds a commit, and tells the build the branch's name")
        #expect(try git.run(["symbolic-ref", "--short", "HEAD"], in: git.clone) == "main")
        #expect(try git.run(["rev-parse", "feature"], in: git.clone) == mine)

        // The next check, from what the new copy recorded: nothing new, then only what merged since.
        let built = try #require(setup.installedBuild)
        #expect(built.commit == mine)
        #expect(built.combinedMain == main)
        #expect(built.branch == "feature")
        let check = GitUpdateCheck(build: built, git: Git(gitDir: git.cloneGitDir, runner: ProcessCommandRunner(), baseEnvironment: git.environment))
        #expect(await check.check() == .upToDate)
        try git.mergePullRequest(2, title: "A later change")
        let later = try #require(await check.check().notice)
        #expect(later.merges.map(\.title) == ["A later change"])
        #expect(later.path == .withBranch)

        // With the updater's copy gone, it starts again from the branch commit, not from the last merge.
        try FileManager.default.removeItem(at: setup.sourceDir)
        let newest = try git.run(["rev-parse", "origin/main"], in: git.upstream)
        #expect(try await setup.update() == .installed, "\(setup.logText)")
        let again = try #require(setup.installed("head"))
        #expect(try git.run(["rev-parse", "\(again)^1", "\(again)^2"], in: setup.sourceDir) == "\(mine)\n\(newest)")
        #expect(setup.installedCommit == mine)
    }

    @Test func aBranchThatClashesWithMainKeepsTheInstalledCopy() async throws {
        let setup = try Setup()
        let git = setup.git
        let shared = git.clone.appending(path: "shared.txt")
        try git.run(["checkout", "--quiet", "-b", "feature"], in: git.clone)
        try "mine\n".write(to: shared, atomically: true, encoding: .utf8)
        try git.run(["add", "shared.txt"], in: git.clone)
        try git.run(["commit", "--quiet", "-m", "My version"], in: git.clone)
        let mine = try git.head(git.clone)
        try setup.installBuildOfClone()

        try git.run(["checkout", "--quiet", "-b", "theirs", "main"], in: git.upstream)
        try "theirs\n".write(to: git.upstream.appending(path: "shared.txt"), atomically: true, encoding: .utf8)
        try git.run(["add", "shared.txt"], in: git.upstream)
        try git.run(["commit", "--quiet", "-m", "Their version"], in: git.upstream)
        try git.mergeIntoMain("theirs", number: 3, title: "Their version")

        #expect(try await setup.update() == .clashed)
        #expect(setup.launcher.clashedCommit() == mine, "which build clashed outlives the status")
        #expect(setup.installedCommit == mine)
        #expect(setup.installed("main") == "unset", "the installed copy is the hand-built one")
        #expect(setup.logText.contains("Your branch and main change the same lines; merge main into your branch in your clone, then build again."))
        #expect(setup.logText.contains("  shared.txt"), "the log names the file both changed")
        #expect(setup.logText.contains("The installed Niche was not changed."))
        #expect(try git.run(["status", "--porcelain"], in: setup.sourceDir).isEmpty, "the stopped merge is put back")

        // An update that fails for another reason overwrites the status, and the clash is still known.
        try git.run(["remote", "set-url", "origin", git.root.appending(path: "gone.git").path], in: git.clone)
        #expect(try await setup.update() == .failed)
        #expect(setup.launcher.clashedCommit() == mine)
        try git.run(["remote", "set-url", "origin", git.origin.path], in: git.clone)

        // Once main no longer clashes (here: the branch takes main's line), the next update works from the same copy.
        try git.run(["checkout", "--quiet", "feature"], in: git.clone)
        try git.run(["pull", "--quiet", "--no-rebase", "-X", "theirs", "origin", "main"], in: git.clone)
        try setup.installBuildOfClone()
        try git.mergePullRequest(4, title: "Another change")
        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == (try git.head(git.clone)))
        #expect(setup.launcher.clashedCommit() == nil, "a merge that worked forgets the clash")
    }

    /// A person's own git settings are for their work: none of them stops or changes an update.
    @Test func aHostileGlobalGitConfigDoesNotStopABranchUpdate() async throws {
        let setup = try Setup()
        let git = setup.git
        let hostile = ["GIT_CONFIG_GLOBAL": try setup.hostileGitConfig().path]
        // The updater's copy is made first, so the branch commit is one it has to ask the clone for.
        try git.mergePullRequest(1, title: "A change")
        #expect(try await setup.update(adding: hostile) == .installed, "\(setup.logText)")
        #expect(!FileManager.default.fileExists(atPath: setup.sourceDir.appending(path: ".git/hooks/post-checkout").path))

        try git.run(["checkout", "--quiet", "-b", "feature"], in: git.clone)
        let mine = try git.commit("My unmerged work", file: "feature.txt", in: git.clone)
        try setup.installBuildOfClone()
        // No branch points at the built commit any more: only protocol 2 gives it out by its hash.
        try git.commit("More work", file: "more.txt", in: git.clone)
        let main = try git.mergePullRequest(2, title: "Someone else's change")

        #expect(try await setup.update(adding: hostile) == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == mine)
        #expect(setup.installed("main") == main)
        #expect(setup.installedBuild?.branch == "feature")
    }

    @Test func aBuiltCommitNoBranchPointsAtIsTakenIntoAnExistingCopy() async throws {
        let setup = try Setup()
        let git = setup.git
        try git.mergePullRequest(1, title: "A change")
        #expect(try await setup.update() == .installed, "\(setup.logText)")

        try git.run(["checkout", "--quiet", "-b", "feature"], in: git.clone)
        let mine = try git.commit("My unmerged work", file: "feature.txt", in: git.clone)
        try setup.installBuildOfClone()
        try git.commit("More work", file: "more.txt", in: git.clone)
        let main = try git.mergePullRequest(2, title: "Someone else's change")

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        let head = try #require(setup.installed("head"))
        #expect(try git.run(["rev-parse", "\(head)^1", "\(head)^2"], in: setup.sourceDir) == "\(mine)\n\(main)")
        #expect(!setup.logText.contains("Making the updater's copy"))
    }

    /// A branch named fix, then one named fix/notch: git cannot hold both names, and the updater's copy holds neither.
    @Test func aBranchRenamedUnderItsOldNameStillUpdates() async throws {
        let setup = try Setup()
        let git = setup.git
        try git.mergePullRequest(1, title: "A change")
        #expect(try await setup.update() == .installed, "\(setup.logText)")
        // As an earlier updater left its copy: on a branch named as the build's was.
        try git.run(["checkout", "--quiet", "-b", "fix"], in: setup.sourceDir)

        try git.run(["checkout", "--quiet", "-b", "fix/notch"], in: git.clone)
        let mine = try git.commit("My fix", file: "fix.txt", in: git.clone)
        try setup.installBuildOfClone()
        try git.mergePullRequest(2, title: "Another change")

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == mine)
        #expect(setup.installedBuild?.branch == "fix/notch")
        #expect(try setup.updaterBranches.isEmpty)
    }

    /// Git's own lock, left by an update that was killed, is nobody's once the updater's lock is held.
    @Test func aLockAKilledUpdateLeftInItsCopyDoesNotStopTheNext() async throws {
        let setup = try Setup()
        try setup.git.mergePullRequest(1, title: "A change")
        #expect(try await setup.update() == .installed, "\(setup.logText)")
        try "".write(to: setup.sourceDir.appending(path: ".git/index.lock"), atomically: true, encoding: .utf8)

        let main = try setup.git.mergePullRequest(2, title: "Another change")
        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == main)
    }

    @Test func aCopyBuiltFromNoBranchKeepsItsCommitAndRecordsNoBranch() async throws {
        let setup = try Setup()
        let git = setup.git
        try git.run(["checkout", "--quiet", "--detach"], in: git.clone)
        let mine = try git.commit("Work on no branch", file: "detached.txt", in: git.clone)
        try setup.installBuildOfClone()
        #expect(setup.installedBuild?.branch == nil)
        try git.run(["checkout", "--quiet", "main"], in: git.clone)
        let main = try git.mergePullRequest(1, title: "Someone else's change")

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == mine)
        #expect(setup.installed("main") == main)
        #expect(setup.installedBuild?.branch == nil)
        #expect(setup.logText.contains("Add main to the build"))
    }

    /// Commits made on the clone's own main and not pushed: a branch like any other, which happens to be named main.
    @Test func aLocalMainAheadOfTheRemoteKeepsItsCommits() async throws {
        let setup = try Setup()
        let git = setup.git
        let mine = try git.commit("Not pushed", file: "local.txt", in: git.clone)
        try setup.installBuildOfClone()
        let main = try git.mergePullRequest(1, title: "Someone else's change")

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        let head = try #require(setup.installed("head"))
        #expect(try git.run(["rev-parse", "\(head)^1", "\(head)^2"], in: setup.sourceDir) == "\(mine)\n\(main)")
        #expect(setup.installedCommit == mine)
        #expect(setup.installedBuild?.branch == "main")
        #expect(setup.installedBuild?.combinedMain == main)
        #expect(try git.head(git.clone) == mine, "the clone's main is not moved")
    }

    @Test func aBuiltCommitTheCloneNoLongerHasStopsTheUpdateAndSaysSo() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        try setup.record("NicheBuildCommit", "string", String(repeating: "a", count: 40))
        try setup.git.mergePullRequest(1, title: "A change")

        #expect(try await setup.update() == .failed)
        #expect(setup.installed("head") == old)
        #expect(setup.logText.contains("is no longer in your clone; build it again."))
        #expect(setup.launcher.clashedCommit() == nil)
    }

    /// Run by hand over a copy built with uncommitted changes: the app offers no Update for one.
    @Test func aCopyBuiltWithUncommittedChangesIsReplacedOnlyWhenForced() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        try setup.record("NicheBuildDirty", "bool", "true")
        let main = try setup.git.mergePullRequest(1, title: "A change")

        #expect(await setup.launcher.launch() == false, "refused at once, where the person running it sees it")
        #expect(setup.launcher.status() == nil, "nothing was started")
        #expect(setup.installed("head") == old)

        #expect(try await setup.update(adding: ["NICHE_FORCE": "1"]) == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == main)
    }

    /// A copy whose Info.plist records no build (one made before the updater, or by hand) gets main.
    @Test func aCopyThatRecordsNoBuildGetsMain() async throws {
        let setup = try Setup()
        let plist = setup.installDir.appending(path: "Niche.app/Contents/Info.plist")
        for key in ["NicheBuildCommit", "NicheBuildBranch"] {
            #expect(try UpdateScriptTests.runTool("/usr/bin/plutil", ["-remove", key, plist.path]) == 0)
        }
        let main = try setup.git.mergePullRequest(1, title: "A change")
        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == main)
        #expect(setup.installed("main") == "unset")
    }

    @Test func aFailedBuildKeepsTheInstalledCopyAndSaysSoInTheLog() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        try setup.git.run(["checkout", "--quiet", "-b", "breaks", "main"], in: setup.git.upstream)
        try setup.git.commit("Break the build", file: "FAIL_BUILD", in: setup.git.upstream)
        try setup.git.mergeIntoMain("breaks", number: 2, title: "Break the build")

        #expect(try await setup.update() == .failed)
        #expect(setup.installedCommit == old)
        #expect(setup.logText.contains("The build did not succeed."))
        #expect(setup.logText.contains("The installed Niche was not changed."))
    }

    @Test func theClonesBranchAndWorkAreNeverTouched() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        let main = try setup.git.mergePullRequest(1, title: "A change")
        try setup.git.run(["checkout", "--quiet", "-b", "elsewhere"], in: setup.git.clone)
        let notes = setup.git.clone.appending(path: "notes.txt")
        try "work in progress".write(to: notes, atomically: true, encoding: .utf8)

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(setup.installedCommit == main)
        #expect(try setup.git.run(["symbolic-ref", "--short", "HEAD"], in: setup.git.clone) == "elsewhere")
        #expect(try setup.git.head(setup.git.clone) == old)
        #expect(try String(contentsOf: notes, encoding: .utf8) == "work in progress")
    }

    @Test func aFolderTheUpdaterDidNotMakeIsLeftAlone() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        try setup.git.mergePullRequest(1, title: "A change")
        try FileManager.default.createDirectory(at: setup.sourceDir, withIntermediateDirectories: true)
        let keep = setup.sourceDir.appending(path: "keep.txt")
        try "mine".write(to: keep, atomically: true, encoding: .utf8)

        #expect(try await setup.update() == .failed)
        #expect(setup.installedCommit == old)
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(setup.logText.contains("is not empty"))
    }

    @Test func aSecondUpdateWhileOneRunsLeavesItsLogAlone() async throws {
        let setup = try Setup()
        // An update under way: its lock names a live process (this one), and its log says what it is doing.
        let lock = URL(filePath: setup.launcher.statusFile.path + ".lock", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        try "\(ProcessInfo.processInfo.processIdentifier)".write(to: lock.appending(path: "pid"), atomically: true, encoding: .utf8)
        try "==> Building".write(to: setup.launcher.log, atomically: true, encoding: .utf8)
        try "running".write(to: setup.launcher.statusFile, atomically: true, encoding: .utf8)

        #expect(await setup.launcher.launch() == false)
        #expect(setup.logText == "==> Building")
        #expect(setup.launcher.status() == .running)
    }

    @Test func anUpdateThatWasKilledReadsAsFailed() throws {
        let setup = try Setup()
        try FileManager.default.createDirectory(at: setup.launcher.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "running".write(to: setup.launcher.statusFile, atomically: true, encoding: .utf8)
        #expect(setup.launcher.status() == .running, "not yet holding the lock")

        let lock = URL(filePath: setup.launcher.statusFile.path + ".lock", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        try "\(ProcessInfo.processInfo.processIdentifier)".write(to: lock.appending(path: "pid"), atomically: true, encoding: .utf8)
        #expect(setup.launcher.status() == .running)

        // A pid no process has: pid_t's largest.
        try "\(Int32.max)".write(to: lock.appending(path: "pid"), atomically: true, encoding: .utf8)
        #expect(setup.launcher.status() == .failed)
        #expect(setup.launcher.statusChanged() != nil)
    }

    // MARK: install.sh

    /// A tiny signed Niche.app at `dir`, marked so a test can tell copies apart.
    static func stubApp(in dir: URL, marker: String) throws -> URL {
        let app = dir.appending(path: "Niche.app", directoryHint: .isDirectory)
        let script = """
            set -euo pipefail
            APP="$1"
            mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
            printf '#!/bin/sh\\nexit 0\\n' > "$APP/Contents/MacOS/Niche"
            chmod +x "$APP/Contents/MacOS/Niche"
            printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Niche</string><key>CFBundleIdentifier</key><string>test.niche.stub</string></dict></plist>' > "$APP/Contents/Info.plist"
            echo "$2" > "$APP/Contents/Resources/commit"
            codesign --force --sign - "$APP" 2>/dev/null
            """
        #expect(try runTool("/bin/bash", ["-c", script, "stub", app.path, marker]) == 0)
        return app
    }

    /// Runs install.sh on `app` into `installDir`, as update.sh does; its exit status.
    static func install(_ app: URL, into installDir: URL) throws -> Int32 {
        try runTool(
            "/bin/bash", [repo.appending(path: "scripts/install.sh").path, app.path],
            environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "NICHE_INSTALL_DIR": installDir.path]
        )
    }

    @discardableResult
    static func runTool(_ tool: String, _ arguments: [String], environment: [String: String]? = nil) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// A stub Niche.app whose executable is a real program named Niche, which waits a minute: `ps` and `pgrep` know a
    /// process by its executable, so a shell script would be `sh` to them.
    static func runningStubApp(in dir: URL, marker: String, work: URL) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let app = try stubApp(in: dir, marker: marker)
        let source = work.appending(path: "waits.c")
        try "#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
        let executable = app.appending(path: "Contents/MacOS/Niche")
        #expect(try runTool("/usr/bin/cc", ["-o", executable.path, source.path]) == 0)
        #expect(try runTool("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) == 0)
        return app
    }

    /// Starts `app`'s executable by the path given, as opening the app there would.
    static func start(_ app: URL) throws -> Process {
        let process = Process()
        process.executableURL = app.appending(path: "Contents/MacOS/Niche")
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    static func marker(of app: URL) -> String? {
        try? String(contentsOf: app.appending(path: "Contents/Resources/commit"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func installSwapsTheCopyAndLeavesNothingBeside() throws {
        let git = try ScratchGit()
        let installDir = git.root.appending(path: "Applications", directoryHint: .isDirectory)
        let builds = git.root.appending(path: "builds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: builds, withIntermediateDirectories: true)
        _ = try Self.stubApp(in: installDir, marker: "old")
        let new = try Self.stubApp(in: builds, marker: "new")

        #expect(try Self.install(new, into: installDir) == 0)
        #expect(Self.marker(of: installDir.appending(path: "Niche.app")) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: installDir.path) == ["Niche.app"])
    }

    /// Where the one-step swap does not work, the two renames still put the new copy in place, and say so: in the
    /// update log, a swap that never works shows rather than passing for one.
    @Test func installSaysWhenItCouldNotSwap() throws {
        let git = try ScratchGit()
        let installDir = git.root.appending(path: "Applications", directoryHint: .isDirectory)
        let builds = git.root.appending(path: "builds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: builds, withIntermediateDirectories: true)
        _ = try Self.stubApp(in: installDir, marker: "old")
        let new = try Self.stubApp(in: builds, marker: "new")

        func install(perl: String) throws -> (status: Int32, said: String) {
            let process = Process()
            process.executableURL = URL(filePath: "/bin/bash")
            process.arguments = [Self.repo.appending(path: "scripts/install.sh").path, new.path]
            process.environment = [
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "NICHE_INSTALL_DIR": installDir.path, "NICHE_INSTALL_PERL": perl,
            ]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return (process.terminationStatus, said)
        }
        let fallback = try install(perl: "/usr/bin/false")
        #expect(fallback.status == 0, "\(fallback.said)")
        #expect(fallback.said.contains("the one-step swap did not work here"))
        #expect(Self.marker(of: installDir.appending(path: "Niche.app")) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: installDir.path) == ["Niche.app"])

        _ = try Self.stubApp(in: builds, marker: "newer")
        let swapped = try install(perl: "/usr/bin/perl")
        #expect(swapped.status == 0 && !swapped.said.contains("did not work"), "\(swapped.said)")
        #expect(Self.marker(of: installDir.appending(path: "Niche.app")) == "newer")
    }

    @Test func installPutsBackACopyLeftAsideAndRefusesOneThatDoesNotVerify() throws {
        let git = try ScratchGit()
        let installDir = git.root.appending(path: "Applications", directoryHint: .isDirectory)
        let builds = git.root.appending(path: "builds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: builds, withIntermediateDirectories: true)
        // An install stopped between its renames: the old copy aside, none in place.
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        let aside = try Self.stubApp(in: builds, marker: "old")
        try FileManager.default.moveItem(at: aside, to: installDir.appending(path: ".Niche.app.old"))
        // A new copy whose signature no longer matches its contents.
        let broken = try Self.stubApp(in: builds, marker: "new")
        try "tampered".write(to: broken.appending(path: "Contents/Resources/commit"), atomically: true, encoding: .utf8)

        #expect(try Self.install(broken, into: installDir) != 0)
        #expect(Self.marker(of: installDir.appending(path: "Niche.app")) == "old", "the copy left aside is back")
        #expect(try FileManager.default.contentsOfDirectory(atPath: installDir.path) == ["Niche.app"])
    }

    /// A copy that fails half way must not stay beside the installed app.
    @Test func aCopyThatFailsHalfWayLeavesNothingBeside() throws {
        let git = try ScratchGit()
        let installDir = git.root.appending(path: "Applications", directoryHint: .isDirectory)
        let builds = git.root.appending(path: "builds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: builds, withIntermediateDirectories: true)
        _ = try Self.stubApp(in: installDir, marker: "old")
        let new = try Self.stubApp(in: builds, marker: "new")
        // A ditto that runs out of room: part of the copy, then a failure.
        let tools = try Self.stubTools(in: git.root, [
            "ditto": "mkdir -p \"$2/Contents\"; echo half > \"$2/Contents/half\"; exit 1",
        ])

        let status = try Self.runTool(
            "/bin/bash", [Self.repo.appending(path: "scripts/install.sh").path, new.path],
            environment: ["PATH": "\(tools.path):/usr/bin:/bin:/usr/sbin:/sbin", "NICHE_INSTALL_DIR": installDir.path]
        )
        #expect(status != 0)
        #expect(Self.marker(of: installDir.appending(path: "Niche.app")) == "old")
        #expect(try FileManager.default.contentsOfDirectory(atPath: installDir.path) == ["Niche.app"])
    }

    /// ~/Applications kept somewhere else and reached through a symlink: the running copy's path and the folder's
    /// are then written differently, and are the same place. A Niche running from another folder is not.
    @Test func installQuitsTheCopyRunningFromASymlinkedFolderAndNoOther() throws {
        let git = try ScratchGit()
        let real = git.root.appending(path: "Disk/Applications", directoryHint: .isDirectory)
        let link = git.root.appending(path: "Applications")
        let other = git.root.appending(path: "Other", directoryHint: .isDirectory)
        let builds = git.root.appending(path: "builds", directoryHint: .isDirectory)
        for dir in [real, other, builds] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let installed = try Self.runningStubApp(in: real, marker: "old", work: git.root)
        let elsewhere = try Self.runningStubApp(in: other, marker: "elsewhere", work: git.root)
        let new = try Self.stubApp(in: builds, marker: "new")

        // Started by its real path, installed by the symlinked one.
        let running = try Self.start(installed)
        let bystander = try Self.start(elsewhere)
        defer { running.terminate(); bystander.terminate() }

        #expect(try Self.install(new, into: link) == 0)
        #expect(Self.marker(of: real.appending(path: "Niche.app")) == "new")
        let deadline = Date.now.addingTimeInterval(5)
        while running.isRunning, Date.now < deadline { Thread.sleep(forTimeInterval: 0.05) }
        #expect(!running.isRunning, "the installed copy was quit")
        #expect(bystander.isRunning, "a Niche somewhere else was not")
        #expect(try FileManager.default.contentsOfDirectory(atPath: real.path) == ["Niche.app"])

        // And the other way round: started through the symlink, installed by the real path.
        let again = try Self.runningStubApp(in: builds.appending(path: "again", directoryHint: .isDirectory), marker: "again", work: git.root)
        #expect(try Self.install(again, into: real) == 0)
        let throughLink = try Self.start(link.appending(path: "Niche.app"))
        defer { throughLink.terminate() }
        #expect(try Self.install(new, into: real) == 0)
        let later = Date.now.addingTimeInterval(5)
        while throughLink.isRunning, Date.now < later { Thread.sleep(forTimeInterval: 0.05) }
        #expect(!throughLink.isRunning)
        #expect(bystander.isRunning)
    }

    // MARK: sign-identity.sh

    /// Stand-ins for command-line tools, each a line of shell, in a folder to put first on `PATH`.
    static func stubTools(in root: URL, _ tools: [String: String]) throws -> URL {
        let dir = root.appending(path: "tools-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, body) in tools {
            let tool = dir.appending(path: name)
            try "#!/bin/bash\n\(body)\n".write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        return dir
    }

    /// A codesign that says `info` about any app, as `codesign -dvv` does, and hands out `leaf` (and the certificate
    /// that vouches for it) when asked for the certificates; `status` is how the first of those ends.
    static func stubCodesign(in root: URL, info: String, leaf: String?, status: Int = 0) throws -> URL {
        let said = root.appending(path: "said-\(UUID().uuidString)")
        try info.write(to: said, atomically: true, encoding: .utf8)
        let certificates = leaf.map { "printf '%s' '\($0)' > \"${prefix}0\"; printf 'an authority' > \"${prefix}1\"" } ?? "true"
        return try stubTools(in: root, ["codesign": """
            prefix=""
            for argument in "$@"; do case "$argument" in --extract-certificates=*) prefix="${argument#*=}" ;; esac; done
            if [ -n "$prefix" ]; then \(certificates); exit 0; fi
            cat '\(said.path)' >&2
            exit \(status)
            """])
    }

    /// Runs sign-identity.sh with stand-in tools first on its `PATH`; how it ended and what it printed.
    static func signIdentity(_ arguments: [String], tools: URL) throws -> (status: Int32, printed: String) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = [repo.appending(path: "scripts/sign-identity.sh").path] + arguments
        process.environment = ["PATH": "\(tools.path):/usr/bin:/bin:/usr/sbin:/sbin"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static let signedInfo = """
        Executable=/Users/someone/Applications/Niche.app/Contents/MacOS/Niche
        Identifier=dev.bayhill.niche
        CodeDirectory v=20500 size=1234 flags=0x10000(runtime) hashes=30+7 location=embedded
        Signature size=1800
        Authority=Niche Local Signing
        TeamIdentifier=not set

        """

    /// The new copy is signed with the installed copy's own certificate: its SHA-1, not the name several can share.
    @Test func theInstalledCopysCertificateIsNamedByItsSHA1() throws {
        let git = try ScratchGit()
        let tools = try Self.stubCodesign(in: git.root, info: Self.signedInfo, leaf: "the leaf certificate")
        let expected = Insecure.SHA1.hash(data: Data("the leaf certificate".utf8)).map { String(format: "%02X", $0) }.joined()

        let leaf = try Self.signIdentity(["leaf", "/Users/someone/Applications/Niche.app"], tools: tools)
        #expect(leaf.status == 0)
        #expect(leaf.printed == expected, "the certificate that signed, not the authority behind it")
    }

    @Test func aCopySignedAdHocOrNotAtAllHasNoCertificate() throws {
        let git = try ScratchGit()
        let adHocInfo = "Identifier=dev.bayhill.niche\nCodeDirectory v=20500 size=1234 flags=0x10002(adhoc,runtime) hashes=30+7 location=embedded\nSignature=adhoc\n"
        let adHoc = try Self.signIdentity(["leaf", "/x/Niche.app"], tools: try Self.stubCodesign(in: git.root, info: adHocInfo, leaf: nil))
        #expect(adHoc.status == 0)
        #expect(adHoc.printed == "")

        let unsignedTools = try Self.stubCodesign(in: git.root, info: "/x/Niche.app: code object is not signed at all\n", leaf: nil, status: 1)
        let unsigned = try Self.signIdentity(["leaf", "/x/Niche.app"], tools: unsignedTools)
        #expect(unsigned.status == 0)
        #expect(unsigned.printed == "")
    }

    /// The silent ad-hoc update came from reading "no certificate" as "ad-hoc": only the signature itself says that.
    @Test func aCertificateThatCannotBeReadIsNotTakenForAdHoc() throws {
        let git = try ScratchGit()
        let unreadable = try Self.signIdentity(["leaf", "/x/Niche.app"], tools: try Self.stubCodesign(in: git.root, info: Self.signedInfo, leaf: nil))
        #expect(unreadable.status != 0)
        #expect(unreadable.printed == "")

        let broken = try Self.stubCodesign(in: git.root, info: "/x/Niche.app: No such file or directory\n", leaf: nil, status: 1)
        #expect(try Self.signIdentity(["leaf", "/x/Niche.app"], tools: broken).status != 0)
    }

    /// What the app asks macOS about its own signature, to say what an update costs a copy signed ad-hoc.
    @Test func aCopySignedAdHocIsKnownFromItsSignature() throws {
        let git = try ScratchGit()
        let adHoc = try Self.stubApp(in: git.root, marker: "ad-hoc")
        #expect(CodeSignature.isAdHoc(at: adHoc))
        #expect(!CodeSignature.isAdHoc(at: URL(filePath: "/bin/ls")), "signed with Apple's certificate")
        #expect(!CodeSignature.isAdHoc(at: git.root.appending(path: "nothing.app")), "nothing is said about what cannot be read")
    }

    /// What `security find-identity -p codesigning` prints: two certificates of one name (the second made again
    /// under the old name), and one that is valid, which is listed twice.
    static let keychain = """
        Policy: Code Signing
          Matching identities
          1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Niche Local Signing" (CSSMERR_TP_NOT_TRUSTED)
          2) BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB "Niche Local Signing" (CSSMERR_TP_NOT_TRUSTED)
          3) CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC "Apple Development: Someone (ABCDE12345)"
          4) EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE "Old Signing" (CSSMERR_TP_CERT_EXPIRED)
          5) FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF "Pulled Signing" (CSSMERR_TP_CERT_REVOKED)
             5 identities found

          Valid identities only
          1) CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC "Apple Development: Someone (ABCDE12345)"
             1 valid identities found

        """

    @Test func onlyTheExactCertificateInTheKeychainSigns() throws {
        let git = try ScratchGit()
        let listing = git.root.appending(path: "keychain.txt")
        try Self.keychain.write(to: listing, atomically: true, encoding: .utf8)
        let tools = try Self.stubTools(in: git.root, ["security": "cat '\(listing.path)'"])
        func resolve(_ identity: String) throws -> (status: Int32, printed: String) {
            try Self.signIdentity(["resolve", identity], tools: tools)
        }

        let a = String(repeating: "A", count: 40), c = String(repeating: "C", count: 40)
        #expect(try resolve(a.lowercased()) == (0, a), "a SHA-1 names one certificate, though two share its name")
        #expect(try resolve(String(repeating: "B", count: 40)) == (0, String(repeating: "B", count: 40)))
        // The certificate was deleted and made again under its old name: the name is there, the certificate is not.
        #expect(try resolve(String(repeating: "D", count: 40)) == (1, ""))
        #expect(try resolve("Niche Local Signing") == (2, ""), "a name two certificates have is refused, not guessed at")
        #expect(try resolve("Apple Development: Someone (ABCDE12345)") == (0, c), "listed twice, one certificate")
        #expect(try resolve("Niche Local") == (1, ""), "the whole name")
        #expect(try resolve("Nobody") == (1, ""))
        // Expired or revoked: codesign would refuse it after a whole build, so it cannot sign, but it is not missing.
        #expect(try resolve("Old Signing") == (3, ""))
        #expect(try resolve(String(repeating: "E", count: 40)) == (3, ""))
        #expect(try resolve("Pulled Signing") == (3, ""))
    }

    @Test func theUpdaterIsGivenABareEnvironment() throws {
        let launcher = ScriptUpdateLauncher(
            script: URL(filePath: "/x/update.sh"), gitDir: URL(filePath: "/Users/someone/niche/.git"),
            sourceDir: URL(filePath: "/tmp/x/source"), installDir: URL(filePath: "/Users/someone/Applications"), log: URL(filePath: "/tmp/x/update.log"),
            statusFile: URL(filePath: "/tmp/x/update.status"), home: URL(filePath: "/Users/someone"),
            environment: ["SSH_AUTH_SOCK": "/tmp/agent"]
        )
        let env = launcher.environment
        #expect(env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(env["SSH_AUTH_SOCK"] == "/tmp/agent")
        #expect(env["NICHE_GIT_DIR"] == "/Users/someone/niche/.git")
        #expect(env["NICHE_SOURCE_DIR"] == "/tmp/x/source")
        #expect(env["NICHE_INSTALL_DIR"] == "/Users/someone/Applications")
        #expect(Set(env.keys) == [
            "HOME", "PATH", "SSH_AUTH_SOCK", "NICHE_GIT_DIR", "NICHE_SOURCE_DIR", "NICHE_INSTALL_DIR", "NICHE_UPDATE_LOG", "NICHE_UPDATE_STATUS",
        ], "nothing that changes what an update does: no NICHE_FORCE, no NICHE_BUILD_COMMIT or NICHE_BUILD_BRANCH")
    }
}
