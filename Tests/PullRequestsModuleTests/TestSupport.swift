import Foundation
@testable import PullRequestsModule

/// A pull request value for the pure tests, with invented defaults: yours, open, checks passing, waiting for review.
func makePR(
    _ number: Int = 1, title: String = "Tidy the build script", author: String = "you", checks: ChecksState = .passed, review: ReviewState = .required,
    mergeable: Mergeable = .mergeable, isDraft: Bool = false, isBehind: Bool = false, head: String = "c0ffee",
    pending: Int = 0, team: Bool = false, comments: [PullRequestComment] = [], updated: TimeInterval = 0
) -> PullRequest {
    PullRequest(
        id: "PR_\(number)", number: number, title: title, url: URL(string: "https://github.com/acme/widget/pull/\(number)"),
        repository: "acme/widget", author: author, isDraft: isDraft,
        updatedAt: Date(timeIntervalSince1970: 1_772_359_200 + updated), headCommit: head, checks: checks, review: review,
        mergeable: mergeable, isBehind: isBehind, pendingReviewRequests: pending, isTeamReviewRequest: team,
        comments: comments
    )
}

/// A comment at `minute` past the reference time.
func comment(_ id: String, by author: String, minute: Double, bot: Bool = false) -> PullRequestComment {
    PullRequestComment(id: id, at: Date(timeIntervalSince1970: 1_772_359_200 + minute * 60), author: author, isBot: bot)
}

/// A snapshot of yours and To review, as the tracker reads it.
func snapshot(viewer: String = "you", authored: [PullRequest]? = [], toReview: [PullRequest]? = []) -> PullRequestSnapshot {
    PullRequestSnapshot(viewer: viewer, authored: authored.map { PullRequestPage($0) }, toReview: toReview.map { PullRequestPage($0) })
}
