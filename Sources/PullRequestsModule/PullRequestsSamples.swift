import Foundation

/// Invented pull requests in every state for `sample()`: every name, number and address is made up.
enum PullRequestsSamples {
    /// A tracker that has seen two answers, the second after one was merged, and a few rows unread.
    static func make(now: Date) -> PullRequestTracker {
        func pr(
            _ number: Int, _ repo: String, _ title: String, author: String = "you", minutesAgo: Double,
            checks: ChecksState = .passed, review: ReviewState = .none, isDraft: Bool = false, pending: Int = 0,
            team: Bool = false, unreviewed: Bool = false, blocked: Bool = false, approvals: Int = 0, reviewers: Int = 0
        ) -> PullRequest {
            PullRequest(
                id: "sample-\(repo)-\(number)", number: number, title: title,
                url: URL(string: "https://github.com/acme/\(repo)/pull/\(number)"), repository: "acme/\(repo)", author: author,
                isDraft: isDraft, updatedAt: now.addingTimeInterval(-minutesAgo * 60), headCommit: "sample-\(number)",
                checks: checks, review: review, isBlocked: blocked, pendingReviewRequests: pending, isTeamReviewRequest: team,
                isUnreviewed: unreviewed, approvals: approvals, reviewers: reviewers
            )
        }

        let failed = pr(482, "storefront", "Show delivery dates in the basket", minutesAgo: 4, checks: .failed)
        let merged = pr(309, "mobile", "Bump version to 2.4.1", minutesAgo: 12, review: .approved)
        let authored = [
            failed,
            pr(1290, "api", "Validate gift card codes", minutesAgo: 2, checks: .running),
            pr(77, "docs", "Rewrite the getting started guide", minutesAgo: 95, review: .changesRequested),
            pr(80, "docs", "Add a page on refunds", minutesAgo: 50, review: .changesPushed),
            pr(312, "mobile", "Remember the last tab opened", minutesAgo: 70, review: .reReviewRequested, pending: 1),
            pr(479, "storefront", "Cache product images at the edge", minutesAgo: 30, review: .approved),
            pr(483, "storefront", "Show stock levels on the product page", minutesAgo: 45, review: .approved, blocked: true),
            pr(311, "mobile", "Add a dark theme to settings", minutesAgo: 140, review: .required, pending: 1),
            pr(314, "mobile", "Show order history offline", minutesAgo: 110, review: .required, pending: 1, approvals: 1, reviewers: 2),
            pr(1292, "api", "Log slow queries", minutesAgo: 20, review: .required, unreviewed: true),
            pr(1288, "api", "Try a new search index", minutesAgo: 600, checks: .none, isDraft: true),
        ]
        let review = pr(1291, "api", "Retry failed webhooks with backoff", author: "sam", minutesAgo: 8)
        let toReview = [
            review,
            pr(485, "storefront", "Translate the checkout into Swedish", author: "alex", minutesAgo: 25, checks: .running, team: true),
        ]

        var tracker = PullRequestTracker()
        _ = tracker.observe(
            PullRequestSnapshot(viewer: "you", authored: PullRequestPage(authored + [merged]), toReview: PullRequestPage(toReview)),
            left: []
        )
        _ = tracker.observe(
            PullRequestSnapshot(viewer: "you", authored: PullRequestPage(authored), toReview: PullRequestPage(toReview)),
            left: [LeftPullRequest(id: merged.id, outcome: .merged(by: "alex"), mergedAt: now.addingTimeInterval(-10 * 60))]
        )
        tracker.markUnread([failed.id, review.id, merged.id])
        return tracker
    }
}
