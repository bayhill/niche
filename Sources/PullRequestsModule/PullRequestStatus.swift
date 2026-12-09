import Foundation
import NotchCore

/// The one thing a row says about a pull request: the first of these that applies, in this order.
public enum Headline: String, Sendable, Equatable, CaseIterable, Codable {
    case merged
    case conflicts, checksFailed, newComment, changesPushed, changesRequested, feedback, noReviewer, checksRunning
    case checksCancelled
    case reviewRequested, waitingForReReview, waitingForReview, mergeBlocked, behind, readyToMerge, draft, open

    public var label: String {
        switch self {
        case .merged: "Merged"
        case .conflicts: "Conflicts"
        case .checksFailed: "Checks failed"
        case .newComment: "New comment"
        case .changesPushed: "Changes pushed · re-request review"
        case .changesRequested: "Changes requested"
        case .feedback: "Feedback"
        case .noReviewer: "No reviewer yet"
        case .checksRunning: "Checks running"
        case .checksCancelled: "Checks cancelled"
        case .reviewRequested: "Review requested"
        case .waitingForReReview: "Waiting for re-review"
        case .waitingForReview: "Waiting for review"
        case .mergeBlocked: "Merging blocked"
        case .behind: "Behind its base"
        case .readyToMerge: "Ready to merge"
        case .draft: "Draft"
        case .open: "Open"
        }
    }

    /// The row's mark for this headline: the one place a headline is given a shape and a tint, so the mark and the
    /// headline's words (`tint`) never disagree. Red for what is broken or cancelled, amber for changes asked for and while checks
    /// run, purple once merged, green when ready, the accent for a review asked of you or still to ask for, grey for the rest. Every headline has a shape of
    /// its own but the two waits on reviewers, which share the clock: to the author they are the same wait.
    var mark: HeadlineMark {
        switch self {
        case .reviewRequested: HeadlineMark(.symbol("eye.circle"), .accent)
        case .changesRequested: HeadlineMark(.symbol("exclamationmark.circle"), .warning)
        // A reviewer answered in a comment rather than a review: amber, as changes asked for are.
        case .feedback: HeadlineMark(.symbol("exclamationmark.bubble"), .warning)
        // Someone wrote to you: amber, as what else asks you to act on what a person said.
        case .newComment: HeadlineMark(.symbol("text.bubble"), .warning)
        // Changes asked for and made: what is left is to ask again.
        case .changesPushed: HeadlineMark(.symbol("arrow.clockwise.circle"), .warning)
        // No one asked to review yet: a person to add, in the accent, calmer than amber, as nothing has gone wrong.
        case .noReviewer: HeadlineMark(.symbol("person.crop.circle.badge.plus"), .accent)
        case .checksFailed: HeadlineMark(.symbol("xmark.circle"), .failed)
        case .conflicts: HeadlineMark(.symbol("exclamationmark.triangle"), .failed)
        case .checksRunning: HeadlineMark(.dot, .warning)
        // Red, as GitHub draws it, but its own shape and words: nothing ran to fail, so it waits rather than asks.
        case .checksCancelled: HeadlineMark(.symbol("slash.circle"), .failed)
        case .waitingForReview, .waitingForReReview: HeadlineMark(.symbol("clock"), .secondary)
        // Approved and passing, but GitHub will not merge it yet: a rule of the branch (a required check, unresolved
        // conversations) holds it, or the base moved on and the branch must be brought up to date. Grey, as it
        // waits, in a shape of its own.
        case .mergeBlocked: HeadlineMark(.symbol("lock.circle"), .secondary)
        case .behind: HeadlineMark(.symbol("arrow.down.circle"), .secondary)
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

/// A mark's colour: one of the kit's roles, or merged's purple (`Tokens.Colors.merged`), which is a colour of the kit
/// but not a role, as beside the notch merged takes the green of success (`MarkTint.color`).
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

/// The page's groups, by what a pull request needs, in the page's order, named and ordered as GitHub's own pull
/// request Inbox (github.com/pulls) has them, with Recently merged, which it lacks, last.
public enum PullRequestGroup: Sendable, Equatable, Hashable, CaseIterable {
    /// Review requested from you by name, or in a way that cannot be told from that.
    case needsYourReview
    /// Review requested only from a team you are on.
    case needsYourTeamsReview
    /// Yours with conflicts, failed checks, a comment from a person not yet seen, or changes requested and not yet
    /// asked to be reviewed again, a draft included; or yours with no reviewer yet, never a draft.
    case needsAction
    /// Yours, approved or needing no review, checks passed or none, mergeable. Never a draft.
    case readyToMerge
    /// Yours, waiting on reviewers (re-review after changes included), on running or cancelled checks, on what blocks
    /// the merge, or on GitHub to work out mergeability.
    case waiting
    /// Yours in draft, unless it needs action.
    case drafts
    /// Yours merged in the last 24 hours (`PullRequestBoard.recentlyMergedWindow`).
    case recentlyMerged

    /// The group's heading on the page: GitHub's words exactly, as its Inbox shows them, apart from Recently merged.
    public var title: String {
        switch self {
        case .needsYourReview: "Needs your review"
        case .needsYourTeamsReview: "Needs your teams' review"
        case .needsAction: "Needs action"
        case .readyToMerge: "Ready to merge"
        case .waiting: "Waiting for review or checks"
        case .drafts: "Your drafts"
        case .recentlyMerged: "Recently merged"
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
        // A cancelled run beside one that passed was most likely replaced by it: a push, or a base that moved, starts
        // the check again and cancels the run before. GitHub's page shows the newest run of each check, and so the
        // row says passed. Only cancelled runs with nothing else to show for them read as cancelled.
        let passed = any(checkRuns, ["SUCCESS", "NEUTRAL", "SKIPPED"]) || any(contexts, ["SUCCESS"])
        if any(checkRuns, ["CANCELLED"]), !passed { return .cancelled }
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
    /// something of you; so does no reviewer yet (`PullRequest.isUnreviewed`, with no request outstanding, where the
    /// branch rules need a review: elsewhere a review was never asked of you), which
    /// outranks ready to merge too, as asking for a review comes before merging; a draft is never nagged for one.
    /// Waiting for re-review is a wait on reviewers like any other, so it comes after running and cancelled checks,
    /// just before waiting for review. Ready to merge is said only when GitHub would merge it: one its
    /// `mergeStateStatus` holds back (`BLOCKED`, `BEHIND`) says why instead, and waits.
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
        if pr.hasFeedbackInAComment { return .feedback }
        if !pr.isDraft, pr.review == .required, pr.isUnreviewed, pr.pendingReviewRequests == 0 { return .noReviewer }
        if pr.checks == .running { return .checksRunning }
        if pr.checks == .cancelled { return .checksCancelled }
        if pr.review == .reReviewRequested { return .waitingForReReview }
        // A pending request means waiting, whatever the branch rules say.
        if pr.review == .required || pr.pendingReviewRequests > 0 { return .waitingForReview }
        if pr.isDraft { return .draft }
        if pr.review == .approved || pr.review == .none, pr.mergeable == .mergeable {
            if pr.isBlocked { return .mergeBlocked }
            if pr.isBehind { return .behind }
            return .readyToMerge
        }
        return .open
    }

    /// A review answered in a plain comment: someone the review is still asked of (by name) wrote one since the head
    /// commit was made. GitHub keeps such a request standing, as only a review answers it, so the row would say "Review
    /// requested" while the author has feedback to work on. A commit after the comment puts it back to waiting, as the
    /// request still stands. With the commit's time unknown, any such comment counts.
    public static func feedbackInAComment(
        comments: [PullRequestComment], requested: [String], author: String, headCommittedAt: Date?
    ) -> Bool {
        let asked = Set(requested.map { $0.lowercased() })
        return comments.contains { c in
            !c.isReview && !c.isBot && asked.contains(c.author.lowercased()) && c.author.lowercased() != author.lowercased()
                && headCommittedAt.map { c.at > $0 } ?? true
        }
    }

    /// How many approved, of everyone whose review counts: each who approved or asked for changes, and each request
    /// still outstanding (a team's counts as one). Someone who approved and is asked again counts as waiting, not
    /// approved. The author's own reviews count for nothing.
    /// - Parameters:
    ///   - opinions: the latest approval or change request of each reviewer, by login.
    ///   - requested: the logins of people asked by name; `requestCount` counts every request, teams included.
    public static func approvals(
        opinions: [(login: String, state: String)], requested: [String], requestCount: Int, author: String
    ) -> (approved: Int, of: Int) {
        let asked = Set(requested.map { $0.lowercased() })
        var decided: [String: String] = [:]
        for opinion in opinions where opinion.login.lowercased() != author.lowercased() {
            let login = opinion.login.lowercased()
            if !asked.contains(login), opinion.state == "APPROVED" || opinion.state == "CHANGES_REQUESTED" {
                decided[login] = opinion.state
            }
        }
        let approved = decided.values.filter { $0 == "APPROVED" }.count
        return (approved, decided.count + max(requestCount, asked.count))
    }

    /// The words under a row's title: the headline's, but "Review requested" for one of yours waiting on a request that
    /// is outstanding, as GitHub says it of a pull request, so the row tells whether you asked. Never who it was asked
    /// of: the notch shows while the screen is shared, and asking is all the row needs to say. The row and VoiceOver
    /// both read this. Ready to merge with no one's review, where the branch rules need none, says so: GitHub would
    /// merge it, but a row that only said "Ready to merge" would read as reviewed. Waiting on some reviewers after
    /// others approved says how far it got ("1 of 2 approved"): a count, never names.
    public static func label(_ headline: Headline, for pullRequest: PullRequest) -> String {
        if headline == .waitingForReview || headline == .waitingForReReview,
           pullRequest.approvals > 0, pullRequest.approvals < pullRequest.reviewers {
            return "\(pullRequest.approvals) of \(pullRequest.reviewers) approved"
        }
        if headline == .waitingForReview && pullRequest.pendingReviewRequests > 0 { return "Review requested" }
        if headline == .readyToMerge && pullRequest.isUnreviewed { return "Ready to merge · Not reviewed" }
        return headline.label
    }

    /// The row's group, from its headline: the headline already ranks what a pull request needs, so the group follows
    /// it rather than read GitHub's facts a second time. A draft that needs action (failed checks, conflicts, changes
    /// requested or pushed but not re-requested) stays in Needs action; any other draft is in Drafts, whatever its
    /// review or checks say.
    /// - Parameter isTeamReviewRequest: the review request reached you only through a team; read for "Review
    ///   requested" alone.
    public static func group(_ headline: Headline, isDraft: Bool, isTeamReviewRequest: Bool = false) -> PullRequestGroup {
        switch headline {
        case .merged: return .recentlyMerged
        case .reviewRequested: return isTeamReviewRequest ? .needsYourTeamsReview : .needsYourReview
        case .conflicts, .checksFailed, .newComment, .changesPushed, .changesRequested, .feedback, .noReviewer:
            return .needsAction
        default: break
        }
        if isDraft { return .drafts }
        // Running or cancelled checks, a review still to come, or mergeability not yet known (`.open`).
        return headline == .readyToMerge ? .readyToMerge : .waiting
    }
}
