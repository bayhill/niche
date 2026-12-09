import Foundation

/// Which search a pull request came from: the ones waiting for your review, or the ones you opened. Each has its
/// switch in Settings. The page groups rows by what they need (`PullRequestGroup`), not by this.
public enum PullRequestList: String, Sendable, CaseIterable, Hashable, Codable {
    case toReview, authored
}

/// Where a pull request's checks stand on its newest commit, rolled up from the counts GitHub gives
/// (`PullRequestStatus.checks`).
public enum ChecksState: Sendable, Equatable {
    /// No checks reported.
    case none
    case running
    case failed
    /// Only cancelled runs besides passing ones: quiet, never announced.
    case cancelled
    case passed
}

/// Where a pull request's review stands (`PullRequestStatus.review`).
public enum ReviewState: Sendable, Equatable {
    /// No review needed by the branch rules, and none given.
    case none
    /// The branch rules need a review that has not been given.
    case required
    case changesRequested
    /// Changes requested, and every reviewer who asked for them has been asked to review again
    /// (`PullRequestStatus.followUp`): waiting on them, not on you.
    case reReviewRequested
    /// Changes requested, with commits pushed since every such review, but not every such reviewer asked again.
    case changesPushed
    case approved
}

/// GitHub's `mergeable`. It computes it lazily, so `.unknown` carries no information and the last known value is
/// kept in its place (`PullRequest.keepingKnownMergeable(from:)`).
public enum Mergeable: String, Sendable, Equatable {
    case mergeable, conflicting, unknown
}

/// One comment or review on a pull request, from its timeline.
public struct PullRequestComment: Sendable, Equatable {
    public var id: String
    /// When it was written; a review's submission time.
    public var at: Date
    public var author: String
    /// Written by a GitHub App or another bot account (`author.__typename == "Bot"`).
    public var isBot: Bool
    /// A review that approved or asked for changes, or one since dismissed (only those can be). It shows as its
    /// review's state ("Approved", "Changes requested"), never as "New comment"; a review that only commented is a
    /// comment.
    public var isVerdict: Bool
    /// A submitted review of any kind, commented-only included, as opposed to a plain comment. Only a review answers
    /// a review request: a comment leaves it standing (`PullRequestTracker.isNewRequest`).
    public var isReview: Bool

    public init(id: String, at: Date, author: String, isBot: Bool = false, isVerdict: Bool = false, isReview: Bool? = nil) {
        self.id = id; self.at = at; self.author = author; self.isBot = isBot; self.isVerdict = isVerdict
        self.isReview = isReview ?? isVerdict
    }
}

/// One open pull request, as one query reports it.
public struct PullRequest: Sendable, Equatable, Identifiable {
    /// GitHub's node id: stable, and what the lookup of a pull request that left the lists asks for.
    public var id: String
    public var number: Int
    public var title: String
    /// Only ever a `https://github.com/` address (`PullRequestDecoder.webURL`).
    public var url: URL?
    /// `owner/name`.
    public var repository: String
    public var author: String
    public var isDraft: Bool
    public var updatedAt: Date
    /// The head commit's id: "Checks failed" is said once per commit, so a re-run that fails again is quiet.
    public var headCommit: String
    public var checks: ChecksState
    public var review: ReviewState
    public var mergeable: Mergeable
    /// `mergeStateStatus == BEHIND`: the base moved on and its rules want the branch up to date before a merge. "Behind
    /// its base" where it would be ready to merge; never announced.
    public var isBehind: Bool
    /// `mergeStateStatus == BLOCKED`: GitHub says "Merging is blocked", by a required check, unresolved conversations
    /// or another rule of the base. "Merging blocked" where it would be ready to merge.
    public var isBlocked: Bool
    /// Review requests still outstanding, to people or teams.
    public var pendingReviewRequests: Int
    /// In To review: the request reached you only through a team you are on, not by name. Read from the requests
    /// themselves (`PullRequestDecoder.isTeamRequestOnly`); anything it cannot be sure of counts as by name.
    public var isTeamReviewRequest: Bool
    /// No one but its author has reviewed it, known for sure from the reviews read (`PullRequestDecoder.isUnreviewed`).
    /// `false` when it cannot be told, so a row never says "No reviewer yet" when someone may have reviewed it.
    public var isUnreviewed: Bool
    /// The newest comments and reviews, oldest first.
    public var comments: [PullRequestComment]
    /// Someone the review is still asked of answered in a plain comment, not a review, since the last commit
    /// (`PullRequestStatus.feedbackInAComment`): GitHub keeps the request standing, but the author has work to do.
    public var hasFeedbackInAComment: Bool
    /// Of `reviewers`, how many approved and are not asked again (`PullRequestStatus.approvals`).
    public var approvals: Int
    /// Everyone whose review counts: who approved, who asked for changes, and each request still outstanding.
    public var reviewers: Int

    public init(
        id: String, number: Int, title: String, url: URL? = nil, repository: String, author: String = "",
        isDraft: Bool = false, updatedAt: Date, headCommit: String = "", checks: ChecksState = .none,
        review: ReviewState = .none, mergeable: Mergeable = .mergeable, isBehind: Bool = false, isBlocked: Bool = false,
        pendingReviewRequests: Int = 0, isTeamReviewRequest: Bool = false, isUnreviewed: Bool = false,
        comments: [PullRequestComment] = [], hasFeedbackInAComment: Bool = false,
        approvals: Int = 0, reviewers: Int = 0
    ) {
        self.id = id; self.number = number; self.title = title; self.url = url; self.repository = repository
        self.author = author; self.isDraft = isDraft; self.updatedAt = updatedAt; self.headCommit = headCommit
        self.checks = checks; self.review = review; self.mergeable = mergeable; self.isBehind = isBehind; self.isBlocked = isBlocked
        self.pendingReviewRequests = pendingReviewRequests; self.isTeamReviewRequest = isTeamReviewRequest
        self.isUnreviewed = isUnreviewed; self.comments = comments; self.hasFeedbackInAComment = hasFeedbackInAComment
        self.approvals = approvals; self.reviewers = reviewers
    }

    /// `owner/name #12`, the row's second line.
    public var reference: String { "\(repository) #\(number)" }

    /// Opened by this login. An unknown author is no one's.
    public func isAuthored(by login: String) -> Bool { !author.isEmpty && author.lowercased() == login.lowercased() }

    /// This pull request with an unknown `mergeable` replaced by what an earlier answer knew, and with it whether the
    /// merge was blocked or behind: GitHub works out `mergeStateStatus` with `mergeable`, and answers `UNKNOWN` for
    /// both until it has. Applied before anything is compared or worded, so "unknown" never reads as a change either
    /// way, and a blocked one never reads as ready for the round GitHub is still working it out.
    public func keepingKnownMergeable(from earlier: PullRequest?) -> PullRequest {
        guard mergeable == .unknown, let earlier else { return self }
        var copy = self
        copy.mergeable = earlier.mergeable
        copy.isBlocked = earlier.isBlocked
        copy.isBehind = earlier.isBehind
        return copy
    }
}

/// One list as the search answered it: up to 30 pull requests, and how many there are in all.
public struct PullRequestPage: Sendable, Equatable {
    public var pullRequests: [PullRequest]
    /// GitHub's `issueCount`: more than `pullRequests.count` when the list was cut at 30.
    public var total: Int

    public init(_ pullRequests: [PullRequest], total: Int? = nil) {
        self.pullRequests = pullRequests
        self.total = max(total ?? pullRequests.count, pullRequests.count)
    }
}

/// What GraphQL has left of its hourly budget.
public struct RateLimit: Sendable, Equatable {
    public var remaining: Int
    public var resetAt: Date?

    public init(remaining: Int, resetAt: Date?) { self.remaining = remaining; self.resetAt = resetAt }
}

/// One answer to the query: who is signed in, and each list that was asked for.
public struct PullRequestSnapshot: Sendable, Equatable {
    /// `viewer.login`: the account `gh` is signed in to.
    public var viewer: String
    /// `nil` for a list that was not asked for (its switch in Settings is off).
    public var authored: PullRequestPage?
    public var toReview: PullRequestPage?
    /// Yours merged in the last day, asked with yours; `nil` when yours was not asked for.
    public var merged: [MergedPullRequest]?
    public var rateLimit: RateLimit?
    /// Organisations GitHub left out because they restrict OAuth apps, by login, sorted; their pull requests are
    /// missing from the lists, not gone.
    public var restrictedOrganizations: [String]
    /// Read with a pasted token: its OAuth scopes, empty for a fine-grained token (GitHub sends none for one). `nil`
    /// with gh or the sign-in.
    public var pastedTokenScopes: [String]?

    public init(
        viewer: String, authored: PullRequestPage?, toReview: PullRequestPage?, merged: [MergedPullRequest]? = nil,
        rateLimit: RateLimit? = nil, restrictedOrganizations: [String] = []
    ) {
        self.viewer = viewer; self.authored = authored; self.toReview = toReview; self.merged = merged
        self.rateLimit = rateLimit; self.restrictedOrganizations = restrictedOrganizations
    }

    public subscript(list: PullRequestList) -> PullRequestPage? {
        switch list {
        case .authored: authored
        case .toReview: toReview
        }
    }
}

/// What became of a pull request that left both lists, from the lookup.
public struct LeftPullRequest: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// `by` is who merged it, when GitHub says.
        case merged(by: String?)
        /// `by` is who closed it, from its last `ClosedEvent`.
        case closed(by: String?)
        /// Still open: you reviewed it, the request was withdrawn, or the search missed it this round.
        case open
    }

    public var id: String
    public var outcome: Outcome
    /// When it was merged, GitHub's `mergedAt`; `nil` unless merged, or when GitHub did not say.
    public var mergedAt: Date?

    public init(id: String, outcome: Outcome, mergedAt: Date? = nil) {
        self.id = id; self.outcome = outcome; self.mergedAt = mergedAt
    }
}

/// A pull request of yours that was merged: a quiet row in Recently merged for a day after
/// (`PullRequestBoard.recentlyMergedWindow`). One closed without merging is never kept.
public struct MergedPullRequest: Sendable, Equatable, Identifiable {
    public var pullRequest: PullRequest
    /// When it was merged, from GitHub; its last update as last seen when GitHub did not say.
    public var mergedAt: Date

    public var id: String { pullRequest.id }

    public init(pullRequest: PullRequest, mergedAt: Date) { self.pullRequest = pullRequest; self.mergedAt = mergedAt }
}

/// Why a refresh found nothing. The rows already shown stay, and it is tried again.
public enum FetchProblem: Error, Sendable, Equatable {
    /// `gh` is in none of the places it is looked for.
    case ghMissing
    /// `gh` has no sign-in for github.com, or its token was refused.
    case signedOut
    case timedOut
    /// `gh` answered with something that is not the query's answer.
    case unreadable
    case failed
}
