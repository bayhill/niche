import Foundation
import NotchCore
import Testing
@testable import Updates

/// Runs the real `scripts/update.sh` and `scripts/install.sh` against scratch repositories and a scratch install
/// folder, as the app launches them (detached, with a bare environment). Only the build is a stand-in: a tiny signed
/// bundle that records the commit it was built from, or a failure when the commit carries a `FAIL_BUILD` file.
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
        git rev-parse HEAD > "$APP/Contents/Resources/commit"
        echo "${INSTALL:-unset}" > "$APP/Contents/Resources/install"
        codesign --force --sign - "$APP" 2>/dev/null
        """

    /// A clone whose main carries the stand-in build and the real install script, and an installed copy of it.
    struct Setup {
        let git: ScratchGit
        let installDir: URL
        let launcher: ScriptUpdateLauncher

        init() throws {
            git = try ScratchGit()
            let scripts = git.upstream.appending(path: "scripts", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
            try UpdateScriptTests.stubBuild.write(to: scripts.appending(path: "bundle.sh"), atomically: true, encoding: .utf8)
            try FileManager.default.copyItem(
                at: UpdateScriptTests.repo.appending(path: "scripts/install.sh"), to: scripts.appending(path: "install.sh")
            )
            for name in ["bundle.sh", "install.sh"] {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scripts.appending(path: name).path)
            }
            try "build/\n".write(to: git.upstream.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
            try git.run(["add", "."], in: git.upstream)
            try git.run(["commit", "--quiet", "-m", "Add the build"], in: git.upstream)
            try git.run(["push", "--quiet", "origin", "main"], in: git.upstream)
            try git.run(["pull", "--quiet", "--ff-only"], in: git.clone)

            installDir = git.root.appending(path: "Applications", directoryHint: .isDirectory)
            let caches = git.root.appending(path: "Caches", directoryHint: .isDirectory)
            launcher = ScriptUpdateLauncher(
                script: UpdateScriptTests.repo.appending(path: "scripts/update.sh"), gitDir: git.cloneGitDir,
                installDir: installDir, log: caches.appending(path: "update.log"),
                statusFile: caches.appending(path: "update.status"), home: git.root,
                environment: ["NICHE_RELAUNCH": "0", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
            )
            // What is installed now: a build of the clone as it is.
            let built = try run("/bin/bash", [git.clone.appending(path: "scripts/bundle.sh").path])
            #expect(built == 0)
            try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: git.clone.appending(path: "build/Niche.app"), to: installDir.appending(path: "Niche.app")
            )
        }

        var installedCommit: String? {
            try? String(contentsOf: installDir.appending(path: "Niche.app/Contents/Resources/commit"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var logText: String { (try? String(contentsOf: launcher.log, encoding: .utf8)) ?? "" }

        /// Launches the updater and waits for it to finish.
        func update() async throws -> UpdateRunStatus? {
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

    @Test func itPullsBuildsWithoutInstallingAndPutsTheNewCopyInPlace() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        #expect(setup.installedCommit == old)
        let main = try setup.git.mergePullRequest(1, title: "A change")

        #expect(try await setup.update() == .installed, "\(setup.logText)")
        #expect(try setup.git.head(setup.git.clone) == main)
        #expect(setup.installedCommit == main)
        let flag = try String(contentsOf: setup.installDir.appending(path: "Niche.app/Contents/Resources/install"), encoding: .utf8)
        #expect(flag.trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        #expect(setup.logText.contains("==> Done"))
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

    @Test func aCloneOffMainIsLeftAlone() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        try setup.git.mergePullRequest(1, title: "A change")
        try setup.git.run(["checkout", "--quiet", "-b", "elsewhere"], in: setup.git.clone)

        #expect(try await setup.update() == .failed)
        #expect(try setup.git.head(setup.git.clone) == old, "nothing was pulled")
        #expect(setup.installedCommit == old)
        #expect(setup.logText.contains("is on elsewhere, not main"))
    }

    @Test func aCloneWithChangesIsLeftAlone() async throws {
        let setup = try Setup()
        let old = try setup.git.head(setup.git.clone)
        try setup.git.mergePullRequest(1, title: "A change")
        try "work in progress".write(to: setup.git.clone.appending(path: "notes.txt"), atomically: true, encoding: .utf8)

        #expect(try await setup.update() == .failed)
        #expect(try setup.git.head(setup.git.clone) == old)
        #expect(setup.installedCommit == old)
        #expect(setup.logText.contains("uncommitted changes"))
    }

    @Test func theUpdaterIsGivenABareEnvironment() throws {
        let launcher = ScriptUpdateLauncher(
            script: URL(filePath: "/x/update.sh"), gitDir: URL(filePath: "/Users/someone/niche/.git"),
            installDir: URL(filePath: "/Users/someone/Applications"), log: URL(filePath: "/tmp/x/update.log"),
            statusFile: URL(filePath: "/tmp/x/update.status"), home: URL(filePath: "/Users/someone"),
            environment: ["SSH_AUTH_SOCK": "/tmp/agent"]
        )
        let env = launcher.environment
        #expect(env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(env["SSH_AUTH_SOCK"] == "/tmp/agent")
        #expect(env["NICHE_GIT_DIR"] == "/Users/someone/niche/.git")
        #expect(env["NICHE_INSTALL_DIR"] == "/Users/someone/Applications")
        #expect(Set(env.keys) == [
            "HOME", "PATH", "SSH_AUTH_SOCK", "NICHE_GIT_DIR", "NICHE_INSTALL_DIR", "NICHE_UPDATE_LOG", "NICHE_UPDATE_STATUS",
        ])
    }
}
