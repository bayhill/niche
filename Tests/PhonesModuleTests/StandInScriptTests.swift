import Foundation
import NotchCore
import NotchCoreTesting
import Testing

// The build-watch plugin's ipconfig stand-in (Tools/build-watch/hooks/register.tsx, IPCONFIG_SHIM) is a shell script
// the plugin's own tests cannot run: they have no processes. It is run here, by the real shell, from the plugin's
// source in this checkout. Read-only: it asks scutil for the Mac's name and ipconfig for its interfaces.

@Suite("build-watch: the ipconfig stand-in")
@MainActor
struct StandInScriptTests {
    /// The script's text, between the template literal's backticks.
    private func script() throws -> String {
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Tools/build-watch/hooks/register.tsx")
        let text = try String(contentsOf: source, encoding: .utf8)
        let start = try #require(text.range(of: "export const IPCONFIG_SHIM = `"))
        let end = try #require(text.range(of: "\n`\n", range: start.upperBound..<text.endIndex))
        return String(text[start.upperBound..<end.lowerBound]) + "\n"
    }

    private func run(_ script: URL, _ arguments: [String]) async -> CommandResult {
        await ProcessCommandRunner().run(script, arguments: arguments, environment: ["PATH": "/nonexistent"], timeout: .seconds(10))
    }

    @Test func itAnswersTheMacsLocalNameAndPassesTheRestOn() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let file = env.root.appending(path: "ipconfig")
        try Data(script().utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)

        // With no PATH at all, so every tool it runs must be named by its full path.
        let name = await ProcessCommandRunner().run(URL(filePath: "/usr/sbin/scutil"), arguments: ["--get", "LocalHostName"], timeout: .seconds(10))
        let answer = await run(file, ["getifaddr", "en0"])
        if name.succeeded, !name.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            #expect(answer.succeeded)
            #expect(answer.text == "\(name.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).local\n")
        }
        // Anything else is the real ipconfig's, its status included.
        let real = await ProcessCommandRunner().run(URL(filePath: "/usr/sbin/ipconfig"), arguments: ["getiflist"], timeout: .seconds(10))
        let passed = await run(file, ["getiflist"])
        #expect(passed.status == real.status && passed.text == real.text)
    }
}
