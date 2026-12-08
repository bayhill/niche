import Foundation
import NotchCore
import NotchCoreTesting
import Testing

/// `osascript` is never started: a scripted runner stands in for it.
@Suite struct OsascriptRunnerTests {
    @Test func runsTheSourceWithItsArgumentsAfterTheOptions() async throws {
        let runner = ScriptedCommandRunner { _ in CommandResult(status: 0, stdout: Data("ok\n".utf8)) }
        let scripts = OsascriptRunner(runner: runner)
        #expect(try await scripts.run("return 1").get() == "ok\n")
        #expect(try await scripts.run("on run argv", arguments: ["-x", "y"]).get() == "ok\n")
        #expect(runner.calls.map(\.executable.path) == ["/usr/bin/osascript", "/usr/bin/osascript"])
        #expect(runner.calls.map(\.arguments) == [["-e", "return 1"], ["-e", "on run argv", "--", "-x", "y"]])
    }

    @Test func anErrorOrTheTimeoutIsAFailure() async {
        let failed = OsascriptRunner(runner: ScriptedCommandRunner { _ in CommandResult(status: 1, stderr: Data("execution error (-1743)".utf8)) })
        #expect(await failed.run("x") == .failure(ScriptError("execution error (-1743)")))
        let slow = OsascriptRunner(runner: ScriptedCommandRunner { _ in CommandResult(status: 15, stdout: Data("true".utf8), timedOut: true) })
        #expect(await slow.run("x") == .failure(ScriptError("timed out")))
    }
}
