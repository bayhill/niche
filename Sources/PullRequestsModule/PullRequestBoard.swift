import Foundation

/// One row on the page or in the widget.
public struct PullRequestRow: Identifiable, Equatable, Sendable {
    public var pullRequest: PullRequest
    public var headline: Headline
    /// Something new on it since you last opened it from its row (`PullRequestTracker.unread`): a blue dot at the
    /// start of the row.
    public var isUnread: Bool

    public var id: String { pullRequest.id }
    /// The words under the title, which VoiceOver reads too (`PullRequestStatus.label`).
    public var label: String { PullRequestStatus.label(headline, for: pullRequest) }
    /// What VoiceOver reads for the row: "Unread" first when it is, as Mail says it, then the title, where it is and
    /// the words under the title.
    public var accessibilityLabel: String {
        (isUnread ? "Unread, " : "") + "\(pullRequest.title), \(pullRequest.reference), \(label)"
    }
    public var group: PullRequestGroup {
        PullRequestStatus.group(headline, isDraft: pullRequest.isDraft, isTeamReviewRequest: pullRequest.isTeamReviewRequest)
    }
}

/// One group on the page: its rows, most urgent first.
public struct PullRequestSection: Identifiable, Equatable, Sendable {
    public var group: PullRequestGroup
    public var rows: [PullRequestRow]

    public var id: PullRequestGroup { group }

    /// The heading's count: every row in the group.
    public var countText: String { "\(rows.count)" }

    /// What VoiceOver reads for the heading: "Needs your review, 2".
    public var accessibilityLabel: String { "\(group.title), \(rows.count)" }
}

/// Builds the page's groups from what the tracker holds. Pure.
public enum PullRequestBoard {
    /// How long a merged pull request stays in Recently merged, from its `mergedAt`: a rolling day.
    public static let recentlyMergedWindow: TimeInterval = 24 * 60 * 60

    /// The groups in `PullRequestGroup`'s order; an empty group is left out. In a group: checks running first, then
    /// the most recently changed; in Recently merged the newest merge first, and only those merged within
    /// `recentlyMergedWindow` of `now`. A pull request in both searches shows once, as yours; one of yours in To review
    /// alone (yours turned off) is not shown as a review request. A row is unread as the tracker says.
    public static func sections(_ tracker: PullRequestTracker, now: Date) -> [PullRequestSection] {
        let unread = tracker.unread
        let authored = tracker.lists[.authored] ?? []
        let yours = Set(authored.map(\.id))
        let viewer = tracker.viewer ?? ""
        let toReview = (tracker.lists[.toReview] ?? []).filter { !yours.contains($0.id) && !$0.isAuthored(by: viewer) }
        let open = toReview.map { row($0, .toReview, unread, comments: []) }
            + authored.map { row($0, .authored, unread, comments: tracker.unreadComments) }
        let cutoff = now.addingTimeInterval(-recentlyMergedWindow)
        let merged = tracker.merged.filter { $0.mergedAt >= cutoff }.sorted { $0.mergedAt > $1.mergedAt }.map { merged in
            PullRequestRow(pullRequest: merged.pullRequest, headline: .merged, isUnread: unread.contains(merged.id))
        }
        let rows = open.sorted(by: order) + merged
        return PullRequestGroup.allCases.compactMap { group in
            let inGroup = rows.filter { $0.group == group }
            return inGroup.isEmpty ? nil : PullRequestSection(group: group, rows: inGroup)
        }
    }

    /// The groups for the Home widget: Recently merged is left out at every size, as a widget among others is for
    /// what is open; the tab keeps it.
    public static func homeSections(_ sections: [PullRequestSection]) -> [PullRequestSection] {
        sections.filter { $0.group != .recentlyMerged }
    }

    /// "Showing 30 of 42 of yours": what the page says when a search was cut at 30, as the groups cannot say which
    /// of them the rest would join; `nil` when every one is shown.
    public static func cutText(_ tracker: PullRequestTracker) -> String? {
        let parts = PullRequestList.allCases.reversed().compactMap { list -> String? in
            let shown = tracker.lists[list]?.count ?? 0
            guard let total = tracker.totals[list], total > shown else { return nil }
            return "\(shown) of \(total) \(list == .authored ? "of yours" : "review requests")"
        }
        return parts.isEmpty ? nil : "Showing " + parts.joined(separator: " and ")
    }

    private static func row(
        _ pullRequest: PullRequest, _ list: PullRequestList, _ unread: Set<String>, comments: Set<String>
    ) -> PullRequestRow {
        PullRequestRow(
            pullRequest: pullRequest,
            headline: PullRequestStatus.headline(pullRequest, in: list, unreadComment: comments.contains(pullRequest.id)),
            isUnread: unread.contains(pullRequest.id)
        )
    }

    private static func order(_ a: PullRequestRow, _ b: PullRequestRow) -> Bool {
        let (ra, rb) = (a.headline == .checksRunning, b.headline == .checksRunning)
        if ra != rb { return ra }
        if a.pullRequest.updatedAt != b.pullRequest.updatedAt { return a.pullRequest.updatedAt > b.pullRequest.updatedAt }
        return a.id < b.id
    }

    /// Whether an answer has each list that was asked for. One asked for but `nil` (GraphQL's `errors` beside a
    /// search that came back `null`) is a failed round, not a list switched off.
    public static func answersWhatWasAsked(_ snapshot: PullRequestSnapshot, authored: Bool, toReview: Bool) -> Bool {
        (!authored || snapshot.authored != nil) && (!toReview || snapshot.toReview != nil)
    }

    /// One of yours with checks running: the loop asks again sooner. Only yours: a row you are asked to review says
    /// "Review requested" whatever its checks do, so asking every minute for them would change nothing on screen,
    /// and in a busy organisation some review request nearly always has checks running, which would keep the loop
    /// at a minute and off the notifications feed for good.
    public static func hasRunningChecks(_ tracker: PullRequestTracker) -> Bool {
        (tracker.lists[.authored] ?? []).contains { $0.checks == .running }
    }
}

/// How long the loop waits before it asks again. Pure.
public enum PullRequestSchedule {
    /// After failed rounds in a row: 1, 2, 4 and 8 minutes, then every 15.
    static let backoff: [Duration] = [.seconds(60), .seconds(120), .seconds(240), .seconds(480), .seconds(900)]
    /// Below this many GraphQL points left, the loop waits for the budget to reset.
    static let lowBudget = 200

    /// - Parameters:
    ///   - failures: rounds in a row that failed (a time-out, an unreadable answer); zero after a success.
    ///   - waitingOnGh: gh is missing or signed out; the panel opening asks again at once.
    ///   - lowPower: Low Power Mode, which holds the loop at `idle`.
    ///   - checksRunning: a listed pull request has checks running.
    public static func wait(
        failures: Int, waitingOnGh: Bool, lowPower: Bool, checksRunning: Bool, rateLimit: RateLimit?, now: Date,
        active: Duration, idle: Duration
    ) -> Duration {
        if failures > 0 { return backoff[min(failures, backoff.count) - 1] }
        if waitingOnGh { return idle }
        let usual = checksRunning && !lowPower ? active : idle
        if let rateLimit, rateLimit.remaining < lowBudget, let reset = rateLimit.resetAt, reset > now {
            let untilReset = Duration.seconds(Int(reset.timeIntervalSince(now).rounded(.up)))
            return max(usual, untilReset)
        }
        return usual
    }
}
