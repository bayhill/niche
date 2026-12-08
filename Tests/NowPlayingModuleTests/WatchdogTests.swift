import Foundation
@testable import NowPlayingModule
import Testing

/// `Support/adapter-watchdog.pl` with real processes. A stand-in shell script that records its pid and then sleeps
/// plays the adapter, so nothing here touches MediaRemote.
@MainActor
@Suite struct AdapterWatchdogTests {
    static let watchdog = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Support/adapter-watchdog.pl")
    static let perl = URL(filePath: "/usr/bin/perl")

    @Test func streamRunsUnderTheWatchdogWhenThereIsOne() {
        let script = URL(filePath: "/a/mediaremote-adapter.pl"), framework = URL(filePath: "/a/MediaRemoteAdapter.framework")
        let direct = AdapterLocations(script: script, framework: framework)
        #expect(direct.streamArguments(["--micros"]) == [script.path, framework.path, "stream", "--micros"])
        let guarded = AdapterLocations(script: script, framework: framework, watchdog: Self.watchdog)
        #expect(guarded.streamArguments(["--micros"]) == [Self.watchdog.path, Self.perl.path, script.path, framework.path, "stream", "--micros"])
    }

    /// The self-test result is cached per identity, so a changed watchdog has to count as a new adapter build.
    @Test func identityChangesWithTheWatchdog() throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let framework = dir.appending(path: "MediaRemoteAdapter.framework", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        let script = dir.appending(path: "mediaremote-adapter.pl"), watchdog = dir.appending(path: "adapter-watchdog.pl")
        try Data("binary".utf8).write(to: framework.appending(path: "MediaRemoteAdapter"))
        try Data("script".utf8).write(to: script)
        try Data("watchdog".utf8).write(to: watchdog)
        // Fresh URLs for each reading: a URL keeps the resource values it has read.
        func identity(withWatchdog: Bool = true) -> String {
            AdapterLocations(
                script: URL(filePath: script.path), framework: URL(filePath: framework.path, directoryHint: .isDirectory),
                watchdog: withWatchdog ? URL(filePath: watchdog.path) : nil
            ).identity
        }

        let before = identity()
        #expect(before != identity(withWatchdog: false))
        try Data("a changed watchdog".utf8).write(to: watchdog)
        #expect(identity() != before)
    }

    /// The case from issue #18: Niche is killed (or crashes) and nothing tells the adapter. The watchdog must end it.
    @Test func childEndsWhenTheParentIsKilled() async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pids = dir.appending(path: "pid")
        // A throwaway parent, standing in for Niche, that starts the watchdog and waits.
        let parent = Process()
        parent.executableURL = URL(filePath: "/bin/sh")
        parent.arguments = [
            "-c", "\"$0\" \"$1\" /bin/sh -c \"$2\" & wait", Self.perl.path, Self.watchdog.path, Self.standIn(recordingTo: pids),
        ]
        parent.standardInput = FileHandle.nullDevice
        parent.standardOutput = FileHandle.nullDevice
        parent.standardError = FileHandle.nullDevice
        try parent.run()
        defer { if parent.isRunning { kill(parent.processIdentifier, SIGKILL) } }

        #expect(await eventually { Self.recordedPID(pids) != nil })
        let child = try #require(Self.recordedPID(pids))
        defer { kill(child, SIGKILL) }
        #expect(Self.alive(child))

        kill(parent.processIdentifier, SIGKILL)
        // The watchdog looks once a second; the default timeout leaves room for a busy CI runner.
        #expect(await eventually { !Self.alive(child) })
    }

    /// Niche's own stop: TERM to the watchdog ends the child, and the watchdog ends as the child did.
    @Test func terminateEndsTheChildAndOutputPassesThrough() async throws {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pids = dir.appending(path: "pid")
        let process = try FoundationProcessLauncher().launch(
            Self.perl, arguments: [Self.watchdog.path, "/bin/sh", "-c", "echo ready; " + Self.standIn(recordingTo: pids)]
        )
        var output = process.output.makeAsyncIterator()
        #expect(await output.next().map { String(decoding: $0, as: UTF8.self) } == "ready\n")
        #expect(await eventually { Self.recordedPID(pids) != nil })
        let child = try #require(Self.recordedPID(pids))
        defer { kill(child, SIGKILL) }

        process.terminate()
        #expect(await process.waitForExit() == SIGTERM)
        #expect(await output.next() == nil)
        #expect(await eventually { !Self.alive(child) })
    }

    @Test func exitStatusPassesThrough() async throws {
        let process = try FoundationProcessLauncher().launch(Self.perl, arguments: [Self.watchdog.path, "/bin/sh", "-c", "exit 3"])
        #expect(await process.waitForExit() == 3)
    }

    private static func standIn(recordingTo file: URL) -> String { "echo $$ > '\(file.path)'; exec /bin/sleep 300" }

    private static func recordedPID(_ file: URL) -> pid_t? {
        (try? String(contentsOf: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private static func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    private static func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "np-watchdog-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
