import Foundation

/// What GitHub's notifications feed said when asked with the ETag it last gave.
public enum FeedAnswer: Sendable, Equatable {
    /// `304 Not Modified`: nothing new, and it cost nothing against the rate limit.
    case unchanged(pollInterval: Duration)
    /// `200` with an ETag: the feed as it is now. New only when the ETag differs from the one asked with.
    case changed(etag: String, pollInterval: Duration)
    /// Anything else: an error, a time-out, no ETag, a token that may not read notifications. The loop carries on at
    /// its own cadence, as if there were no feed.
    case unavailable
}

/// `GET /notifications`, asked with `If-None-Match` so that an unchanged feed is a free `304`. It only says that
/// something happened on GitHub that concerns you (a comment, a review, a request); the query still says what. It does
/// not reliably report check runs on your own pull requests, so it is a trigger beside the usual cadence, never in
/// place of it. Pure.
public enum PullRequestFeed {
    /// One thread is enough: the feed is ordered by last update, so any change moves its first thread or its ETag.
    /// Nothing in the answer's body is ever read.
    static let path = "notifications?per_page=1"
    /// GitHub's `X-Poll-Interval` is honoured, but never asked more often than this.
    static let minimumInterval: Duration = .seconds(60)

    /// The status and headers of an answer, header names in lower case.
    struct Response: Equatable {
        var status: Int
        var headers: [String: String]
    }

    /// `gh api --include --hostname github.com --method GET [-H 'If-None-Match: <etag>'] notifications?per_page=1`.
    /// The ETag is the only argument from the network, and is passed only when it has an ETag's shape (`isETag`), after
    /// `-H` as one argument, so it can never read as a flag or a file.
    static func arguments(etag: String?) -> [String] {
        var arguments = ["api", "--include", "--hostname", "github.com", "--method", "GET"]
        if let etag, isETag(etag) { arguments += ["-H", "If-None-Match: \(etag)"] }
        return arguments + [path]
    }

    /// `"…"` or `W/"…"`, of printable ASCII without spaces or further quotes, at most 200 characters.
    static func isETag(_ text: String) -> Bool {
        let opaque = text.hasPrefix("W/") ? text.dropFirst(2) : Substring(text)
        guard text.count <= 200, opaque.count >= 2, opaque.first == "\"", opaque.last == "\"" else { return false }
        return opaque.dropFirst().dropLast().allSatisfy { character in
            guard let value = character.asciiValue else { return false }
            return value > 32 && value < 127 && character != "\""
        }
    }

    /// Two ETags name the same feed when they match once a weak marker is set aside: GitHub gives `W/"…"` with a
    /// `200` and echoes `"…"` with a `304`.
    static func same(_ a: String, _ b: String) -> Bool { strong(a) == strong(b) }

    private static func strong(_ etag: String) -> String { etag.hasPrefix("W/") ? String(etag.dropFirst(2)) : etag }

    /// Reads what `gh api --include` prints: a status line (`HTTP/2.0 304 Not Modified`), header lines ending in CRLF
    /// or LF, an empty line, then the body, which is not read. gh exits 1 on a `304` and on an error, and prints the
    /// headers either way. `nil` when the output does not start with a status line.
    static func parseIncluded(_ output: Data) -> Response? {
        var lines = output.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).makeIterator()
        guard let first = lines.next().map(line) else { return nil }
        let parts = first.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let status = Int(parts[1]) else { return nil }
        var headers: [String: String] = [:]
        while let next = lines.next().map(line), !next.isEmpty {
            guard let colon = next.firstIndex(of: ":") else { continue }
            let name = next[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = next[next.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return Response(status: status, headers: headers)
    }

    /// What an answer means for the loop.
    static func answer(_ response: Response) -> FeedAnswer {
        let interval = pollInterval(response.headers["x-poll-interval"])
        switch response.status {
        case 304: return .unchanged(pollInterval: interval)
        case 200:
            guard let etag = response.headers["etag"], isETag(etag) else { return .unavailable }
            return .changed(etag: etag, pollInterval: interval)
        default: return .unavailable
        }
    }

    /// `X-Poll-Interval` in seconds, never under `minimumInterval`; the minimum when absent or not a number.
    static func pollInterval(_ header: String?) -> Duration {
        guard let header, let seconds = Int(header), seconds > 0 else { return minimumInterval }
        return max(minimumInterval, .seconds(seconds))
    }

    private static func line(_ bytes: Data) -> String {
        var text = String(decoding: bytes, as: UTF8.self)
        if text.hasSuffix("\r") { text.removeLast() }
        return text
    }
}

/// The loop's use of the feed: when it is asked between queries, and what opening the panel asks for. Pure.
extension PullRequestSchedule {
    /// What the loop does when its wait ends.
    public enum Step: Sendable, Equatable {
        /// The query: the lists, then a lookup of those that left them.
        case full
        /// The notifications feed alone; the query follows only when it changed.
        case feed
    }

    /// Whether the notifications feed is asked between queries. Never while the loop backs off, waits on gh, saves
    /// power or waits out the rate limit, and not while checks run, when the query already comes every minute.
    /// - Parameter anyList: at least one list is turned on.
    public static func usesFeed(
        failures: Int, waitingOnGh: Bool, lowPower: Bool, checksRunning: Bool, rateLimit: RateLimit?, now: Date,
        anyList: Bool
    ) -> Bool {
        guard anyList, failures == 0, !waitingOnGh, !lowPower, !checksRunning else { return false }
        if let rateLimit, rateLimit.remaining < lowBudget, let reset = rateLimit.resetAt, reset > now { return false }
        return true
    }

    /// The next wait and what follows it: the feed when its interval ends before the query is due, else the query.
    /// - Parameters:
    ///   - untilFull: how long until the query is due, by `wait(…)`'s cadence; the safety net, as the feed does not
    ///     report every change.
    ///   - feedInterval: how often the feed may be asked (`X-Poll-Interval`, at least a minute); `nil` when it is not
    ///     asked.
    public static func next(untilFull: Duration, feedInterval: Duration?) -> (wait: Duration, step: Step) {
        if let feedInterval, feedInterval < untilFull { return (feedInterval, .feed) }
        return (max(.zero, untilFull), .full)
    }

    /// The longest an answer may be before opening the panel asks again: an answer older than this is refreshed
    /// when the page or the widget appears.
    static let freshOnOpen: TimeInterval = 30

    /// Whether opening the panel may ask the feed.
    enum FeedOnOpen: Sendable, Equatable {
        /// It may: the loop uses it, there is an ETag to ask with, and its interval has passed since it was last asked.
        case ready
        /// The loop uses it, but asked it less than its interval ago, which GitHub asks not to shorten: nothing
        /// changed then that the loop has not acted on.
        case recentlyAsked
        /// It is not asked now: no ETag yet, GitHub's feed unavailable, or the loop holds it back (`usesFeed`).
        case unavailable
    }

    /// What opening the panel asks for, given how old the last full answer is (`nil` before one):
    /// - nothing within `freshOnOpen` of the last answer or of the last open that asked, while backing off, or while
    ///   the rate limit is low;
    /// - otherwise the query. The feed is not enough here: GitHub notifies no one of their own doings, so a pull
    ///   request you just opened, pushed to or merged never shows in it, and the page would open on the old list;
    /// - in Low Power Mode the query only when the usual cadence's wait has already passed (`overdue`), else the feed
    ///   when it may be asked (free while nothing changed, the query following only when it did), else nothing.
    /// gh missing or signed out is not decided here: opening the panel retries that at once, as it costs nothing on
    /// the network.
    /// - Parameters:
    ///   - sinceAnswer: seconds since the last full answer.
    ///   - sinceOpenCheck: seconds since the last open that asked anything.
    ///   - overdue: the query is due by the usual cadence.
    static func onOpen(
        sinceAnswer: TimeInterval?, sinceOpenCheck: TimeInterval?, failures: Int, lowPower: Bool,
        rateLimit: RateLimit?, now: Date, overdue: Bool, feed: FeedOnOpen
    ) -> Step? {
        if let sinceAnswer, sinceAnswer <= freshOnOpen { return nil }
        if let sinceOpenCheck, sinceOpenCheck <= freshOnOpen { return nil }
        if failures > 0 { return nil }
        if let rateLimit, rateLimit.remaining < lowBudget, let reset = rateLimit.resetAt, reset > now { return nil }
        if sinceAnswer == nil || overdue || !lowPower { return .full }
        return feed == .ready ? .feed : nil
    }
}
