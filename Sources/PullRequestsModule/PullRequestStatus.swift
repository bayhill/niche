import NotchCore

/// The one thing a row says about a pull request: the first of these that applies, in this order.
public enum Headline: String, Sendable, Equatable, CaseIterable, Codable {
    case merged
    case conflicts, checksFailed, newComment, changesPushed, changesRequested, checksRunning, checksCancelled
    case reviewRequested, waitingForReReview, waitingForReview, readyToMerge, draft, open

    public var label: String {
        switch self {
        case .merged: "Merged"
        case .conflicts: "Conflicts"
        case .checksFailed: "Checks failed"
        case .newComment: "New comment"
        case .changesPushed: "Changes pushed · re-request review"
        case .changesRequested: "Changes requested"
        case .checksRunning: "Checks running"
        case .checksCancelled: "Checks cancelled"
        case .reviewRequested: "Review requested"
        case .waitingForReReview: "Waiting for re-review"
        case .waitingForReview: "Waiting for review"
        case .readyToMerge: "Ready to merge"
        case .draft: "Draft"
        case .open: "Open"
        }
    }

    /// The row's mark for this headline: the one place a headline is given a shape and a tint, so the mark and the
    /// headline's words (`tint`) never disagree. Red for what is broken, amber for changes asked for and while checks
    /// run, purple once merged, green when ready, the accent for a review asked of you, grey for the rest. Every headline has a shape of
    /// its own but the two waits on reviewers, which share the clock: to the author they are the same wait.
    var mark: HeadlineMark {
        switch self {
        case .reviewRequested: HeadlineMark(.symbol("eye.circle"), .accent)
        case .changesRequested: HeadlineMark(.symbol("exclamationmark.circle"), .warning)
        // Someone wrote to you: amber, as what else asks you to act on what a person said.
        case .newComment: HeadlineMark(.symbol("text.bubble"), .warning)
        // Changes asked for and made: what is left is to ask again.
        case .changesPushed: HeadlineMark(.symbol("arrow.clockwise.circle"), .warning)
        case .checksFailed: HeadlineMark(.symbol("xmark.circle"), .failed)
        case .conflicts: HeadlineMark(.symbol("exclamationmark.triangle"), .failed)
        case .checksRunning: HeadlineMark(.dot, .warning)
        case .checksCancelled: HeadlineMark(.symbol("slash.circle"), .secondary)
        case .waitingForReview, .waitingForReReview: HeadlineMark(.symbol("clock"), .secondary)
        case .readyToMerge: HeadlineMark(.symbol("checkmark.circle"), .success)
        case .draft: HeadlineMark(.symbol("pencil.circle"), .secondary)
        case .merged: HeadlineMark(.symbol("arrow.triangle.merge"), .merged)
        // Open while GitHub works out whether it merges: a dashed ring, nothing settled yet.
        case .open: HeadlineMark(.symbol("circle.dashed"), .secondary)
        }
    }

    /// The tint of the headline's words in a row: the mark's own.
    var tint: MarkTint { mark.tint }
}

/// A headline's mark: its shape and its tint, which the headline's words take too.
struct HeadlineMark: Sendable, Equatable {
    enum Shape: Sendable, Equatable {
        /// An SF Symbol, at the row's title size.
        case symbol(String)
        /// GitHub's small pending dot, pulsing while checks run.
        case dot
    }

    let shape: Shape
    let tint: MarkTint

    init(_ shape: Shape, _ tint: MarkTint) { self.shape = shape; self.tint = tint }
}

/// A mark's colour: one of the kit's roles, or merged's purple, which only Pull requests uses and so is kept here
/// rather than in the kit (`MarkTint.color`).
enum MarkTint: Sendable, Equatable {
    case kit(TintRole)
    case merged

    static let primary = MarkTint.kit(.primary)
    static let secondary = MarkTint.kit(.secondary)
    static let accent = MarkTint.kit(.accent)
    static let success = MarkTint.kit(.success)
    static let warning = MarkTint.kit(.warning)
    static let failed = MarkTint.kit(.failed)

    /// The kit's role where one is needed: the glyph beside the notch and the running dot take only roles. Merged
    /// is good news, so it takes the green of success there; the row keeps its purple.
    var role: TintRole {
        switch self {
        case .kit(let role): role
        case .merged: .success
        }
    }
}

/// The rollup from GitHub's separate facts (checks, review, mergeability, draft) to one headline. Pure.
public enum PullRequestStatus {
    /// Check run counts that mean a failure. A cancelled run is not one: GitHub rolls a commit whose only run was
    /// cancelled (often superseded by a newer push) up to `FAILURE`, and that is not worth a word.
    static let failedRuns: Set<String> = ["FAILURE", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED"]
    static let runningRuns: Set<String> = ["QUEUED", "IN_PROGRESS", "PENDING", "WAITING", "REQUESTED"]
    static let failedContexts: Set<String> = ["FAILURE", "ERROR"]
    static let runningContexts: Set<String> = ["PENDING", "EXPECTED"]

    /// The newest commit's checks, from `statusCheckRollup`: its counts by state when GitHub gave them, never its
    /// list of runs, which stops at a page.
    /// - Parameters:
    ///   - state: `statusCheckRollup.state`; `nil` when the commit has no checks at all.
    ///   - checkRuns: `checkRunCountsByState`, by state; `nil` when missing from the answer.
    ///   - contexts: `statusContextCountsByState`, by state; `nil` when missing from the answer.
    public static func checks(state: String?, checkRuns: [String: Int]?, contexts: [String: Int]?) -> ChecksState {
        guard let state else { return .none }
        guard checkRuns != nil || contexts != nil else {
            // No counts: `FAILURE` alone cannot be told from a cancelled run, so it stays quiet.
            switch state {
            case "SUCCESS": return .passed
            case "PENDING", "EXPECTED": return .running
            case "FAILURE", "ERROR": return .cancelled
            default: return .none
            }
        }
        func any(_ counts: [String: Int]?, _ states: Set<String>) -> Bool {
            (counts ?? [:]).contains { states.contains($0.key) && $0.value > 0 }
        }
        if any(checkRuns, failedRuns) || any(contexts, failedContexts) { return .failed }
        if any(checkRuns, runningRuns) || any(contexts, runningContexts) { return .running }
        if any(checkRuns, ["CANCELLED"]) { return .cancelled }
        let total = (checkRuns ?? [:]).values.reduce(0, +) + (contexts ?? [:]).values.reduce(0, +)
        return total > 0 ? .passed : .none
    }

    /// One reviewer's latest opinionated review that asked for changes.
    public struct ChangeRequest: Sendable, Equatable {
        /// The reviewer's login.
        public var reviewer: String
        /// The commit the review was given on, `commit.oid`; `nil` when GitHub did not say.
        public var commit: String?

        public init(reviewer: String, commit: String?) { self.reviewer = reviewer; self.commit = commit }
    }

    /// What the author has done about changes requested. GitHub keeps `CHANGES_REQUESTED` until the reviewer approves
    /// or the review is dismissed, whatever is pushed or asked after, so the reviews and the requests are read instead:
    /// - every reviewer who asked for changes is among the review requests again (GitHub's re-request):
    ///   `.reReviewRequested`;
    /// - else, none of those reviews is on the head commit, so something was pushed after each: `.changesPushed`;
    /// - else, or when it cannot be told (no such review read, a review without its commit), `.changesRequested`, as
    ///   GitHub says.
    /// The review's commit is compared rather than dates: `Commit.pushedDate` is gone from the schema, and a commit's
    /// own date is the author's clock, older than the push after a rebase or a cherry-pick.
    /// - Parameters:
    ///   - changeRequests: the latest opinionated reviews in `CHANGES_REQUESTED`, one per reviewer.
    ///   - requestedReviewers: the logins of the people among the current review requests.
    ///   - headCommit: `headRefOid`.
    public static func followUp(changeRequests: [ChangeRequest], requestedReviewers: [String], headCommit: String) -> ReviewState {
        guard !changeRequests.isEmpty else { return .changesRequested }
        let requested = Set(requestedReviewers.map { $0.lowercased() })
        if changeRequests.allSatisfy({ requested.contains($0.reviewer.lowercased()) }) { return .reReviewRequested }
        let pushed = !headCommit.isEmpty && changeRequests.allSatisfy { $0.commit.map { $0 != headCommit } ?? false }
        return pushed ? .changesPushed : .changesRequested
    }

    /// The review, from `reviewDecision`; where the base branch needs no review it is `nil`, and the latest
    /// opinionated reviews speak instead: any change request, else any approval. Changes requested are then read for
    /// what the author has done about them (`followUp`), only by the decoder, which has the reviews.
    /// - Parameter opinions: `latestOpinionatedReviews`' states.
    public static func review(decision: String?, opinions: [String]) -> ReviewState {
        switch decision {
        case "CHANGES_REQUESTED": return .changesRequested
        case "APPROVED": return .approved
        case "REVIEW_REQUIRED": return .required
        default:
            if opinions.contains("CHANGES_REQUESTED") { return .changesRequested }
            if opinions.contains("APPROVED") { return .approved }
            return .none
        }
    }

    /// The row's headline. In To review it is always "Review requested": the rest is the author's business.
    ///
    /// Conflicts, then failed checks, outrank what reviewers said: a broken build needs work before anyone reviews
    /// it again. A comment from a person not yet seen comes next, as GitHub's Inbox puts it among what needs action,
    /// until the row has been seen. Changes pushed but not re-requested sit with changes requested, above running checks, as both ask
    /// something of you. Waiting for re-review is a wait on reviewers like any other, so it comes after running and
    /// cancelled checks, just before waiting for review.
    /// - Parameter unreadComment: a person other than you commented or reviewed since the row was last seen
    ///   (`PullRequestTracker.unreadComments`).
    public static func headline(_ pullRequest: PullRequest, in list: PullRequestList, unreadComment: Bool = false) -> Headline {
        if list == .toReview { return .reviewRequested }
        let pr = pullRequest
        if pr.mergeable == .conflicting { return .conflicts }
        if pr.checks == .failed { return .checksFailed }
        if unreadComment { return .newComment }
        if pr.review == .changesPushed { return .changesPushed }
        if pr.review == .changesRequested { return .changesRequested }
        if pr.checks == .running { return .checksRunning }
        if pr.checks == .cancelled { return .checksCancelled }
        if pr.review == .reReviewRequested { return .waitingForReReview }
        // A pending request means waiting, whatever the branch rules say.
        if pr.review == .required || pr.pendingReviewRequests > 0 { return .waitingForReview }
        if pr.isDraft { return .draft }
        if pr.review == .approved || pr.review == .none, pr.mergeable == .mergeable { return .readyToMerge }
        return .open
    }
}
