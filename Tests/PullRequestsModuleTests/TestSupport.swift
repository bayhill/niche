import Foundation
import NotchCore
import NotchCoreTesting
import Synchronization
import Testing
@testable import PullRequestsModule

/// Answers gh's two queries from what the test set: the list, and the lookup of those that left it; and the
/// notifications feed, which fails unless a test sets it, so the loop keeps to its cadence.
final class FakeGitHub: Sendable {
    private struct Answers {
        var list = CommandResult(status: 0, stdout: Data(GraphQL.list(viewer: "you", authored: [], toReview: []).utf8))
        var lookup = CommandResult(status: 0, stdout: Data(#"{"data":{"nodes":[]}}"#.utf8))
        var feed = CommandResult(status: 1, stderr: Data("gh: HTTP 500".utf8))
    }

    private final class Box: Sendable {
        let state = Mutex(Answers())
    }

    private let answers = Box()
    let runner: ScriptedCommandRunner

    init() {
        let answers = answers
        runner = ScriptedCommandRunner { call in
            answers.state.withLock {
                FakeGitHub.isFeed(call.arguments) ? $0.feed : FakeGitHub.isLookup(call.arguments) ? $0.lookup : $0.list
            }
        }
    }

    func list(_ result: CommandResult) { answers.state.withLock { $0.list = result } }
    func lookup(_ result: CommandResult) { answers.state.withLock { $0.lookup = result } }
    func feed(_ result: CommandResult) { answers.state.withLock { $0.feed = result } }

    /// The feed answers `200` with this ETag.
    func feed(etag: String, pollInterval: Int = 60) { feed(CommandResult(status: 0, stdout: Data(Included.ok(etag: etag, pollInterval: pollInterval).utf8))) }
    /// The feed answers `304`.
    func feedUnchanged(pollInterval: Int = 60) {
        feed(CommandResult(status: 1, stdout: Data(Included.notModified(pollInterval: pollInterval).utf8), stderr: Data("gh: HTTP 304".utf8)))
    }

    /// The list answers with these pull requests.
    func list(viewer: String = "you", authored: [PRJSON]? = [], toReview: [PRJSON]? = [], merged: [(number: Int, at: String)] = []) {
        list(CommandResult(status: 0, stdout: Data(GraphQL.list(viewer: viewer, authored: authored, toReview: toReview, merged: merged).utf8)))
    }

    var calls: [ScriptedCommandRunner.Call] { runner.calls }
    var listCalls: [ScriptedCommandRunner.Call] { calls.filter { !Self.isLookup($0.arguments) && !Self.isFeed($0.arguments) } }
    var lookupCalls: [ScriptedCommandRunner.Call] { calls.filter { Self.isLookup($0.arguments) } }
    var feedCalls: [ScriptedCommandRunner.Call] { calls.filter { Self.isFeed($0.arguments) } }

    static func isLookup(_ arguments: [String]) -> Bool { arguments.contains { $0.hasPrefix("ids[]=") } }
    static func isFeed(_ arguments: [String]) -> Bool { arguments.contains("--include") }
}

/// Holds every command at the door while closed, as an answer still on its way.
final class Gate: Sendable {
    private struct State {
        var closed = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// Commands held now.
    var waiting: Int { state.withLock { $0.waiting.count } }

    func close() { state.withLock { $0.closed = true } }

    /// Lets the commands held now through, and keeps holding those after them.
    func release() {
        let held = state.withLock { s in
            defer { s.waiting = [] }
            return s.waiting
        }
        held.forEach { $0.resume() }
    }

    /// Lets every held command through, and those after it.
    func open() {
        let held = state.withLock { s in
            s.closed = false
            defer { s.waiting = [] }
            return s.waiting
        }
        held.forEach { $0.resume() }
    }

    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let through = state.withLock { s -> Bool in
                guard s.closed else { return true }
                s.waiting.append(continuation)
                return false
            }
            if through { continuation.resume() }
        }
    }
}

/// A runner whose commands wait at a gate before the scripted answer.
struct GatedRunner: CommandRunning {
    let gate: Gate
    let inner: ScriptedCommandRunner

    func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
        await gate.pass()
        return await inner.run(executable, arguments: arguments, environment: environment, timeout: timeout)
    }
}

/// A pull request value for the pure tests, with invented defaults: yours, open, checks passing, waiting for review.
func makePR(
    _ number: Int = 1, title: String = "Tidy the build script", author: String = "you", checks: ChecksState = .passed, review: ReviewState = .required,
    mergeable: Mergeable = .mergeable, isDraft: Bool = false, isBehind: Bool = false, isBlocked: Bool = false, head: String = "c0ffee",
    pending: Int = 0, team: Bool = false, unreviewed: Bool = false,
    comments: [PullRequestComment] = [], updated: TimeInterval = 0
) -> PullRequest {
    PullRequest(
        id: "PR_\(number)", number: number, title: title, url: URL(string: "https://github.com/acme/widget/pull/\(number)"),
        repository: "acme/widget", author: author, isDraft: isDraft,
        updatedAt: Date(timeIntervalSince1970: 1_772_359_200 + updated), headCommit: head, checks: checks, review: review,
        mergeable: mergeable, isBehind: isBehind, isBlocked: isBlocked, pendingReviewRequests: pending, isTeamReviewRequest: team,
        isUnreviewed: unreviewed, comments: comments
    )
}

/// A comment at `minute` past the reference time.
/// - Parameter review: a submitted review rather than a plain comment; a verdict is always one.
func comment(_ id: String, by author: String, minute: Double, bot: Bool = false, verdict: Bool = false, review: Bool = false) -> PullRequestComment {
    PullRequestComment(
        id: id, at: Date(timeIntervalSince1970: 1_772_359_200 + minute * 60), author: author, isBot: bot,
        isVerdict: verdict, isReview: verdict || review
    )
}

/// A snapshot of yours and To review, as the tracker reads it.
func snapshot(viewer: String = "you", authored: [PullRequest]? = [], toReview: [PullRequest]? = []) -> PullRequestSnapshot {
    PullRequestSnapshot(viewer: viewer, authored: authored.map { PullRequestPage($0) }, toReview: toReview.map { PullRequestPage($0) })
}
