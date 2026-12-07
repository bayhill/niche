import Foundation
import NotchCore
import Testing
@testable import PullRequestsModule

/// The notifications feed: reading what `gh api --include` prints, and when the loop asks it.
@Suite struct FeedTests {
    @Test func readsA200() throws {
        let response = try #require(PullRequestFeed.parseIncluded(Data(Included.ok().utf8)))
        #expect(response.status == 200)
        #expect(response.headers["etag"] == #"W/"0a1b2c3d4e5f""#, "header names in lower case, values without CR")
        #expect(response.headers["x-poll-interval"] == "60")
        #expect(PullRequestFeed.answer(response) == .changed(etag: #"W/"0a1b2c3d4e5f""#, pollInterval: .seconds(60)))
    }

    @Test func readsA304() throws {
        let response = try #require(PullRequestFeed.parseIncluded(Data(Included.notModified().utf8)))
        #expect(response.status == 304)
        #expect(PullRequestFeed.answer(response) == .unchanged(pollInterval: .seconds(60)))
    }

    @Test func anErrorOrNoStatusLineIsUnavailable() throws {
        let refused = try #require(PullRequestFeed.parseIncluded(Data(Included.unauthorized.utf8)))
        #expect(refused.status == 401)
        #expect(PullRequestFeed.answer(refused) == .unavailable)
        #expect(PullRequestFeed.parseIncluded(Data()) == nil)
        #expect(PullRequestFeed.parseIncluded(Data("gh: HTTP 304".utf8)) == nil)
        #expect(PullRequestFeed.parseIncluded(Data(#"{"data":{}}"#.utf8)) == nil)
        // A 200 without an ETag cannot be asked conditionally.
        let bare = PullRequestFeed.Response(status: 200, headers: [:])
        #expect(PullRequestFeed.answer(bare) == .unavailable)
    }

    @Test func readsLineEndingsEitherWay() throws {
        let lf = "HTTP/1.1 304 Not Modified\nETag: \"abc\"\nX-Poll-Interval: 120\n\n"
        let response = try #require(PullRequestFeed.parseIncluded(Data(lf.utf8)))
        #expect(response.headers["etag"] == "\"abc\"")
        #expect(PullRequestFeed.answer(response) == .unchanged(pollInterval: .seconds(120)))
    }

    @Test func pollIntervalHasAFloorOfAMinute() {
        #expect(PullRequestFeed.pollInterval("60") == .seconds(60))
        #expect(PullRequestFeed.pollInterval("300") == .seconds(300))
        #expect(PullRequestFeed.pollInterval("5") == .seconds(60))
        #expect(PullRequestFeed.pollInterval("0") == .seconds(60))
        #expect(PullRequestFeed.pollInterval("soon") == .seconds(60))
        #expect(PullRequestFeed.pollInterval(nil) == .seconds(60))
    }

    @Test func onlyAnETagBecomesAnArgument() {
        #expect(PullRequestFeed.arguments(etag: nil) == ["api", "--include", "--hostname", "github.com", "--method", "GET", "notifications?per_page=1"])
        #expect(PullRequestFeed.arguments(etag: #"W/"abc123""#).suffix(3) == ["-H", #"If-None-Match: W/"abc123""#, "notifications?per_page=1"])
        for bad in ["abc", #""a b""#, "\"a\"\r\nX-Evil: 1", #""a"b""#, "\"" + String(repeating: "a", count: 300) + "\"", "--paginate", "@file", ""] {
            #expect(!PullRequestFeed.isETag(bad), "\(bad)")
            #expect(!PullRequestFeed.arguments(etag: bad).contains("-H"))
        }
        #expect(PullRequestFeed.same(#"W/"abc""#, #""abc""#))
        #expect(!PullRequestFeed.same(#"W/"abc""#, #""abd""#))
    }

    @Test func theFeedFillsTheWaitUntilTheQueryIsDue() {
        #expect(PullRequestSchedule.next(untilFull: .seconds(300), feedInterval: .seconds(60)) == (.seconds(60), .feed))
        #expect(PullRequestSchedule.next(untilFull: .seconds(45), feedInterval: .seconds(60)) == (.seconds(45), .full))
        #expect(PullRequestSchedule.next(untilFull: .seconds(60), feedInterval: .seconds(60)) == (.seconds(60), .full))
        #expect(PullRequestSchedule.next(untilFull: .seconds(300), feedInterval: nil) == (.seconds(300), .full))
    }

    /// Opening the panel: nothing within 30 s, while backing off or short of budget; else the query, as the feed misses
    /// your own pull requests. Only Low Power Mode leans on the feed until the cadence is due.
    @Test func openingThePanelAsksAsLittleAsItCan() {
        let now = Date(timeIntervalSince1970: 1_772_359_200)
        func open(
            answer: TimeInterval? = 40, check: TimeInterval? = nil, failures: Int = 0, lowPower: Bool = false,
            rateLimit: RateLimit? = nil, overdue: Bool = false, feed: PullRequestSchedule.FeedOnOpen = .ready
        ) -> PullRequestSchedule.Step? {
            PullRequestSchedule.onOpen(
                sinceAnswer: answer, sinceOpenCheck: check, failures: failures, lowPower: lowPower, rateLimit: rateLimit,
                now: now, overdue: overdue, feed: feed
            )
        }
        #expect(open() == .full, "the feed never shows a pull request you opened yourself")
        #expect(open(answer: 30) == nil, "fresh")
        #expect(open(check: 10) == nil, "opened again within 30 s")
        #expect(open(check: 31) == .full)
        #expect(open(failures: 1) == nil, "backing off")
        #expect(open(rateLimit: RateLimit(remaining: 10, resetAt: now.addingTimeInterval(600))) == nil)
        #expect(open(overdue: true) == .full)
        #expect(open(answer: nil) == .full, "no answer yet")
        #expect(open(feed: .recentlyAsked) == .full)
        #expect(open(feed: .unavailable) == .full)
        #expect(open(lowPower: true) == .feed, "Low Power Mode asks only the free feed")
        #expect(open(lowPower: true, feed: .recentlyAsked) == nil)
        #expect(open(lowPower: true, feed: .unavailable) == nil, "Low Power Mode keeps to the cadence")
        #expect(open(lowPower: true, overdue: true, feed: .unavailable) == .full)
    }

    @Test func theFeedWaitsWhenTheLoopHoldsBack() {
        let now = Date(timeIntervalSince1970: 1_772_359_200)
        func uses(
            failures: Int = 0, waitingOnGh: Bool = false, lowPower: Bool = false, checksRunning: Bool = false,
            rateLimit: RateLimit? = nil, anyList: Bool = true
        ) -> Bool {
            PullRequestSchedule.usesFeed(
                failures: failures, waitingOnGh: waitingOnGh, lowPower: lowPower, checksRunning: checksRunning,
                rateLimit: rateLimit, now: now, anyList: anyList
            )
        }
        #expect(uses())
        #expect(!uses(failures: 1))
        #expect(!uses(waitingOnGh: true))
        #expect(!uses(lowPower: true))
        #expect(!uses(checksRunning: true), "the query already comes every minute")
        #expect(!uses(rateLimit: RateLimit(remaining: 10, resetAt: now.addingTimeInterval(600))))
        #expect(uses(rateLimit: RateLimit(remaining: 10, resetAt: now.addingTimeInterval(-1))))
        #expect(!uses(anyList: false))
    }
}

/// What `gh api --include notifications?per_page=1` printed on 2026-12-07, header for header, with the ETag, ids, dates
/// and body invented. As observed: the status line ends in LF and every header line in CRLF; a `304` is exit status 1
/// with `gh: HTTP 304` on stderr, its headers still on stdout and no body; the `200` gave a weak ETag (`W/"…"`) and the
/// `304` echoed it without `W/`; GitHub wrote `Etag`, not `ETag`.
enum Included {
    static func ok(etag: String = #"W/"0a1b2c3d4e5f""#, pollInterval: Int = 60) -> String {
        "HTTP/2.0 200 OK\n" + headers([
            "Access-Control-Allow-Origin: *",
            "Cache-Control: private, max-age=60, s-maxage=60",
            "Content-Type: application/json; charset=utf-8",
            "Date: Mon, 07 Dec 2026 19:15:42 GMT",
            "Etag: \(etag)",
            "Last-Modified: Mon, 07 Dec 2026 18:44:13 GMT",
            "X-Github-Media-Type: github.v3; format=json",
            "X-Oauth-Scopes: gist, read:org, repo",
            "X-Poll-Interval: \(pollInterval)",
            "X-Ratelimit-Limit: 5000",
            "X-Ratelimit-Remaining: 4999",
            "X-Ratelimit-Resource: core",
        ]) + #"[{"id":"1000000001","unread":true,"reason":"ci_activity","subject":{"title":"Invented","url":null,"type":"CheckSuite"}}]"#
    }

    static func notModified(etag: String = #""0a1b2c3d4e5f""#, pollInterval: Int = 60) -> String {
        "HTTP/2.0 304 Not Modified\n" + headers([
            "Access-Control-Allow-Origin: *",
            "Cache-Control: private, max-age=60, s-maxage=60",
            "Date: Mon, 07 Dec 2026 19:15:46 GMT",
            "Etag: \(etag)",
            "Last-Modified: Mon, 07 Dec 2026 18:44:13 GMT",
            "X-Poll-Interval: \(pollInterval)",
            "X-Ratelimit-Remaining: 4999",
        ])
    }

    /// As gh printed it for a refused token (`GH_TOKEN` set to an invented value), exit status 1.
    static let unauthorized = "HTTP/2.0 401 Unauthorized\n" + headers([
        "Content-Type: application/json; charset=utf-8",
        "X-Github-Media-Type: github.v3; format=json",
    ]) + "{\n  \"message\": \"Bad credentials\",\n  \"documentation_url\": \"https://docs.github.com/rest\",\n  \"status\": \"401\"\n}"

    private static func headers(_ lines: [String]) -> String { lines.map { $0 + "\r\n" }.joined() + "\r\n" }
}
