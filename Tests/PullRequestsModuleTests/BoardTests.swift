import Foundation
import Testing
@testable import PullRequestsModule

/// How long the loop waits.
@Suite struct ScheduleTests {
    private let now = Date(timeIntervalSince1970: 1_772_359_200)

    private func wait(
        failures: Int = 0, waitingOnGh: Bool = false, lowPower: Bool = false, running: Bool = false, rateLimit: RateLimit? = nil
    ) -> Duration {
        PullRequestSchedule.wait(
            failures: failures, waitingOnGh: waitingOnGh, lowPower: lowPower, checksRunning: running, rateLimit: rateLimit,
            now: now, active: .seconds(60), idle: .seconds(300)
        )
    }

    @Test func soonerWhileChecksRunUnlessLowPower() {
        #expect(wait(running: true) == .seconds(60))
        #expect(wait(running: false) == .seconds(300))
        #expect(wait(lowPower: true, running: true) == .seconds(300))
    }

    @Test func failuresBackOff() {
        #expect((1...7).map { wait(failures: $0, running: true) } == [60, 120, 240, 480, 900, 900, 900].map { .seconds($0) })
        #expect(wait(waitingOnGh: true, running: true) == .seconds(300))
    }

    @Test func aLowBudgetWaitsForItsReset() {
        let reset = now.addingTimeInterval(1200)
        #expect(wait(running: true, rateLimit: RateLimit(remaining: 150, resetAt: reset)) == .seconds(1200))
        #expect(wait(running: true, rateLimit: RateLimit(remaining: 250, resetAt: reset)) == .seconds(60))
        #expect(wait(rateLimit: RateLimit(remaining: 150, resetAt: now.addingTimeInterval(30))) == .seconds(300))
        #expect(wait(running: true, rateLimit: RateLimit(remaining: 150, resetAt: now.addingTimeInterval(-5))) == .seconds(60))
    }
}

/// Groups and their order.
@Suite struct BoardTests {
    private let now = Date(timeIntervalSince1970: 1_772_359_200 + 3600)

    /// A tracker that saw PR_9 merge (or close) at `hoursAgo` before `now`.
    private func leftAt(_ outcome: LeftPullRequest.Outcome, hoursAgo: Double) -> PullRequestTracker {
        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(authored: [makePR(9)]), left: [])
        let at = now.addingTimeInterval(-hoursAgo * 3600)
        _ = tracker.observe(snapshot(authored: []), left: [LeftPullRequest(id: "PR_9", outcome: outcome, mergedAt: at)])
        return tracker
    }

    /// Only yours with checks running hurry the loop: a review request's checks change nothing on its row.
    @Test func onlyYourRunningChecksHurryTheLoop() {
        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(authored: [makePR(1)], toReview: [makePR(2, author: "sam", checks: .running)]), left: [])
        #expect(!PullRequestBoard.hasRunningChecks(tracker))
        _ = tracker.observe(snapshot(authored: [makePR(1, checks: .running)], toReview: [makePR(2, author: "sam")]), left: [])
        #expect(PullRequestBoard.hasRunningChecks(tracker))
    }

    /// A list asked for must be in the answer; one not asked for need not be.
    @Test func aListAskedForMustBeAnswered() {
        let both = snapshot(authored: [], toReview: [])
        #expect(PullRequestBoard.answersWhatWasAsked(both, authored: true, toReview: true))
        #expect(!PullRequestBoard.answersWhatWasAsked(snapshot(authored: [], toReview: nil), authored: true, toReview: true))
        #expect(!PullRequestBoard.answersWhatWasAsked(snapshot(authored: nil, toReview: []), authored: true, toReview: false))
        #expect(PullRequestBoard.answersWhatWasAsked(snapshot(authored: [], toReview: nil), authored: true, toReview: false))
    }

    /// VoiceOver says "Unread" first on an unread row, as Mail does.
    @Test func anUnreadRowSaysSo() {
        let pr = makePR(1, title: "Fix the login", pending: 1)
        let unread = PullRequestRow(pullRequest: pr, headline: .waitingForReview, isUnread: true)
        #expect(unread.accessibilityLabel == "Unread, Fix the login, acme/widget #1, Review requested")
        let read = PullRequestRow(pullRequest: pr, headline: .waitingForReview, isUnread: false)
        #expect(read.accessibilityLabel == "Fix the login, acme/widget #1, Review requested")
    }

    @Test func recentlyMergedIsTheLastDayRolling() {
        let recent = PullRequestBoard.sections(leftAt(.merged(by: "sam"), hoursAgo: 23), now: now)
        #expect(recent.map(\.group) == [.recentlyMerged], "merged 23 hours ago")
        #expect(recent[0].rows.map(\.headline) == [.merged])
        #expect(PullRequestBoard.sections(leftAt(.merged(by: "sam"), hoursAgo: 25), now: now).isEmpty, "merged 25 hours ago")
        // The same row leaves by itself as the clock moves on, with no new answer.
        let tracker = leftAt(.merged(by: "sam"), hoursAgo: 23)
        #expect(PullRequestBoard.sections(tracker, now: now.addingTimeInterval(2 * 3600)).isEmpty)
    }

    @Test func closedWithoutMergingIsInNoGroup() {
        #expect(PullRequestBoard.sections(leftAt(.closed(by: "sam"), hoursAgo: 23), now: now).isEmpty)
        #expect(PullRequestBoard.sections(leftAt(.closed(by: "you"), hoursAgo: 1), now: now).isEmpty)
    }

    @Test func recentlyMergedShowsTheNewestFirst() {
        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(authored: [makePR(8), makePR(9)]), left: [])
        _ = tracker.observe(snapshot(authored: []), left: [
            LeftPullRequest(id: "PR_8", outcome: .merged(by: "sam"), mergedAt: now.addingTimeInterval(-7200)),
            LeftPullRequest(id: "PR_9", outcome: .merged(by: "sam"), mergedAt: now.addingTimeInterval(-60)),
        ])
        #expect(PullRequestBoard.sections(tracker, now: now).first?.rows.map(\.id) == ["PR_9", "PR_8"])
    }

    @Test func groupsInOrderEmptyOnesLeftOut() {
        var tracker = PullRequestTracker()
        let yours = [
            makePR(1, review: .required, updated: 50),  // waiting
            makePR(2, checks: .running, review: .none, updated: 10),  // waiting, running
            makePR(3, checks: .failed, updated: 5),  // needs action
            makePR(4, review: .required, updated: 90),  // waiting, newer
            makePR(5, review: .approved, updated: 1),  // ready to merge
            makePR(6, review: .none, isDraft: true, updated: 70),  // draft
            makePR(9),  // merged next round
        ]
        let toReview = [makePR(8, author: "sam", updated: 1), makePR(7, author: "sam", team: true, updated: 2), makePR(1)]
        _ = tracker.observe(snapshot(authored: yours, toReview: toReview), left: [])
        _ = tracker.observe(snapshot(authored: Array(yours.prefix(6)), toReview: toReview), left: [LeftPullRequest(id: "PR_9", outcome: .merged(by: "sam"))])
        tracker.markUnread(["PR_2", "PR_404"])
        let sections = PullRequestBoard.sections(tracker, now: now)
        #expect(sections.map(\.group) == [.needsYourReview, .needsYourTeamsReview, .needsAction, .readyToMerge, .waiting, .drafts, .recentlyMerged])
        #expect(sections.map { $0.rows.map(\.id) } == [["PR_8"], ["PR_7"], ["PR_3"], ["PR_5"], ["PR_2", "PR_4", "PR_1"], ["PR_6"], ["PR_9"]])
        #expect(sections[4].rows.map(\.isUnread) == [true, false, false])
        #expect(!tracker.unread.contains("PR_404"), "only what is listed")
        #expect(!sections.flatMap(\.rows).contains { $0.id == "PR_1" && $0.headline == .reviewRequested }, "one in both shows once, as yours")
        #expect(sections[1].countText == "1" && sections[1].accessibilityLabel == "Needs your teams' review, 1")
        #expect(PullRequestBoard.hasRunningChecks(tracker))

        _ = tracker.observe(snapshot(authored: [makePR(3, checks: .failed)], toReview: nil), left: [])
        #expect(PullRequestBoard.sections(tracker, now: now).map(\.group) == [.needsAction, .recentlyMerged], "an empty group is left out")
        #expect(!PullRequestBoard.hasRunningChecks(tracker))
    }

    @Test func aCutSearchIsSaidOnce() {
        var tracker = PullRequestTracker()
        let page = PullRequestPage([makePR(1)], total: 42)
        _ = tracker.observe(PullRequestSnapshot(viewer: "you", authored: page, toReview: PullRequestPage([makePR(2)])), left: [])
        #expect(PullRequestBoard.cutText(tracker) == "Showing 1 of 42 of yours")
        _ = tracker.observe(PullRequestSnapshot(viewer: "you", authored: page, toReview: PullRequestPage([makePR(2)], total: 31)), left: [])
        #expect(PullRequestBoard.cutText(tracker) == "Showing 1 of 42 of yours and 1 of 31 review requests")
        _ = tracker.observe(snapshot(authored: [makePR(1)]), left: [])
        #expect(PullRequestBoard.cutText(tracker) == nil)
    }
}
