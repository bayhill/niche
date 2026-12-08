import Foundation
import Testing
@testable import PullRequestsModule

/// From answers to events. Each "silent" case sits beside the same case with one thing changed that does speak, so a
/// tracker that never says anything fails here.
@Suite struct TrackerTests {
    typealias Kind = PullRequestEvent.Kind

    /// Observes each answer in turn (every lookup answering `left`) and returns the kinds of the last one's events.
    private func kinds(_ answers: [PullRequestSnapshot], left: [LeftPullRequest]? = []) -> [Kind] {
        var tracker = PullRequestTracker()
        var last: [PullRequestEvent] = []
        for answer in answers { last = tracker.observe(answer, left: left) }
        return last.map(\.kind)
    }

    private func yours(_ prs: PullRequest...) -> PullRequestSnapshot { snapshot(authored: prs) }

    @Test func theFirstAnswerIsSilent() {
        #expect(kinds([yours(makePR(checks: .failed, review: .changesRequested, mergeable: .conflicting))]).isEmpty)
        #expect(kinds([snapshot(authored: [makePR(1)], toReview: [makePR(2)])]).isEmpty)
        // The same pull request, failing after a first answer that saw it running, speaks.
        #expect(kinds([yours(makePR(checks: .running)), yours(makePR(checks: .failed))]) == [.checksFailed])
    }

    @Test func failedChecksSpeakOncePerCommit() {
        let running = makePR(checks: .running, head: "a")
        let failedA = makePR(checks: .failed, head: "a")
        #expect(kinds([yours(running), yours(failedA)]) == [.checksFailed])
        // A re-run on the same commit that fails again is quiet.
        #expect(kinds([yours(running), yours(failedA), yours(running), yours(failedA)]) == [])
        // A new commit that fails speaks again, whether or not it was seen running.
        #expect(kinds([yours(running), yours(failedA), yours(makePR(checks: .failed, head: "b"))]) == [.checksFailed])
        // First seen failed: a re-run that fails again on that commit is quiet, a new commit is not.
        #expect(kinds([yours(failedA), yours(running), yours(failedA)]) == [])
        #expect(kinds([yours(failedA), yours(running), yours(makePR(checks: .failed, head: "b"))]) == [.checksFailed])
    }

    /// Cancelled runs (GitHub's `FAILURE` with only a cancellation) say nothing, and are not a pass either.
    @Test func cancelledChecksAreQuiet() {
        #expect(kinds([yours(makePR(checks: .running)), yours(makePR(checks: .cancelled))]) == [])
        #expect(kinds([yours(makePR(checks: .running)), yours(makePR(checks: .passed))]) == [.checksPassed])
    }

    @Test func checksPassedOnlyAfterRunningOrFailed() {
        #expect(kinds([yours(makePR(checks: .failed)), yours(makePR(checks: .passed))]) == [.checksPassed])
        #expect(kinds([yours(makePR(checks: .none)), yours(makePR(checks: .passed))]) == [])
        #expect(kinds([yours(makePR(checks: .passed)), yours(makePR(checks: .running))]) == [.checksStarted])
    }

    @Test func reviewsSpeak() {
        #expect(kinds([yours(makePR(review: .required)), yours(makePR(review: .changesRequested))]) == [.changesRequested])
        #expect(kinds([yours(makePR(checks: .running, review: .required)), yours(makePR(checks: .running, review: .approved))]) == [.approved])
        #expect(kinds([yours(makePR(review: .changesRequested)), yours(makePR(review: .changesRequested))]) == [])
    }

    /// Acting on changes requested is the author's own doing, and quiet; another round of changes speaks again.
    @Test func reReviewIsQuietAnotherRoundSpeaks() {
        let asked = yours(makePR(review: .changesRequested))
        let pushed = yours(makePR(review: .changesPushed, head: "b"))
        let waiting = yours(makePR(review: .reReviewRequested, head: "b", pending: 1))
        #expect(kinds([asked, waiting]) == [], "re-requested")
        #expect(kinds([asked, pushed]) == [], "pushed")
        #expect(kinds([asked, pushed, waiting]) == [], "pushed, then re-requested")
        #expect(kinds([asked, waiting, yours(makePR(review: .changesRequested, head: "b"))]) == [.changesRequested])
        #expect(kinds([asked, pushed, yours(makePR(review: .changesRequested, head: "b"))]) == [.changesRequested])
    }

    /// Approved and passing at once is one "Ready to merge", not two events.
    @Test func readyToMergeReplacesApprovedAndPassed() {
        #expect(kinds([yours(makePR(checks: .running, review: .required)), yours(makePR(checks: .passed, review: .approved))]) == [.readyToMerge])
        #expect(kinds([yours(makePR(checks: .passed, review: .required)), yours(makePR(checks: .passed, review: .approved))]) == [.readyToMerge])
        #expect(kinds([yours(makePR(checks: .passed, review: .approved)), yours(makePR(checks: .passed, review: .approved))]) == [])
    }

    /// From "No reviewer yet" to ready without an approval (a comment-only review, or a timeline grown past what is
    /// read) is no news: it was as ready before. An approval still speaks.
    @Test func leavingNoReviewerYetIsNotReadyNews() {
        let unreviewed = yours(makePR(review: .required, unreviewed: true))
        #expect(kinds([unreviewed, yours(makePR(review: .none))]) == [])
        #expect(kinds([unreviewed, yours(makePR(review: .approved))]) == [.readyToMerge])
        // Asking for a review, or that request going, is your own doing: quiet.
        #expect(kinds([unreviewed, yours(makePR(review: .required, pending: 1, unreviewed: true))]) == [])
        #expect(kinds([yours(makePR(review: .required, pending: 1, unreviewed: true)), unreviewed]) == [])
    }

    /// GitHub works `mergeable` out lazily: "unknown" is never a change, either way.
    /// Unblocked (a conversation resolved, a required check added and passed), it is ready, and says so; blocked
    /// while GitHub works the merge out again, it says nothing.
    @Test func unblockedIsReadyNews() {
        let blocked = yours(makePR(review: .approved, isBlocked: true))
        #expect(kinds([blocked, yours(makePR(review: .approved))]) == [.readyToMerge])
        #expect(kinds([blocked, yours(makePR(review: .approved, mergeable: .unknown))]) == [])
    }

    /// A review request is said once. One that leaves To review while still open (search missed it, or it moved out
    /// of the first 30) and comes back is the same request, baseline or not; one that comes back after you reviewed
    /// it was asked again, and is new.
    @Test func aReviewRequestIsAnnouncedOnce() {
        let theirs = makePR(2, author: "sam")
        let open = [LeftPullRequest(id: "PR_2", outcome: .open)]
        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(toReview: []), left: [])
        #expect(tracker.observe(snapshot(toReview: [theirs]), left: []).map(\.kind) == [.reviewRequested])
        #expect(tracker.observe(snapshot(toReview: []), left: open).isEmpty)
        #expect(tracker.lists[.toReview]?.isEmpty == true, "gone at once, as before")
        #expect(tracker.observe(snapshot(toReview: [theirs]), left: []).isEmpty, "back: not said again")

        // In the baseline, and missed for a round after it.
        var baseline = PullRequestTracker()
        _ = baseline.observe(snapshot(toReview: [theirs]), left: [])
        _ = baseline.observe(snapshot(toReview: []), left: open)
        #expect(baseline.observe(snapshot(toReview: [theirs]), left: []).isEmpty)

        // You only commented, it was missed for a round, and came back: a comment leaves the request standing.
        let commented = makePR(2, author: "sam", comments: [comment("c1", by: "you", minute: 3)])
        _ = baseline.observe(snapshot(toReview: []), left: open)
        #expect(baseline.observe(snapshot(toReview: [commented]), left: []).isEmpty, "a comment is not a review")

        // You reviewed it (a review that only commented is one), it left, and you were asked again: new.
        let reviewed = makePR(2, author: "sam", comments: [comment("c1", by: "you", minute: 3), comment("r1", by: "you", minute: 5, review: true)])
        _ = baseline.observe(snapshot(toReview: []), left: open)
        #expect(baseline.observe(snapshot(toReview: [reviewed]), left: []).map(\.kind) == [.reviewRequested])
        // Missed again with nothing more from you: the same request.
        _ = baseline.observe(snapshot(toReview: []), left: open)
        #expect(baseline.observe(snapshot(toReview: [reviewed]), left: []).isEmpty)
    }

    /// The requests remembered are the newest `seenRequestsLimit`.
    @Test func seenRequestsAreBounded() {
        var tracker = PullRequestTracker()
        let limit = PullRequestTracker.seenRequestsLimit
        for start in stride(from: 1, through: limit + 50, by: 50) {
            _ = tracker.observe(snapshot(toReview: (start..<start + 50).map { makePR($0, author: "sam") }), left: [])
        }
        #expect(tracker.seenRequests.count == limit)
        #expect(tracker.seenRequests.last?.id == "PR_\(limit + 50)")
        #expect(!tracker.seenRequests.contains { $0.id == "PR_1" }, "the oldest went first")
    }

    /// Unread: something new since the row was last opened. Each change below beside the same answer without it.
    @Test func whatMakesARowUnread() {
        func unread(_ answers: [PullRequestSnapshot], left: [LeftPullRequest] = []) -> Set<String> {
            var tracker = PullRequestTracker()
            for answer in answers { _ = tracker.observe(answer, left: left) }
            return tracker.unread
        }
        let base = makePR(1, checks: .running, review: .required)
        func yoursThen(_ pr: PullRequest) -> Set<String> { unread([yours(base), yours(pr)]) }
        #expect(yoursThen(base).isEmpty, "nothing changed")
        #expect(yoursThen(makePR(1, checks: .running, review: .required, comments: [comment("c1", by: "sam", minute: 1)])) == ["PR_1"], "a comment")
        #expect(yoursThen(makePR(1, checks: .running, review: .approved)) == ["PR_1"], "a review")
        #expect(yoursThen(makePR(1, checks: .running, review: .changesRequested)) == ["PR_1"])
        #expect(yoursThen(makePR(1, checks: .passed, review: .required)) == ["PR_1"], "checks passed")
        #expect(yoursThen(makePR(1, checks: .failed, review: .required)) == ["PR_1"], "checks failed")
        // A second approval leaves the state as it was, but is still something to read.
        let approved = makePR(1, review: .approved)
        #expect(unread([yours(approved), yours(makePR(1, review: .approved, comments: [comment("r1", by: "kim", minute: 1, verdict: true)]))]) == ["PR_1"])
        // Not: your own comment, a bot's, a new commit of yours, checks starting, conflicts, a draft turned ready.
        #expect(yoursThen(makePR(1, checks: .running, review: .required, comments: [comment("c1", by: "you", minute: 1)])).isEmpty)
        #expect(yoursThen(makePR(1, checks: .running, review: .required, comments: [comment("c1", by: "ci", minute: 1, bot: true)])).isEmpty)
        #expect(yoursThen(makePR(1, checks: .running, review: .required, head: "pushed")).isEmpty)
        #expect(unread([yours(makePR(1, checks: .passed)), yours(makePR(1, checks: .running))]).isEmpty)
        #expect(yoursThen(makePR(1, checks: .running, review: .required, mergeable: .conflicting)).isEmpty)
        #expect(yoursThen(makePR(1, checks: .running, review: .required, isDraft: true)).isEmpty)
        // One of yours first seen: you opened it.
        #expect(unread([yours(), yours(base)]).isEmpty)

        // Merged or closed by someone else; merged by you is not news.
        #expect(unread([yours(base), yours()], left: [LeftPullRequest(id: "PR_1", outcome: .merged(by: "sam"))]) == ["PR_1"])
        #expect(unread([yours(base), yours()], left: [LeftPullRequest(id: "PR_1", outcome: .merged(by: "you"))]).isEmpty)

        // To review: a new request, and new commits on one; its checks are the author's business.
        let theirs = makePR(2, author: "sam", head: "a")
        #expect(unread([snapshot(toReview: []), snapshot(toReview: [theirs])]) == ["PR_2"])
        #expect(unread([snapshot(toReview: [theirs]), snapshot(toReview: [makePR(2, author: "sam", head: "b")])]) == ["PR_2"])
        #expect(unread([snapshot(toReview: [theirs]), snapshot(toReview: [makePR(2, author: "sam", checks: .failed, head: "a")])]).isEmpty)
        // Yours in both searches (a request to your own team): your push is still yours.
        let mine = makePR(3, head: "a")
        #expect(unread([snapshot(authored: [mine], toReview: [mine]), snapshot(authored: [makePR(3, head: "b")], toReview: [makePR(3, head: "b")])]).isEmpty)
    }

    /// Unread goes with its row: a list switched off, a merge a day old.
    @Test func unreadGoesWithItsRow() {
        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(authored: [makePR(1)], toReview: []), left: [])
        _ = tracker.observe(snapshot(authored: [makePR(1, review: .approved)], toReview: [makePR(2, author: "sam")]), left: [])
        #expect(tracker.unread == ["PR_1", "PR_2"])
        tracker.reset(.toReview)
        #expect(tracker.unread == ["PR_1"])
        _ = tracker.observe(snapshot(authored: [makePR(1, review: .approved)], toReview: nil), left: [])
        _ = tracker.observe(snapshot(authored: []), left: [LeftPullRequest(id: "PR_1", outcome: .merged(by: "sam"), mergedAt: Date(timeIntervalSince1970: 0))])
        #expect(tracker.unread == ["PR_1"], "merged by someone else: unread in Recently merged")
        tracker.dropMerged(before: Date(timeIntervalSince1970: 1))
        #expect(tracker.unread.isEmpty)
    }

    /// The first answer is a baseline: nothing in it is unread, whatever state it is in.
    @Test func theFirstAnswerIsNotUnread() {
        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(
            authored: [makePR(1, checks: .failed, review: .changesRequested, comments: [comment("c1", by: "sam", minute: 1)])],
            toReview: [makePR(2, author: "sam")]
        ), left: [])
        #expect(tracker.unread.isEmpty)
    }

    /// Opening a row reads it, and its new comment with it; the rest stay unread. One that leaves the lists goes.
    @Test func openingARowReadsIt() {
        var tracker = PullRequestTracker()
        _ = tracker.observe(yours(makePR(1), makePR(2)), left: [])
        let said = [comment("c1", by: "sam", minute: 1)]
        _ = tracker.observe(yours(makePR(1, comments: said), makePR(2, review: .approved)), left: [])
        #expect(tracker.unread == ["PR_1", "PR_2"])
        #expect(tracker.unreadComments == ["PR_1"])
        tracker.markRead("PR_1")
        #expect(tracker.unread == ["PR_2"])
        #expect(tracker.unreadComments.isEmpty)
        // Seen on the page is not read.
        tracker.markCommentsRead()
        #expect(tracker.unread == ["PR_2"])
        _ = tracker.observe(yours(makePR(1, comments: said)), left: [LeftPullRequest(id: "PR_2", outcome: .closed(by: "you"))])
        #expect(tracker.unread.isEmpty)
    }

    @Test func anUnknownMergeableIsNoChange() {
        let ready = makePR(review: .approved, mergeable: .mergeable)
        #expect(kinds([yours(ready), yours(makePR(review: .approved, mergeable: .unknown)), yours(ready)]) == [])
        #expect(kinds([yours(ready), yours(makePR(review: .approved, mergeable: .unknown))]) == [])
        let conflicting = makePR(mergeable: .conflicting)
        #expect(kinds([yours(conflicting), yours(makePR(mergeable: .unknown)), yours(conflicting)]) == [])
        #expect(kinds([yours(makePR(mergeable: .mergeable)), yours(makePR(mergeable: .unknown)), yours(conflicting)]) == [.conflicts])
        #expect(kinds([yours(makePR(mergeable: .mergeable)), yours(conflicting)]) == [.conflicts])
        // Never known before: the first value it settles on is not news.
        #expect(kinds([yours(makePR(mergeable: .unknown)), yours(conflicting)]) == [])
        // Unknown in the first answer after launch, mergeable in the next: the row turns Ready to merge, quietly.
        #expect(kinds([yours(makePR(review: .approved, mergeable: .unknown)), yours(ready)]) == [])
        #expect(kinds([yours(makePR(review: .approved, mergeable: .unknown, isDraft: true)), yours(ready)]) == [.draftChanged])
    }

    @Test func commentsFromOthersSpeakYoursDoNotBotsMark() {
        let quiet = makePR(comments: [comment("c1", by: "sam", minute: 1)])
        func after(_ added: PullRequestComment) -> [Kind] {
            kinds([yours(quiet), yours(makePR(comments: [comment("c1", by: "sam", minute: 1), added]))])
        }
        #expect(after(comment("c2", by: "sam", minute: 2)) == [.comment])
        #expect(after(comment("c2", by: "you", minute: 2)) == [])
        #expect(after(comment("c2", by: "preview-bot", minute: 2, bot: true)) == [.botComment])
        #expect(!Kind.botComment.announces && Kind.comment.announces)
        // The newest comment deleted, or an old one scrolled past the last ten, is no news.
        #expect(kinds([yours(makePR(comments: [comment("c1", by: "sam", minute: 1), comment("c2", by: "kim", minute: 2)])), yours(quiet)]) == [])
    }

    /// A review that approved or asked for changes shows as that, not as "New comment"; one that only commented is
    /// a comment.
    @Test func aVerdictIsItsReviewNotAComment() {
        var tracker = PullRequestTracker()
        _ = tracker.observe(yours(makePR(1), makePR(2), makePR(3)), left: [])
        let events = tracker.observe(yours(
            makePR(1, review: .approved, comments: [comment("r1", by: "sam", minute: 1, verdict: true)]),
            makePR(2, review: .changesRequested, comments: [comment("r2", by: "sam", minute: 1, verdict: true)]),
            makePR(3, comments: [comment("r3", by: "sam", minute: 1)])
        ), left: [])
        #expect(events.map(\.kind) == [.readyToMerge, .changesRequested, .comment], "approved and passing: ready")
        #expect(tracker.unreadComments == ["PR_3"])
        let headlines = tracker.lists[.authored]?.map { PullRequestStatus.headline($0, in: .authored, unreadComment: tracker.unreadComments.contains($0.id)) }
        #expect(headlines == [.readyToMerge, .changesRequested, .newComment])
    }

    /// A person's comment leaves the pull request unread until the rows are seen; a bot's, or your own, does not.
    @Test func aPersonsCommentIsUnreadUntilSeen() {
        var tracker = PullRequestTracker()
        _ = tracker.observe(yours(makePR(1), makePR(2), makePR(3)), left: [])
        _ = tracker.observe(yours(
            makePR(1, comments: [comment("c1", by: "sam", minute: 1)]),
            makePR(2, comments: [comment("c2", by: "preview-bot", minute: 1, bot: true)]),
            makePR(3, comments: [comment("c3", by: "you", minute: 1)])
        ), left: [])
        #expect(tracker.unreadComments == ["PR_1"])
        tracker.markCommentsRead()
        #expect(tracker.unreadComments.isEmpty)
        _ = tracker.observe(yours(makePR(1, comments: [comment("c1", by: "sam", minute: 1)])), left: [])
        #expect(tracker.unreadComments.isEmpty, "an old comment read already stays read")
    }

    @Test func aNewPullRequestOfYoursMarksAReviewRequestSpeaks() {
        #expect(kinds([snapshot(authored: [], toReview: []), snapshot(authored: [makePR(1)], toReview: [])]) == [.firstSeen])
        #expect(!Kind.firstSeen.announces)
        #expect(kinds([snapshot(authored: [], toReview: []), snapshot(authored: [], toReview: [makePR(2, author: "sam")])]) == [.reviewRequested])
        // Your own pull request turning up in To review is never a review request, with yours shown or not.
        #expect(kinds([snapshot(authored: nil, toReview: []), snapshot(authored: nil, toReview: [makePR(2, author: "You")])]) == [])
        // Changes to one you are to review are the author's business.
        #expect(kinds([snapshot(toReview: [makePR(2, checks: .running)]), snapshot(toReview: [makePR(2, checks: .failed)])]) == [])
    }

    @Test func draftAndFallingBehindOnlyMark() {
        #expect(kinds([yours(makePR(isDraft: true)), yours(makePR(isDraft: false))]) == [.draftChanged])
        #expect(kinds([yours(makePR()), yours(makePR(isBehind: true))]) == [.fellBehind])
        #expect(!Kind.draftChanged.announces && !Kind.fellBehind.announces && !Kind.checksStarted.announces)
    }

    /// One event per pull request, the highest-ranked; another pull request has its own.
    @Test func oneEventPerPullRequest() {
        let before = [makePR(1, checks: .running), makePR(2, review: .required)]
        let after = [
            makePR(1, checks: .failed, comments: [comment("c1", by: "sam", minute: 1)]),
            makePR(2, review: .changesRequested, comments: [comment("c2", by: "sam", minute: 2)]),
        ]
        #expect(kinds([snapshot(authored: before), snapshot(authored: after)]) == [.checksFailed, .changesRequested])
        // In both lists, a pull request speaks once, as yours: it is never a review request of yours.
        let both = makePR(3)
        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(authored: [], toReview: []), left: [])
        #expect(tracker.observe(snapshot(authored: [both], toReview: [both]), left: []).map(\.kind) == [.firstSeen])
    }

    // MARK: Leaving the lists

    private func leaving(
        from list: PullRequestList, _ outcome: LeftPullRequest.Outcome?, mergedAt: Date? = nil, lookupFails: Bool = false
    ) -> (kinds: [Kind], tracker: PullRequestTracker) {
        var tracker = PullRequestTracker()
        let pr = makePR(9)
        let first = list == .authored ? snapshot(authored: [pr]) : snapshot(toReview: [makePR(9, author: "sam")])
        _ = tracker.observe(first, left: [])
        let second = snapshot(authored: [], toReview: [])
        #expect(tracker.missing(in: second) == [pr.id])
        let left = lookupFails ? nil : outcome.map { [LeftPullRequest(id: pr.id, outcome: $0, mergedAt: mergedAt)] } ?? []
        return (tracker.observe(second, left: left).map(\.kind), tracker)
    }

    @Test func mergedOrClosedBySomeoneElseSpeaks() {
        let merged = leaving(from: .authored, .merged(by: "sam"))
        #expect(merged.kinds == [.merged])
        #expect(merged.tracker.merged.map(\.id) == ["PR_9"])
        let closed = leaving(from: .authored, .closed(by: "sam"))
        #expect(closed.kinds == [.closed])
        #expect(closed.tracker.merged.isEmpty, "closed without merging: said, never listed")
    }

    /// Your own merge or close is no news; a merge is still listed.
    @Test func yourOwnMergeOrCloseIsQuiet() {
        let merged = leaving(from: .authored, .merged(by: "you"))
        #expect(merged.kinds == [])
        #expect(merged.tracker.merged.map(\.id) == ["PR_9"])
        #expect(leaving(from: .authored, .closed(by: "you")).kinds == [])
    }

    @Test func stillOpenStaysWhenYoursAndGoesWhenToReview() {
        let yours = leaving(from: .authored, .open)
        #expect(yours.kinds == [])
        #expect(yours.tracker.lists[.authored]?.map(\.id) == ["PR_9"], "the search missed it: kept a round, so its return is not news")
        let review = leaving(from: .toReview, .open)
        #expect(review.kinds == [])
        #expect(review.tracker.lists[.toReview]?.isEmpty == true)
        // Merged or closed from To review just goes too.
        let merged = leaving(from: .toReview, .merged(by: "sam"))
        #expect(merged.kinds == [] && merged.tracker.merged.isEmpty)
    }

    /// Kept for one round only: still missing the round after (more than 30 open, so the search no longer returns it),
    /// it goes quietly rather than stay frozen as last seen, its checks running for ever.
    @Test func aRowMissingTwiceGoesQuietly() {
        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(authored: [makePR(9, checks: .running), makePR(1)]), left: [])
        let open = [LeftPullRequest(id: "PR_9", outcome: .open)]
        #expect(tracker.observe(snapshot(authored: [makePR(1)]), left: open).isEmpty)
        #expect(tracker.lists[.authored]?.map(\.id) == ["PR_1", "PR_9"])
        #expect(tracker.missing(in: snapshot(authored: [makePR(1)])) == ["PR_9"], "looked up again")
        #expect(tracker.observe(snapshot(authored: [makePR(1)]), left: open).isEmpty)
        #expect(tracker.lists[.authored]?.map(\.id) == ["PR_1"])
        #expect(!PullRequestBoard.hasRunningChecks(tracker), "nothing frozen holds the loop at a minute")
        // Back in the search later, it is a row again, and quiet.
        #expect(tracker.observe(snapshot(authored: [makePR(1), makePR(9, checks: .failed)]), left: []).map(\.kind) == [.firstSeen])
        // A lookup that fails twice lets it go the same way; one back in the search in between is kept a round again.
        var failing = PullRequestTracker()
        _ = failing.observe(snapshot(authored: [makePR(9)]), left: [])
        _ = failing.observe(snapshot(authored: []), left: nil)
        _ = failing.observe(snapshot(authored: []), left: nil)
        #expect(failing.lists[.authored]?.isEmpty == true)
        var returning = PullRequestTracker()
        _ = returning.observe(snapshot(authored: [makePR(9)]), left: [])
        _ = returning.observe(snapshot(authored: []), left: open)
        _ = returning.observe(snapshot(authored: [makePR(9)]), left: [])
        _ = returning.observe(snapshot(authored: []), left: open)
        #expect(returning.lists[.authored]?.map(\.id) == ["PR_9"])
    }

    @Test func aFailedLookupKeepsTheRowsOneMoreRound() {
        let failed = leaving(from: .authored, nil, lookupFails: true)
        #expect(failed.kinds == [])
        #expect(failed.tracker.lists[.authored]?.map(\.id) == ["PR_9"])
        // Unresolved (gone, or no longer visible): it just goes.
        let unresolved = leaving(from: .authored, nil)
        #expect(unresolved.kinds == [])
        #expect(unresolved.tracker.lists[.authored]?.isEmpty == true)
    }

    /// A merge is kept by GitHub's `mergedAt`, and goes once older than the cutoff; without it, by its last update.
    @Test func aMergeIsKeptByWhenItMerged() {
        let at = Date(timeIntervalSince1970: 1_772_359_200 + 3600)
        var tracker = leaving(from: .authored, .merged(by: "sam"), mergedAt: at).tracker
        #expect(tracker.merged.map(\.mergedAt) == [at])
        tracker.dropMerged(before: at)
        #expect(tracker.merged.count == 1, "merged at the cutoff stays")
        tracker.dropMerged(before: at.addingTimeInterval(1))
        #expect(tracker.merged.isEmpty)
        #expect(leaving(from: .authored, .merged(by: "sam")).tracker.merged.map(\.mergedAt) == [makePR(9).updatedAt])
    }

    // MARK: Starting again

    @Test func anotherAccountStartsAgainSilently() {
        #expect(kinds([snapshot(viewer: "you", authored: [makePR(checks: .running)]), snapshot(viewer: "other", authored: [makePR(checks: .failed)])]) == [])
        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(viewer: "you", authored: [makePR(1)]), left: [])
        #expect(tracker.missing(in: snapshot(viewer: "other", authored: [])).isEmpty, "no lookup for another account's list")
        #expect(tracker.missing(in: snapshot(viewer: "you", authored: [])) == ["PR_1"])
    }

    /// A list turned off, then on, starts from a fresh baseline.
    @Test func aListTurnedBackOnIsSilent() {
        #expect(kinds([yours(makePR(checks: .running)), snapshot(authored: nil), yours(makePR(checks: .failed))]) == [])
        var tracker = PullRequestTracker()
        _ = tracker.observe(yours(makePR(checks: .running)), left: [])
        tracker.reset(.authored)
        #expect(tracker.observe(yours(makePR(checks: .failed)), left: []).isEmpty)
        #expect(tracker.observe(yours(makePR(checks: .passed)), left: []).map(\.kind) == [.checksPassed])
    }

    /// Yours turned off takes Recently merged with it; To review turned off leaves it.
    @Test func turningYoursOffEmptiesRecentlyMerged() {
        var tracker = leaving(from: .authored, .merged(by: "sam")).tracker
        tracker.reset(.toReview)
        #expect(tracker.merged.map(\.id) == ["PR_9"])
        tracker.reset(.authored)
        #expect(tracker.merged.isEmpty)
    }
}
