import Foundation

/// What went wrong running a script: AppleScript's error text, or "timed out".
public struct ScriptError: Error, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// Runs AppleScript source and returns stdout, or the error text. Injected so tests never send Apple events.
public protocol ScriptRunning: Sendable {
    /// - Parameter arguments: handed to the script's `on run argv`, never put into its text.
    func run(_ source: String, arguments: [String]) async -> Result<String, ScriptError>
}

public extension ScriptRunning {
    func run(_ source: String) async -> Result<String, ScriptError> { await run(source, arguments: []) }
}

/// `osascript` as a child process: off the main thread, stopped after a hard timeout however many Apple events the
/// script sends, and the Automation prompt is attributed to Niche (the responsible process). `NSAppleScript` is
/// for the main thread only, and a script there would hold the UI while the other app answers.
public struct OsascriptRunner: ScriptRunning {
    private let runner: any CommandRunning
    private let timeout: Duration

    public init(runner: any CommandRunning = ProcessCommandRunner(), timeout: Duration = .seconds(4)) {
        self.runner = runner; self.timeout = timeout
    }

    public func run(_ source: String, arguments: [String]) async -> Result<String, ScriptError> {
        // "--" ends osascript's options, so an argument is never read as one.
        let result = await runner.run(
            URL(filePath: "/usr/bin/osascript"), arguments: ["-e", source] + (arguments.isEmpty ? [] : ["--"] + arguments),
            timeout: timeout
        )
        if result.succeeded { return .success(result.text) }
        return .failure(ScriptError(result.timedOut ? "timed out" : String(decoding: result.stderr, as: UTF8.self)))
    }
}
