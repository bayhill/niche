import Foundation
import GitHubSupport

/// Reads the GraphQL answers `gh api graphql` prints. Pure, so it is tested with invented JSON.
///
/// Lenient, as Builds' run list decoder is: a missing field makes a quieter row, not a failed refresh. A node that is
/// not a pull request with an id is left out.
public enum PullRequestDecoder {
    public struct Failure: Error, Equatable {}

    /// The list query's answer. Throws when there is no `data` with a viewer: `errors` alone, or not JSON.
    /// `errors` beside `data` (a repository hidden by single sign-on, an organisation restricting OAuth apps) still
    /// gives the rest, and names such an organisation (`restrictedOrganizations`).
    public static func snapshot(_ json: Data) throws(Failure) -> PullRequestSnapshot {
        let answer: Answer<ListData>
        do { answer = try JSONDecoder().decode(Answer<ListData>.self, from: json) } catch { throw Failure() }
        guard let data = answer.data, let viewer = data.viewer?.login, !viewer.isEmpty else { throw Failure() }
        return PullRequestSnapshot(
            viewer: viewer, authored: data.authored.map { page($0, viewer: viewer) },
            toReview: data.toReview.map { page($0, viewer: viewer) },
            merged: data.merged.map { search in
                (search.nodes ?? []).compactMap { node -> MergedPullRequest? in
                    guard let node, let pr = pullRequest(node, viewer: viewer) else { return nil }
                    return MergedPullRequest(pullRequest: pr, mergedAt: node.mergedAt.flatMap(GitHubDate.parse) ?? pr.updatedAt)
                }
            },
            rateLimit: data.rateLimit.flatMap { limit in
                limit.remaining.map { RateLimit(remaining: $0, resetAt: limit.resetAt.flatMap(GitHubDate.parse)) }
            },
            restrictedOrganizations: restrictedOrganizations(answer.errors ?? [])
        )
    }

    /// The organisations named by GitHub's `FORBIDDEN` errors for OAuth App access restrictions: "Although you appear
    /// to have the correct authorization credentials, the `acme` organization has enabled OAuth App access
    /// restrictions, …". Sorted, each once.
    private static func restrictedOrganizations(_ errors: [GraphQLError]) -> [String] {
        let names = errors.compactMap { error -> String? in
            guard error.type == nil || error.type == "FORBIDDEN", let message = error.message,
                  let match = message.firstMatch(of: /the `([^`]+)` organization has enabled OAuth App access restrictions/)
            else { return nil }
            return String(match.1)
        }
        return Array(Set(names)).sorted()
    }

    /// The lookup's answer: what became of each pull request it found. An id GitHub no longer resolves is absent.
    public static func leftPullRequests(_ json: Data) throws(Failure) -> [LeftPullRequest] {
        let answer: Answer<LookupData>
        do { answer = try JSONDecoder().decode(Answer<LookupData>.self, from: json) } catch { throw Failure() }
        guard let nodes = answer.data?.nodes else { throw Failure() }
        return nodes.compactMap { node in
            guard let node, let id = node.id, !id.isEmpty else { return nil }
            switch node.state {
            case "MERGED":
                return LeftPullRequest(id: id, outcome: .merged(by: node.mergedBy?.login), mergedAt: node.mergedAt.flatMap(GitHubDate.parse))
            case "CLOSED":
                let closer = node.timelineItems?.nodes?.compactMap { $0?.actor?.login }.last
                return LeftPullRequest(id: id, outcome: .closed(by: closer))
            case "OPEN": return LeftPullRequest(id: id, outcome: .open)
            default: return nil
            }
        }
    }

    /// The first of GraphQL's `errors`, for the log; `nil` when there are none or it is not JSON.
    public static func firstError(_ json: Data) -> String? {
        (try? JSONDecoder().decode(Answer<Empty>.self, from: json))?.errors?.first?.message
    }

    // MARK: Building values

    private static func page(_ search: Search, viewer: String) -> PullRequestPage {
        PullRequestPage((search.nodes ?? []).compactMap { $0.flatMap { pullRequest($0, viewer: viewer) } }, total: search.issueCount)
    }

    /// Whether the outstanding review requests reach `viewer` only through a team: every request was read and none is
    /// missing its reviewer, at least one is to a team, and none is to the viewer by name. Anything less certain (a
    /// list cut at its first page, a reviewer hidden from the viewer, no list at all) reads as by name, so a request
    /// is never quieter than it may be.
    static func isTeamRequestOnly(_ requests: ReviewRequests?, viewer: String) -> Bool {
        guard let requests, let nodes = requests.nodes, nodes.count == requests.totalCount else { return false }
        let reviewers = nodes.map { $0?.requestedReviewer }
        guard reviewers.allSatisfy({ $0 != nil }) else { return false }
        let types = reviewers.compactMap { $0?.typeName }
        let named = reviewers.contains { $0?.typeName == "User" && $0?.login?.lowercased() == viewer.lowercased() }
        return !named && types.contains { $0 == "Team" || $0 == "EnterpriseTeam" }
    }

    private static func pullRequest(_ node: Node, viewer: String) -> PullRequest? {
        guard let id = node.id, !id.isEmpty, let number = node.number else { return nil }
        let rollup = node.commits?.nodes?.compactMap { $0 }.last?.commit?.statusCheckRollup
        let checks = PullRequestStatus.checks(
            state: rollup?.state, checkRuns: rollup?.contexts?.checkRunCountsByState.map(counts),
            contexts: rollup?.contexts?.statusContextCountsByState.map(counts)
        )
        let opinionNodes = node.latestOpinionatedReviews?.nodes?.compactMap { $0 } ?? []
        let opinions = opinionNodes.compactMap(\.state)
        var review = PullRequestStatus.review(decision: node.reviewDecision, opinions: opinions)
        if review == .changesRequested {
            review = PullRequestStatus.followUp(
                changeRequests: opinionNodes.compactMap { opinion in
                    guard opinion.state == "CHANGES_REQUESTED", let login = opinion.author?.login, !login.isEmpty else { return nil }
                    return PullRequestStatus.ChangeRequest(reviewer: login, commit: opinion.commit?.oid)
                },
                requestedReviewers: (node.reviewRequests?.nodes ?? []).compactMap { request in
                    request?.requestedReviewer?.typeName == "User" ? request?.requestedReviewer?.login : nil
                },
                headCommit: node.headRefOid ?? ""
            )
        }
        let comments: [PullRequestComment] = (node.timelineItems?.nodes ?? []).compactMap { item in
            guard let item, let id = item.id, let login = item.author?.login,
                  let at = (item.createdAt ?? item.submittedAt).flatMap(GitHubDate.parse)
            else { return nil }
            // A review still being written is visible to its author alone, and says nothing yet.
            if item.state == "PENDING" { return nil }
            return PullRequestComment(id: id, at: at, author: login, isBot: item.author?.typeName == "Bot")
        }
        return PullRequest(
            id: id, number: number, title: node.title ?? "", url: node.url.flatMap(webURL),
            repository: node.repository?.nameWithOwner ?? "", author: node.author?.login ?? "",
            isDraft: node.isDraft ?? false, updatedAt: node.updatedAt.flatMap(GitHubDate.parse) ?? .distantPast,
            headCommit: node.headRefOid ?? "", checks: checks,
            review: review,
            mergeable: node.mergeable.flatMap { Mergeable(rawValue: $0.lowercased()) } ?? .unknown,
            isBehind: node.mergeStateStatus == "BEHIND",
            pendingReviewRequests: node.reviewRequests?.totalCount ?? 0,
            isTeamReviewRequest: isTeamRequestOnly(node.reviewRequests, viewer: viewer),
            comments: comments.sorted { $0.at < $1.at }
        )
    }

    private static func counts(_ entries: [StateCount?]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for case let entry? in entries {
            if let state = entry.state { counts[state, default: 0] += entry.count ?? 0 }
        }
        return counts
    }

    /// Only `https://github.com/` addresses are ever opened: the only host v1 asks.
    static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host()?.lowercased() == "github.com"
        else { return nil }
        return url
    }

    // MARK: The answer's shape, every field optional

    private struct Answer<D: Decodable>: Decodable {
        var data: D?
        var errors: [GraphQLError]?
    }

    private struct GraphQLError: Decodable {
        var type: String?
        var message: String?
    }

    private struct Empty: Decodable {}

    private struct ListData: Decodable {
        var viewer: Login?
        var rateLimit: Limit?
        var authored: Search?
        var toReview: Search?
        var merged: Search?
    }

    private struct Limit: Decodable {
        var remaining: Int?
        var resetAt: String?
    }

    private struct Search: Decodable {
        var issueCount: Int?
        var nodes: [Node?]?
    }

    private struct Login: Decodable {
        var login: String?
    }

    struct Author: Decodable {
        var login: String?
        var typeName: String?

        enum CodingKeys: String, CodingKey {
            case login
            case typeName = "__typename"
        }
    }

    private struct Node: Decodable {
        var id: String?
        var number: Int?
        var title: String?
        var url: String?
        var isDraft: Bool?
        var updatedAt: String?
        var mergedAt: String?
        var author: Login?
        var repository: Repository?
        var headRefOid: String?
        var reviewDecision: String?
        var mergeable: String?
        var mergeStateStatus: String?
        var reviewRequests: ReviewRequests?
        var latestOpinionatedReviews: Connection<Opinion>?
        var commits: Connection<CommitNode>?
        var timelineItems: Connection<TimelineItem>?
    }

    private struct Repository: Decodable {
        var nameWithOwner: String?
    }

    struct ReviewRequests: Decodable {
        var totalCount: Int?
        var nodes: [ReviewRequest?]?
    }

    struct ReviewRequest: Decodable {
        var requestedReviewer: Author?
    }

    private struct Connection<Item: Decodable>: Decodable {
        var nodes: [Item?]?
    }

    private struct Opinion: Decodable {
        var state: String?
        var author: Login?
        var commit: CommitID?
    }

    private struct CommitID: Decodable {
        var oid: String?
    }

    private struct CommitNode: Decodable {
        var commit: Commit?
    }

    private struct Commit: Decodable {
        var statusCheckRollup: Rollup?
    }

    private struct Rollup: Decodable {
        var state: String?
        var contexts: Contexts?
    }

    private struct Contexts: Decodable {
        var checkRunCountsByState: [StateCount?]?
        var statusContextCountsByState: [StateCount?]?
    }

    private struct StateCount: Decodable {
        var state: String?
        var count: Int?
    }

    private struct TimelineItem: Decodable {
        var id: String?
        var createdAt: String?
        var submittedAt: String?
        var state: String?
        var author: Author?
    }

    private struct LookupData: Decodable {
        var nodes: [LookupNode?]?
    }

    private struct LookupNode: Decodable {
        var id: String?
        var state: String?
        var mergedAt: String?
        var mergedBy: Login?
        var timelineItems: Connection<ClosedEvent>?
    }

    private struct ClosedEvent: Decodable {
        var actor: Login?
    }
}
