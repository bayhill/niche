import Foundation
import NotchCore
import NotchCoreTesting
import Synchronization
import Testing
@testable import PhonesModule

// Fakes for the module's seams: commands, Metro, the process table and the clock. Nothing here runs a tool, reads a
// real process, or touches a file outside the test's temporary folder.

/// A clock the test sets and moves.
final class PhonesTestClock: Sendable {
    private let state: Mutex<Date>
    init(_ date: Date = Date(timeIntervalSince1970: 1_764_763_200)) { state = Mutex(date) }
    var now: Date { state.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { state.withLock { $0 = $0.addingTimeInterval(seconds) } }
    var function: @Sendable () -> Date { { [self] in now } }
}

/// Answers each command by the longest scripted prefix of `"<tool name> <arguments…>"`; anything unscripted
/// succeeds with no output.
final class Tools: Sendable {
    private final class Table: Sendable {
        let answers = Mutex<[String: CommandResult]>([:])
    }

    private let table: Table
    let runner: ScriptedCommandRunner

    /// The login shell answers with `/fake/bin` on PATH, after some noise from a .zshrc.
    init(path: String = "/fake/bin:/usr/bin") {
        let table = Table()
        self.table = table
        runner = ScriptedCommandRunner { call in
            let line = Tools.line(call)
            return table.answers.withLock { answers in
                answers.keys.filter { line.hasPrefix($0) }.max { $0.count < $1.count }.flatMap { answers[$0] }
            } ?? CommandResult(status: 0)
        }
        answer("zsh -lic", "Last login: today\n__NICHE__\(path)\n__NICHE__\n")
    }

    func answer(_ prefix: String, _ result: CommandResult) {
        table.answers.withLock { $0[prefix] = result }
    }

    func answer(_ prefix: String, _ stdout: String) {
        answer(prefix, CommandResult(status: 0, stdout: Data(stdout.utf8)))
    }

    func fail(_ prefix: String, stderr: String = "", status: Int32 = 1) {
        answer(prefix, CommandResult(status: status, stderr: Data(stderr.utf8)))
    }

    var calls: [ScriptedCommandRunner.Call] { runner.calls }
    var lines: [String] { calls.map(Tools.line) }
    func lines(_ prefix: String) -> [String] { lines.filter { $0.hasPrefix(prefix) } }

    static func line(_ call: ScriptedCommandRunner.Call) -> String {
        ([call.executable.lastPathComponent] + call.arguments).joined(separator: " ")
    }
}

/// Serves each port's `/json/list`; a port with no body does not answer.
final class FakeMetro: MetroReading {
    private let bodies = Mutex<[Int: Data]>([:])
    init(_ bodies: [Int: String] = [:]) { self.bodies.withLock { $0 = bodies.mapValues { Data($0.utf8) } } }
    func list(port: Int) async -> Data? { bodies.withLock { $0[port] } }
    /// Changes what a port answers; `nil` stops it answering.
    func set(_ port: Int, _ body: String?) { bodies.withLock { $0[port] = body.map { Data($0.utf8) } } }

    private let listening = Mutex<(asked: [Int], heard: [Int: AsyncStream<HeardBuild>.Continuation])>(([], [:]))
    /// Each port whose builds were listened to, in order, once per listener.
    var buildsAsked: [Int] { listening.withLock { $0.asked } }
    func builds(port: Int) -> AsyncStream<HeardBuild> {
        AsyncStream { continuation in
            listening.withLock { $0.asked.append(port); $0.heard[port] = continuation }
        }
    }
    /// A build for `platform` heard on `port`, by its latest listener, started at `startedAt` where given.
    func build(_ platform: String, on port: Int, startedAt: Date? = nil, entryFile: String? = nil) {
        _ = listening.withLock { $0.heard[port] }?.yield(HeardBuild(platform: platform, startedAt: startedAt, entryFile: entryFile))
    }
    /// The server's `/events` stream ends, as when the Mac sleeps.
    func endBuilds(on port: Int) { listening.withLock { $0.heard[port] }?.finish() }
}

/// Every wait the module's loops asked for, in order; each then sleeps for an hour, so a loop runs once per start.
/// With `wakes` and a clock, the first `wakes` waits instead move the clock on by what they asked for and return.
final class SleepLog: Sendable {
    private let state = Mutex<(durations: [Duration], wakes: Int)>(([], 0))
    private let clock: PhonesTestClock?

    init(wakes: Int = 0, clock: PhonesTestClock? = nil) {
        state.withLock { $0.wakes = wakes }
        self.clock = clock
    }

    var durations: [Duration] { state.withLock { $0.durations } }
    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            let wakes = state.withLock { state in
                state.durations.append(duration)
                defer { state.wakes -= 1 }
                return state.wakes > 0 && clock != nil
            }
            if wakes, let clock {
                clock.advance(Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
                return
            }
            try await Task.sleep(for: .seconds(3600))
        }
    }
}

/// `Tools`, except that the commands starting with `prefix` wait until `open()`.
final class GatedRunner: CommandRunning {
    private struct Gate {
        var isOpen = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let inner: Tools
    private let prefix: String
    private let gate = Mutex(Gate())

    init(_ inner: Tools, holding prefix: String) { self.inner = inner; self.prefix = prefix }

    /// How many commands are waiting.
    var held: Int { gate.withLock { $0.waiting.count } }

    func open() {
        let waiting = gate.withLock { gate in
            gate.isOpen = true
            defer { gate.waiting = [] }
            return gate.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    /// Holds the commands again from now on, until the next `open()`.
    func close() { gate.withLock { $0.isOpen = false } }

    func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
        let line = ([executable.lastPathComponent] + arguments).joined(separator: " ")
        if line.hasPrefix(prefix) {
            await withCheckedContinuation { continuation in
                let isOpen = gate.withLock { gate in
                    if !gate.isOpen { gate.waiting.append(continuation) }
                    return gate.isOpen
                }
                if isOpen { continuation.resume() }
            }
        }
        return await inner.runner.run(executable, arguments: arguments, environment: environment, timeout: timeout)
    }
}

/// A process table from `ps -A -o pid=,ppid=,comm=` text, with working directories and the pids that are alive.
struct FakeProcesses: ProcessTableReading {
    var parents: [Int32: Int32] = [:]
    var folders: [Int32: String] = [:]
    var alive: Set<Int32> = []

    init(ps: String = "", folders: [Int32: String] = [:], alive: Set<Int32>? = nil) {
        for line in ps.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
            parents[pid] = ppid
        }
        self.folders = folders
        self.alive = alive ?? Set(parents.keys)
    }

    func parent(of pid: Int32) -> Int32? { parents[pid].flatMap { $0 > 0 ? $0 : nil } }
    func workingDirectory(of pid: Int32) -> String? { folders[pid] }
    func isAlive(_ pid: Int32) -> Bool { alive.contains(pid) }
}

/// One module on fakes, rooted in the environment's temporary folder.
@MainActor
struct Rig {
    let env: TestEnvironment
    let tools: Tools
    let metro: FakeMetro
    let clock: PhonesTestClock
    let module: PhonesModule

    init(
        tools: Tools = Tools(), metro: FakeMetro = FakeMetro(), processes: FakeProcesses = FakeProcesses(alive: [7367, 39236]),
        clock: PhonesTestClock = PhonesTestClock(), rules: PhonesRules = .standard, runner: (any CommandRunning)? = nil,
        sleeps: SleepLog = SleepLog(), readProject: @escaping @Sendable (String) -> String? = { _ in nil },
        pluginInstaller: (any HookInstalling)? = nil
    ) throws {
        env = try TestEnvironment()
        self.tools = tools; self.metro = metro; self.clock = clock
        module = PhonesModule(
            runner: runner ?? tools.runner, now: clock.function,
            sleep: sleeps.sleep,
            directories: env.directories, metro: metro, processes: processes, rules: rules,
            isExecutable: { $0.hasPrefix("/fake/bin/") || $0.hasPrefix("/fake/sdk/") },
            environment: ["PATH": "/usr/bin", "HOME": "/fake/home"], ownPID: 4242,
            readProject: readProject, pluginInstaller: pluginInstaller
        )
    }

    var paths: BuildWatchPaths { BuildWatchPaths(directories: env.directories) }

    /// Writes a session file as the plugin would.
    func write(_ session: SessionFile) throws {
        try FileManager.default.createDirectory(at: paths.sessions, withIntermediateDirectories: true)
        try BuildWatchJSON.encode(session).write(to: paths.session(session.sessionID))
    }

    func cleanUp() {
        module.stop()
        env.cleanUp()
    }
}

/// The listeners lsof is asked for.
let listenLsof = "lsof -nP -iTCP:8081-8099 -sTCP:LISTEN"
/// The connections lsof is asked for, to tell a live connection from a dead one.
let establishedLsof = "lsof -nP -iTCP:8081-8099 -sTCP:ESTABLISHED"

/// Milliseconds since 1970, as the plugin writes them.
func ms(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1000).rounded(.down) }

func posixMode(_ url: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
}

/// Waits for `condition`. The timeout is only a safety net: under a loaded, parallel suite 10 s was reached by tests
/// that pass.
@MainActor
func waitFor(_ condition: () -> Bool, timeout: Duration = .seconds(60)) async {
    let clock = ContinuousClock(), end = clock.now + timeout
    while !condition(), clock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
}
