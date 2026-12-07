import Foundation

/// What every feature that reads GitHub through the user's own GitHub CLI shares: where gh is, how it is run, and
/// what is never handed to it. Nothing here installs gh, signs in or asks for a token. Each feature adds its own
/// arguments and reading of the answer.
public enum GitHubCLI {
    /// Where Homebrew (Apple silicon, Intel) and a system install put gh. Nothing is looked up on `PATH`.
    public static let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
    /// What "Copy Command" copies while gh is missing.
    public static let installCommand = "brew install gh"
    public static let timeout: Duration = .seconds(20)
    /// gh's exit code for "authentication required".
    public static let signedOutStatus: Int32 = 4

    /// The first candidate that exists and is executable.
    public static func locate(isExecutable: (String) -> Bool) -> URL? {
        candidates.first(where: isExecutable).map { URL(filePath: $0) }
    }

    /// Variables never handed to gh. An enterprise token would go to whichever enterprise host a repository names,
    /// and `GH_HOST` would pick a host without the user choosing it.
    public static let withheldVariables = ["GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN", "GH_HOST"]

    /// The app's environment without `withheldVariables`, with gh told never to prompt, colour or check for updates.
    public static func environment(base: [String: String]) -> [String: String] {
        var environment = base
        for name in withheldVariables { environment[name] = nil }
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        return environment
    }
}

/// GitHub's dates.
public enum GitHubDate {
    /// ISO 8601, with or without fractional seconds. GitHub's "zero" date (year 1) reads as unknown.
    public static func parse(_ text: String) -> Date? {
        let date = (try? Date(text, strategy: .iso8601))
            ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        guard let date, date > Date(timeIntervalSince1970: 0) else { return nil }
        return date
    }
}
