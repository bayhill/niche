import Foundation
import NotchCore

/// One change to one pull request between two answers. Some are said beside the notch; the rest only mark the row.
public struct PullRequestEvent: Sendable, Equatable {
    /// Ranked: when several happen to one pull request in one round, the highest speaks for it.
    public enum Kind: Int, Sendable, Comparable, CaseIterable {
        // Mark the row only, if that.
        case botComment, fellBehind, draftChanged, checksStarted, newCommits, reviewed, firstSeen
        // Good news, beside the notch for a few seconds.
        case comment, closed, merged, checksPassed, approved
        // Asks something of you, beside the notch for longer.
        case readyToMerge, reviewRequested, conflicts, checksFailed, changesRequested

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }

        /// Said beside the notch, not only marked on the row.
        public var announces: Bool { self >= .comment }
        public var needsYou: Bool { self >= .readyToMerge }
        /// Something happened on the pull request that you have not seen since you last opened it: its row is unread
        /// (`PullRequestTracker.unread`). Not what you did yourself or what only GitHub worked out: a pull request of
        /// yours first seen, checks starting, a draft turned ready, a base that moved on, conflicts, a bot's comment.
        public var marksUnread: Bool {
            switch self {
            case .comment, .reviewed, .approved, .changesRequested, .newCommits, .checksPassed, .checksFailed,
                 .readyToMerge, .reviewRequested, .merged, .closed:
                true
            case .botComment, .fellBehind, .draftChanged, .checksStarted, .firstSeen, .conflicts:
                false
            }
        }

        /// The headline this event leaves its pull request with, when it names one: the wing's mark for a pull
        /// request with no row to read it from.
        var headline: Headline? {
            switch self {
            case .merged: .merged
            case .comment: .newComment
            case .readyToMerge: .readyToMerge
            case .reviewRequested: .reviewRequested
            case .conflicts: .conflicts
            case .checksFailed: .checksFailed
            case .changesRequested: .changesRequested
            default: nil
            }
        }

        /// The words beside the notch.
        public var label: String {
            switch self {
            case .botComment, .comment: "New comment"
            case .newCommits: "New commits"
            case .reviewed: "Reviewed"
            case .fellBehind: "Behind its base"
            case .draftChanged: "Draft changed"
            case .checksStarted: "Checks running"
            case .firstSeen: "New"
            case .closed: "Closed"
            case .merged: "Merged"
            case .checksPassed: "Checks passed"
            case .approved: "Approved"
            case .readyToMerge: "Ready to merge"
            case .reviewRequested: "Review requested"
            case .conflicts: "Conflicts"
            case .checksFailed: "Checks failed"
            case .changesRequested: "Changes requested"
            }
        }
    }

    public var kind: Kind
    /// The pull request as it is now; for one that left the lists, as it was last seen.
    public var pullRequest: PullRequest

    public init(_ kind: Kind, _ pullRequest: PullRequest) { self.kind = kind; self.pullRequest = pullRequest }
}

/// Remembers the last answer for each list and turns the next one into events. A value, so it is tested without a
/// clock or a process, in the way Builds' `CompletionTracker` is.
///
/// The first answer for a list after launch, after its switch is turned on, or after `gh` changes account is a
/// baseline and says nothing. What changed while Niche was closed is worked out beside it, from the minimal memory on
/// disk (`PullRequestRecall`); the tracker itself is never saved.
public struct PullRequestTracker: Sendable, Equatable {
    /// The account the baselines belong to.
    public private(set) var viewer: String?
    /// Each list's pull requests as last seen, in the search's order, with those kept for one more round (the lookup
    /// failed, or the search missed one of yours). A list with no baseline yet is absent.
    public private(set) var lists: [PullRequestList: [PullRequest]] = [:]
    /// Each list's `issueCount` from the last answer.
    public private(set) var totals: [PullRequestList: Int] = [:]
    /// Yours that were merged, in the order they were seen to merge, until a day has passed (`dropMerged(before:)`).
    /// One closed without merging is never listed; closed by someone else, it is still announced.
    public private(set) var merged: [MergedPullRequest] = []
    /// Per pull request, the time of the newest comment or review already accounted for. A time rather than an id,
    /// so a deleted comment or one that scrolled past the last ten never reads as new.
    private var commentsUpTo: [String: Date] = [:]
    /// Yours with a comment from a person other than you that has not been seen: in Needs action, headed "New comment",
    /// until `markCommentsRead()`. A bot's comment only marks the row; a review that approved or asked for changes
    /// shows as that.
    public private(set) var unreadComments: Set<String> = []
    /// The pull requests with something new on them (`PullRequestEvent.Kind.marksUnread`) since you last opened one
    /// from its row (`markRead(_:)`): a blue dot at the start of the row. A first answer marks none; a relaunch takes
    /// them back from the memory (`restore(from:)`).
    public private(set) var unread: Set<String> = []
    /// Per pull request, the commit whose failed checks were already said or first seen failed.
    private var failedCommits: [String: String] = [:]
    /// Review requests already seen, newest last, at most `seenRequestsLimit`, so one that leaves To review and comes
    /// back is not announced again: search can miss one for a round, and with more than 30 requests they move in and
    /// out of the first 30. Kept on disk with the memory (ids and GitHub's times only), and never dropped when one
    /// leaves the list, as coming back is the case it is for.
    public private(set) var seenRequests: [SeenRequest] = []
    /// The pull requests missing from the last answer and kept for that one round. Missing again, they go quietly: a
    /// row the search no longer returns (more than 30 open) would otherwise stay forever, frozen as last seen.
    private var heldOver: Set<String> = []

    public init() {}

    /// A review request as last seen: its pull request, and when you last reviewed it, from its timeline. One that
    /// comes back after you reviewed it since is asked again, and new; one that comes back without is the same
    /// request. (A memory from before kept your comments' times too: those only ever hold an old request back.)
    public struct SeenRequest: Codable, Sendable, Equatable {
        public var id: String
        public var yoursUpTo: Date?

        public init(id: String, yoursUpTo: Date?) { self.id = id; self.yoursUpTo = yoursUpTo }
    }

    /// How many review requests `seenRequests` keeps: more than a search ever lists, few enough to stay small.
    public static let seenRequestsLimit = 200

    /// Whether a pull request in To review is a request not seen before: never seen, or seen before you last
    /// reviewed it, which took the old request away. A plain comment does not: the request stands, so a row that drops
    /// out of the search for a round and comes back after one is the same request.
    public static func isNewRequest(_ pr: PullRequest, seen: SeenRequest?, viewer: String) -> Bool {
        guard let seen else { return true }
        let since = seen.yoursUpTo ?? .distantPast
        return pr.comments.contains { $0.isReview && $0.author.lowercased() == viewer.lowercased() && $0.at > since }
    }

    /// The pull requests with a baseline that are not in the new answer's list: these are looked up, to tell
    /// merged from closed from no longer yours to review.
    public func missing(in snapshot: PullRequestSnapshot) -> [String] {
        var ids: [String] = []
        for list in PullRequestList.allCases {
            guard snapshot.viewer == viewer, let old = lists[list], let page = snapshot[list] else { continue }
            let present = Set(page.pullRequests.map(\.id))
            ids += old.map(\.id).filter { !present.contains($0) && !ids.contains($0) }
        }
        return ids
    }

    /// Takes the new answer as the baseline and returns what changed since the last.
    /// - Parameter left: the lookup of `missing(in:)`; `nil` when it failed, which keeps those rows one more round
    ///   rather than guess.
    /// - Returns: at most one event per pull request, the highest-ranked.
    public mutating func observe(_ snapshot: PullRequestSnapshot, left: [LeftPullRequest]?) -> [PullRequestEvent] {
        if viewer != snapshot.viewer {
            self = PullRequestTracker()
            viewer = snapshot.viewer
        }
        let me = snapshot.viewer
        let outcomes = Dictionary((left ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let before = lists
        let stillListed = Set(PullRequestList.allCases.flatMap { snapshot[$0]?.pullRequests.map(\.id) ?? [] })
        var events: [PullRequestEvent] = []
        var held: Set<String> = []
        for list in PullRequestList.allCases {
            guard let page = snapshot[list] else {
                lists[list] = nil
                totals[list] = nil
                continue
            }
            let old = before[list]
            let oldByID = Dictionary((old ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let known = before.values.joined()
            let current = page.pullRequests.map { pr in
                pr.keepingKnownMergeable(from: oldByID[pr.id] ?? known.first { $0.id == pr.id })
            }
            totals[list] = page.total
            guard let old else {
                current.forEach { remember($0) }
                if list == .toReview { current.forEach { noteRequest($0, viewer: me) } }
                lists[list] = current
                continue
            }

            for pr in current {
                if let previous = oldByID[pr.id] {
                    // Yours that the review search returns too (a request to your own team) is read as yours alone.
                    let kinds = list == .authored ? changes(from: previous, to: pr, viewer: me)
                        : pr.isAuthored(by: me) ? [] : reviewChanges(from: previous, to: pr)
                    if let kind = kinds.max() { events.append(PullRequestEvent(kind, pr)) }
                    if kinds.contains(where: \.marksUnread) { unread.insert(pr.id) }
                } else if list == .toReview {
                    // Your own pull request is never a review request of yours, whatever the search returns; nor is
                    // one already seen, back after the search missed it.
                    let seen = seenRequests.first { $0.id == pr.id }
                    if !pr.isAuthored(by: me), Self.isNewRequest(pr, seen: seen, viewer: me) {
                        events.append(PullRequestEvent(.reviewRequested, pr))
                        unread.insert(pr.id)
                    }
                } else {
                    events.append(PullRequestEvent(.firstSeen, pr))
                }
                remember(pr)
                if list == .toReview { noteRequest(pr, viewer: me) }
            }

            var kept = current
            let present = Set(current.map(\.id))
            /// Kept for this round, unless it was kept for the last one too: then it goes quietly.
            func holdOver(_ pr: PullRequest) {
                if heldOver.contains(pr.id) {
                    if !stillListed.contains(pr.id) { forget(pr.id) }
                } else {
                    kept.append(pr)
                    held.insert(pr.id)
                }
            }
            for pr in old where !present.contains(pr.id) {
                guard left != nil else { holdOver(pr); continue }
                let found = outcomes[pr.id]
                switch found?.outcome {
                case .open where list == .authored:
                    holdOver(pr)
                case .merged(let by) where list == .authored:
                    finish(pr, mergedAt: found?.mergedAt)
                    if by != me {
                        events.append(PullRequestEvent(.merged, pr))
                        unread.insert(pr.id)
                    }
                case .closed(let by) where list == .authored:
                    forget(pr.id)
                    if by != me { events.append(PullRequestEvent(.closed, pr)) }
                default:
                    // Left To review, or GitHub no longer resolves it: it just goes.
                    if !stillListed.contains(pr.id) { forget(pr.id) }
                }
            }
            lists[list] = kept
        }
        heldOver = held
        // Yours merged in the last day, as the search found them: quiet rows, never news. One the lookup already
        // finished is not added twice.
        for found in snapshot.merged ?? [] where !merged.contains(where: { $0.id == found.id }) {
            merged.append(found)
        }
        // A row no longer shown has nothing left to read: a list switched off, one that went quietly.
        unread.formIntersection(listedIDs)
        return Self.strongest(events)
    }

    /// Drops a list's baseline, so its next answer is silent: its switch was turned off or on. Turning yours off
    /// also empties Recently merged, which is yours.
    public mutating func reset(_ list: PullRequestList) {
        lists[list] = nil
        totals[list] = nil
        if list == .authored { merged = [] }
        unread.formIntersection(listedIDs)
    }

    /// The rows were seen: their comments are read, and each goes back to its own group and headline. The rows stay
    /// unread until opened.
    public mutating func markCommentsRead() { unreadComments = [] }

    /// The pull request was opened from its row: nothing on it is new any more.
    public mutating func markRead(_ id: String) {
        unread.remove(id)
        unreadComments.remove(id)
    }

    /// Marks these pull requests unread, those listed or recently merged: what changed while Niche was closed
    /// (`PullRequestRecall`), and the sample's.
    public mutating func markUnread(_ ids: Set<String>) {
        unread.formUnion(ids.intersection(listedIDs))
    }

    /// Every pull request listed or in Recently merged.
    var listedIDs: Set<String> { Set(lists.values.joined().map(\.id) + merged.map(\.id)) }

    /// Forgets the pull requests merged before `cutoff`: they have left Recently merged.
    public mutating func dropMerged(before cutoff: Date) {
        merged.removeAll { $0.mergedAt < cutoff }
        unread.formIntersection(listedIDs)
    }

    // MARK: Deciding

    /// A pull request you are asked to review that stayed in the list: new commits on it mark it unread, quietly.
    /// The rest is the author's business, and its row says "Review requested" whatever happens.
    private func reviewChanges(from old: PullRequest, to new: PullRequest) -> [PullRequestEvent.Kind] {
        !old.headCommit.isEmpty && !new.headCommit.isEmpty && old.headCommit != new.headCommit ? [.newCommits] : []
    }

    /// The changes to one pull request of yours that stayed in the list; the highest-ranked speaks for it. Its new
    /// commits are not among them: on yours, they are most likely your own.
    private mutating func changes(from old: PullRequest, to new: PullRequest, viewer: String) -> [PullRequestEvent.Kind] {
        var kinds: [PullRequestEvent.Kind] = []
        // Once per commit: a re-run that fails again is quiet; a new commit that fails speaks again.
        if new.checks == .failed, failedCommits[new.id] != new.headCommit { kinds.append(.checksFailed) }
        if new.checks == .passed, old.checks == .running || old.checks == .failed { kinds.append(.checksPassed) }
        if new.checks == .running, old.checks != .running { kinds.append(.checksStarted) }
        if new.review == .changesRequested, old.review != .changesRequested { kinds.append(.changesRequested) }
        if new.review == .approved, old.review != .approved { kinds.append(.approved) }
        let (was, now) = (PullRequestStatus.headline(old, in: .authored), PullRequestStatus.headline(new, in: .authored))
        // Not when GitHub had not yet worked out `mergeable`: the first value it settles on is no news. Nor from "No
        // reviewer yet" without an approval: a comment-only review, or a timeline grown past what is read, only means
        // it can no longer be said that no one reviewed; it was as ready before.
        if now == .readyToMerge, was != .readyToMerge, old.mergeable != .unknown, was != .noReviewer || new.review == .approved {
            kinds.append(.readyToMerge)
        }
        if old.mergeable == .mergeable, new.mergeable == .conflicting { kinds.append(.conflicts) }
        if old.isDraft != new.isDraft { kinds.append(.draftChanged) }
        if new.isBehind, !old.isBehind { kinds.append(.fellBehind) }
        let since = commentsUpTo[new.id] ?? .distantPast
        let fresh = new.comments.filter { $0.at > since && $0.author != viewer }
        // A review that approved or asked for changes speaks as its state, above; only what a person wrote as a
        // comment (a review that only commented included) is "New comment".
        if fresh.contains(where: { !$0.isBot && !$0.isVerdict }) {
            kinds.append(.comment)
            unreadComments.insert(new.id)
        } else if fresh.contains(where: { !$0.isBot }) {
            // A person's approval or request for changes that left the review's state as it was (a second approval):
            // nothing to say, but something to read.
            kinds.append(.reviewed)
        } else if !fresh.isEmpty {
            kinds.append(.botComment)
        }
        return kinds
    }

    private mutating func remember(_ pr: PullRequest) {
        if let newest = pr.comments.map(\.at).max() {
            commentsUpTo[pr.id] = max(commentsUpTo[pr.id] ?? .distantPast, newest)
        }
        if pr.checks == .failed { failedCommits[pr.id] = pr.headCommit }
    }

    /// Notes a review request as seen now, newest last, keeping at most `seenRequestsLimit`.
    private mutating func noteRequest(_ pr: PullRequest, viewer: String) {
        let earlier = seenRequests.first { $0.id == pr.id }?.yoursUpTo
        let yours = pr.comments.filter { $0.isReview && $0.author.lowercased() == viewer.lowercased() }.map(\.at).max()
        seenRequests.removeAll { $0.id == pr.id }
        seenRequests.append(SeenRequest(id: pr.id, yoursUpTo: [earlier, yours].compactMap { $0 }.max()))
        if seenRequests.count > Self.seenRequestsLimit { seenRequests.removeFirst(seenRequests.count - Self.seenRequestsLimit) }
    }

    /// Takes what the memory carries over a relaunch, when it is this account's: the review requests seen before, as
    /// the first answer after one is a baseline and a request it missed that comes back later is still not new; and
    /// the rows that were unread, those still listed.
    public mutating func restore(from memory: PullRequestMemory) {
        guard let viewer, memory.account == PullRequestMemory.accountHash(viewer) else { return }
        let listed = Set(seenRequests.map(\.id))
        seenRequests = (memory.requests ?? []).filter { !listed.contains($0.id) } + seenRequests
        if seenRequests.count > Self.seenRequestsLimit { seenRequests.removeFirst(seenRequests.count - Self.seenRequestsLimit) }
        markUnread(Set(memory.unread ?? []))
    }

    /// - Parameter mergedAt: when GitHub says it was merged; without that, its last update as last seen.
    private mutating func finish(_ pr: PullRequest, mergedAt: Date?) {
        merged.removeAll { $0.id == pr.id }
        merged.append(MergedPullRequest(pullRequest: pr, mergedAt: mergedAt ?? pr.updatedAt))
        forget(pr.id)
    }

    private mutating func forget(_ id: String) {
        unread.remove(id)
        unreadComments.remove(id)
        commentsUpTo[id] = nil
        failedCommits[id] = nil
    }

    /// One event per pull request: the highest-ranked. A pull request in both lists speaks once.
    private static func strongest(_ events: [PullRequestEvent]) -> [PullRequestEvent] {
        var best: [String: PullRequestEvent] = [:]
        var order: [String] = []
        for event in events {
            let id = event.pullRequest.id
            if let current = best[id] {
                if event.kind > current.kind { best[id] = event }
            } else {
                best[id] = event
                order.append(id)
            }
        }
        return order.compactMap { best[$0] }
    }
}

/// What is said beside the notch after one round.
public struct PullRequestAnnouncement: Sendable, Equatable {
    /// The glyph beside the notch: a row's own mark, which it flies into, or a plain symbol for a summary.
    enum Glyph: Sendable, Equatable {
        case mark(HeadlineMark)
        case symbol(String, TintRole)

        var activityGlyph: ActivityGlyph {
            switch self {
            case .mark(let mark):
                switch mark.shape {
                case .symbol(let name): .symbol(name, tint: mark.tint.role)
                case .dot: .symbol("circle.fill", tint: mark.tint.role, pulse: true)
                }
            case .symbol(let name, let tint): .symbol(name, tint: tint)
            }
        }
    }

    /// The pull request it is about, whose mark is the hero; `nil` for a summary of several.
    public var pullRequestID: String?
    var glyph: Glyph
    public var leadingText: String?
    public var trailingText: String
    /// Something asks something of you: it stays longer.
    public var needsYou: Bool
    public var accessibilityLabel: String
}

/// From a round's events to at most one announcement: rank, fold, word. Pure.
public enum PullRequestDigest {
    /// - Parameters:
    ///   - gap: the last good round is long ago, or the Mac just woke: whatever changed is folded into one summary.
    ///   - showTitles: off, a count stands where the title would, for a shared screen.
    ///   - headlines: the rows' headlines by pull request id, so the glyph is the mark of the row it flies into.
    public static func announcement(
        for events: [PullRequestEvent], gap: Bool, showTitles: Bool, headlines: [String: Headline] = [:]
    ) -> PullRequestAnnouncement? {
        let said = events.filter(\.kind.announces).sorted { a, b in
            if a.kind.needsYou != b.kind.needsYou { return a.kind.needsYou }
            if a.kind != b.kind { return a.kind > b.kind }
            return a.pullRequest.updatedAt > b.pullRequest.updatedAt
        }
        guard let top = said.first else { return nil }
        let needsYou = top.kind.needsYou
        let count = Self.count(said.count)
        if gap {
            return PullRequestAnnouncement(
                pullRequestID: said.count == 1 ? top.pullRequest.id : nil,
                glyph: .symbol("arrow.triangle.pull", needsYou ? .warning : .primary), leadingText: count, trailingText: "Updated", needsYou: needsYou,
                accessibilityLabel: "\(count) updated"
            )
        }
        let pr = top.pullRequest
        let glyph = Self.glyph(top.kind, headline: headlines[pr.id])
        if said.count == 1 {
            return PullRequestAnnouncement(
                pullRequestID: pr.id, glyph: glyph,
                leadingText: showTitles ? pr.title : count, trailingText: top.kind.label, needsYou: needsYou,
                accessibilityLabel: showTitles
                    ? "\(top.kind.label): \(pr.title), \(pr.reference)" : "\(top.kind.label) on a pull request"
            )
        }
        return PullRequestAnnouncement(
            pullRequestID: pr.id, glyph: glyph, leadingText: count,
            trailingText: top.kind.label, needsYou: needsYou,
            accessibilityLabel: "\(count) changed. \(top.kind.label)" + (showTitles ? ": \(pr.title)" : "")
        )
    }

    /// "1 pull request", "3 pull requests".
    static func count(_ n: Int) -> String { n == 1 ? "1 pull request" : "\(n) pull requests" }

    /// The wing's glyph: the mark of the row it flies into, from the row's headline, else the one the event leaves.
    /// A pull request closed by someone else has neither, and gets a grey ring with a cross.
    static func glyph(_ kind: PullRequestEvent.Kind, headline: Headline?) -> PullRequestAnnouncement.Glyph {
        if let headline = headline ?? kind.headline { return .mark(headline.mark) }
        return .symbol(kind == .closed ? "xmark.circle" : "arrow.triangle.pull", .secondary)
    }
}
