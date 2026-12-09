import Foundation
import GitHubSupport
import NotchCore

/// Asks GitHub for the pull requests. A protocol so the module can be tested without a process, and so another
/// sign-in could replace `gh` one day without the module changing.
public protocol PullRequestFetching: Sendable {
    /// The open pull requests in the lists asked for; a list not asked for is `nil` in the snapshot. With yours, those
    /// of yours merged since `mergedSince`.
    func list(authored: Bool, toReview: Bool, mergedSince: Date) async -> Result<PullRequestSnapshot, FetchProblem>
    /// What became of pull requests that left the lists.
    func lookUp(_ ids: [String]) async -> Result<[LeftPullRequest], FetchProblem>
    /// GitHub's notifications feed, asked with the ETag it last gave (`PullRequestFeed`): whether anything happened.
    func notifications(etag: String?) async -> FeedAnswer
}

/// How the module talks to the user's own GitHub CLI: `gh api graphql`, on github.com only. It never installs gh,
/// never signs in, never asks for a token and never reads one. Every argument is a constant from here, apart from
/// the node ids of the lookup, which are checked to be ids first.
enum PullRequestsCLI {
    /// What "Copy Command" copies while gh is signed out.
    static let signInCommand = "gh auth login"
    /// The two searches. `review-requested` includes requests to a team you are in; the rows' `reviewRequests` tell
    /// the two apart (`PullRequestDecoder.isTeamRequestOnly`). Newest change first, so a list cut at 30 keeps the
    /// same 30 from one round to the next rather than whatever order search's relevance gives that round.
    static let authoredSearch = "is:pr is:open author:@me archived:false sort:updated-desc"
    static let toReviewSearch = "is:pr is:open review-requested:@me archived:false sort:updated-desc"

    /// Yours merged since `since`, a day ago, so Recently merged is whole after a relaunch and not only what was seen
    /// to merge while Niche ran. The date is the only part not constant: the clock's, in ISO 8601.
    static func mergedSearch(since: Date) -> String {
        "is:pr author:@me is:merged merged:>=\(since.formatted(.iso8601))"
    }

    /// Both lists and yours merged in the last day in one request: about 3 points of the 5,000 an hour. A list whose
    /// switch is off is not asked for; the merged search goes with yours, and asks only what a quiet row shows. Each
    /// review's `commit` tells changes pushed since it (`PullRequestStatus.followUp`) at no extra cost; its
    /// `onBehalfOf`, which would tell a team's re-request, tripled the cost (3 points to 9) and is not asked. The
    /// timeline's `filteredCount`, which tells whether any review was given (`PullRequestDecoder.isUnreviewed`), is a
    /// field on what is already asked and costs nothing; a `reviews` connection of its own would have cost a point more
    /// (3 to 4) and is not asked. Reviewers are read by login and type only, never by name.
    static let listQuery = """
        query($authored: String!, $toReview: String!, $merged: String!, $withAuthored: Boolean!, $withToReview: Boolean!) {
          viewer { login }
          rateLimit { remaining resetAt }
          authored: search(query: $authored, type: ISSUE, first: 30) @include(if: $withAuthored) { issueCount nodes { ...Row } }
          toReview: search(query: $toReview, type: ISSUE, first: 30) @include(if: $withToReview) { issueCount nodes { ...Row } }
          merged: search(query: $merged, type: ISSUE, first: 30) @include(if: $withAuthored) { nodes { ...Merged } }
        }
        fragment Merged on PullRequest {
          id number title url isDraft updatedAt mergedAt
          author { login }
          repository { nameWithOwner }
        }
        fragment Row on PullRequest {
          id number title url isDraft updatedAt
          author { login }
          repository { nameWithOwner }
          headRefOid
          reviewDecision mergeable mergeStateStatus
          reviewRequests(first: 10) { totalCount nodes { requestedReviewer { __typename ... on User { login } } } }
          latestOpinionatedReviews(first: 10) { nodes { state author { login } commit { oid } } }
          commits(last: 1) { nodes { commit { committedDate statusCheckRollup { state contexts(first: 1) {
            checkRunCountsByState { state count } statusContextCountsByState { state count }
          } } } } }
          timelineItems(last: 10, itemTypes: [ISSUE_COMMENT, PULL_REQUEST_REVIEW]) { filteredCount nodes {
            __typename
            ... on IssueComment { id createdAt author { __typename login } }
            ... on PullRequestReview { id state submittedAt author { __typename login } }
          } }
        }
        """

    /// What became of pull requests that left the lists, and who merged or closed them: about 1 point.
    static let lookupQuery = """
        query($ids: [ID!]!) {
          nodes(ids: $ids) {
            ... on PullRequest {
              id state mergedAt
              mergedBy { login }
              timelineItems(last: 1, itemTypes: [CLOSED_EVENT]) { nodes { ... on ClosedEvent { actor { login } } } }
            }
          }
        }
        """

    /// `gh api graphql --hostname github.com -f query=… -f authored=… -f toReview=… -f merged=… -F withAuthored=…
    /// -F withToReview=…`. `-F` only for the two booleans, which are constants: it would read a value starting with `@`
    /// as a file.
    /// - Parameter mergedSince: the start of the merged search, a day before now.
    static func listArguments(authored: Bool, toReview: Bool, mergedSince: Date) -> [String] {
        let variables = listVariables(authored: authored, toReview: toReview, mergedSince: mergedSince)
        return ["api", "graphql", "--hostname", "github.com", "-f", "query=\(listQuery)"]
            + variables.strings.flatMap { ["-f", "\($0.name)=\($0.value)"] }
            + variables.booleans.flatMap { ["-F", "\($0.name)=\($0.value)"] }
    }

    /// The list query's variables, the one source for gh's arguments and for the JSON body sent with a token.
    static func listVariables(
        authored: Bool, toReview: Bool, mergedSince: Date
    ) -> (strings: [(name: String, value: String)], booleans: [(name: String, value: Bool)]) {
        (
            [("authored", authoredSearch), ("toReview", toReviewSearch), ("merged", mergedSearch(since: mergedSince))],
            [("withAuthored", authored), ("withToReview", toReview)]
        )
    }

    /// The lookup's arguments, or `nil` when an id is not one GitHub would give (`isNodeID`): node ids come from
    /// GitHub's own answer, and are the only arguments that do; each goes after `-f ids[]=`, so it can never read as
    /// a flag or a file.
    static func lookupArguments(ids: [String]) -> [String]? {
        guard !ids.isEmpty, ids.allSatisfy(isNodeID) else { return nil }
        return ["api", "graphql", "--hostname", "github.com", "-f", "query=\(lookupQuery)"] + ids.flatMap { ["-f", "ids[]=\($0)"] }
    }

    /// GitHub's node ids are short runs of letters, digits, `_`, `-` and `=` ("PR_kwDOA…").
    static func isNodeID(_ id: String) -> Bool {
        (1...100).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_-=".contains($0)) }
    }

    /// What gh's exit status and output mean. A GraphQL answer with `data` is used even beside `errors`, which come
    /// when single sign-on hides some repositories; their first message is logged.
    static func interpret(_ result: CommandResult) -> Result<Data, FetchProblem> {
        if result.timedOut { return .failure(.timedOut) }
        if result.status == GitHubCLI.signedOutStatus { return .failure(.signedOut) }
        let message = String(decoding: result.stderr, as: UTF8.self).lowercased()
        if message.contains("gh auth login") || message.contains("http 401") { return .failure(.signedOut) }
        guard result.status == 0 || result.status == 1 else { return .failure(.failed) }
        guard hasData(result.stdout) else { return .failure(result.status == 0 ? .unreadable : .failed) }
        return .success(result.stdout)
    }

    /// Whether the output is a JSON object with a `data` member that is not null.
    static func hasData(_ json: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let data = object["data"] else {
            return false
        }
        return !(data is NSNull)
    }
}

/// The app's fetcher: runs gh, found afresh each time so installing it while Niche runs is noticed.
struct GitHubCLIFetcher: PullRequestFetching {
    let runner: any CommandRunning
    let isExecutable: @Sendable (String) -> Bool
    /// The app's environment; gh gets it with `GitHubCLI.environment(base:)`.
    let environment: [String: String]
    /// Where `gh`'s GraphQL errors are logged.
    let logError: @Sendable (String) -> Void

    func list(authored: Bool, toReview: Bool, mergedSince: Date) async -> Result<PullRequestSnapshot, FetchProblem> {
        await run(PullRequestsCLI.listArguments(authored: authored, toReview: toReview, mergedSince: mergedSince)).flatMap { json in
            do throws(PullRequestDecoder.Failure) { return .success(try PullRequestDecoder.snapshot(json)) } catch {
                return .failure(.unreadable)
            }
        }
    }

    func lookUp(_ ids: [String]) async -> Result<[LeftPullRequest], FetchProblem> {
        guard let arguments = PullRequestsCLI.lookupArguments(ids: ids) else { return .failure(.failed) }
        return await run(arguments).flatMap { json in
            do throws(PullRequestDecoder.Failure) { return .success(try PullRequestDecoder.leftPullRequests(json)) } catch {
                return .failure(.unreadable)
            }
        }
    }

    /// The feed's status and headers from `gh api --include`; its body is never read or logged.
    func notifications(etag: String?) async -> FeedAnswer {
        guard let gh = GitHubCLI.locate(isExecutable: isExecutable) else { return .unavailable }
        let result = await runner.run(
            gh, arguments: PullRequestFeed.arguments(etag: etag), environment: GitHubCLI.environment(base: environment),
            timeout: GitHubCLI.timeout
        )
        guard !result.timedOut, let response = PullRequestFeed.parseIncluded(result.stdout) else { return .unavailable }
        return PullRequestFeed.answer(response)
    }

    private func run(_ arguments: [String]) async -> Result<Data, FetchProblem> {
        guard let gh = GitHubCLI.locate(isExecutable: isExecutable) else { return .failure(.ghMissing) }
        let result = await runner.run(
            gh, arguments: arguments, environment: GitHubCLI.environment(base: environment), timeout: GitHubCLI.timeout
        )
        if result.status != 0, let message = PullRequestDecoder.firstError(result.stdout) { logError(message) }
        return PullRequestsCLI.interpret(result)
    }
}
