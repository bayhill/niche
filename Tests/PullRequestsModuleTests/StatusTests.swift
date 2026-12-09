import AppKit
import Foundation
import Testing
@testable import PullRequestsModule

/// The rollup from GitHub's separate facts to one headline.
@Suite struct StatusTests {
    /// A reviewer who answered in a plain comment, not a review: GitHub keeps the request standing, so without this the
    /// row says "Review requested" while the author has feedback to work on. A commit since puts it back to waiting.
    @Test func feedbackInACommentIsFeedback() {
        let asked = Date(timeIntervalSince1970: 1_000), wrote = Date(timeIntervalSince1970: 2_000)
        let note = PullRequestComment(id: "c", at: wrote, author: "Reviewer")
        func feedback(_ comments: [PullRequestComment], requested: [String] = ["reviewer"], committed: Date? = asked) -> Bool {
            PullRequestStatus.feedbackInAComment(comments: comments, requested: requested, author: "me", headCommittedAt: committed)
        }
        #expect(feedback([note]))
        #expect(!feedback([note], committed: Date(timeIntervalSince1970: 3_000)), "pushed since: waiting again")
        #expect(feedback([note], committed: nil), "no commit time known: the comment counts")
        #expect(!feedback([note], requested: []), "no longer asked: their review is not awaited")
        #expect(!feedback([PullRequestComment(id: "r", at: wrote, author: "reviewer", isReview: true)]), "a review answers the request")
        #expect(!feedback([PullRequestComment(id: "b", at: wrote, author: "reviewer", isBot: true)]))
        #expect(!feedback([PullRequestComment(id: "m", at: wrote, author: "me")], requested: ["me"]))

        var pr = makePR(pending: 1)
        #expect(PullRequestStatus.label(PullRequestStatus.headline(pr, in: .authored), for: pr) == "Review requested")
        pr.hasFeedbackInAComment = true
        let headline = PullRequestStatus.headline(pr, in: .authored)
        #expect(headline == .feedback && PullRequestStatus.label(headline, for: pr) == "Feedback")
        #expect(PullRequestStatus.group(headline, isDraft: false) == .needsAction)
        #expect(PullRequestStatus.headline(pr, in: .authored, unreadComment: true) == .newComment, "new first, until seen")
    }

    /// Each headline has its own mark, from the headline alone, never from the checks.
    @Test func everyHeadlineHasItsMark() {
        let marks: [Headline: HeadlineMark] = [
            .reviewRequested: HeadlineMark(.symbol("eye.circle"), .accent),
            .changesRequested: HeadlineMark(.symbol("exclamationmark.circle"), .warning),
            .changesPushed: HeadlineMark(.symbol("arrow.clockwise.circle"), .warning),
            .feedback: HeadlineMark(.symbol("exclamationmark.bubble"), .warning),
            .noReviewer: HeadlineMark(.symbol("person.crop.circle.badge.plus"), .accent),
            .newComment: HeadlineMark(.symbol("text.bubble"), .warning),
            .checksFailed: HeadlineMark(.symbol("xmark.circle"), .failed),
            .conflicts: HeadlineMark(.symbol("exclamationmark.triangle"), .failed),
            .checksRunning: HeadlineMark(.dot, .warning),
            .checksCancelled: HeadlineMark(.symbol("slash.circle"), .failed),
            .waitingForReview: HeadlineMark(.symbol("clock"), .secondary),
            .waitingForReReview: HeadlineMark(.symbol("clock"), .secondary),
            .mergeBlocked: HeadlineMark(.symbol("lock.circle"), .secondary),
            .behind: HeadlineMark(.symbol("arrow.down.circle"), .secondary),
            .readyToMerge: HeadlineMark(.symbol("checkmark.circle"), .success),
            .draft: HeadlineMark(.symbol("pencil.circle"), .secondary),
            .merged: HeadlineMark(.symbol("arrow.triangle.merge"), .merged),
            .open: HeadlineMark(.symbol("circle.dashed"), .secondary),
        ]
        #expect(Set(marks.keys) == Set(Headline.allCases), "every headline is pinned here")
        for headline in Headline.allCases { #expect(headline.mark == marks[headline], "\(headline)") }
        // No two headlines share a shape but the two waits on reviewers, which are one wait to the author: the mark
        // alone tells the rest apart.
        let distinct = Headline.allCases.filter { $0 != .waitingForReReview }
        #expect(Set(distinct.map { "\($0.mark.shape)" }).count == distinct.count)
        #expect(Headline.waitingForReReview.mark == Headline.waitingForReview.mark)
        // Pushed fixes keep the amber of changes requested, in a shape of their own.
        #expect(Headline.changesPushed.tint == Headline.changesRequested.tint)
    }

    /// The headline's words and its mark are one tint, for every headline: a green mark never sits by red words.
    @Test func headlineWordsMatchTheirMark() {
        for headline in Headline.allCases { #expect(headline.tint == headline.mark.tint, "\(headline)") }
    }

    /// The mark follows the headline, not the checks: passed checks under changes requested give the amber mark.
    @Test func theMarkIgnoresTheChecks() {
        let pr = makePR(checks: .passed, review: .changesRequested)
        let headline = PullRequestStatus.headline(pr, in: .authored)
        #expect(headline == .changesRequested)
        #expect(headline.mark == HeadlineMark(.symbol("exclamationmark.circle"), .warning))
    }

    @Test func checksRollUpFromTheCounts() {
        let checks = PullRequestStatus.checks
        #expect(checks("SUCCESS", ["SUCCESS": 3, "FAILURE": 0], [:]) == .passed)
        #expect(checks("FAILURE", ["SUCCESS": 2, "FAILURE": 1], nil) == .failed)
        #expect(checks("FAILURE", ["TIMED_OUT": 1], nil) == .failed)
        #expect(checks("FAILURE", ["STARTUP_FAILURE": 1], nil) == .failed)
        #expect(checks("FAILURE", ["ACTION_REQUIRED": 1], nil) == .failed)
        #expect(checks("ERROR", [:], ["ERROR": 1, "SUCCESS": 2]) == .failed)
        #expect(checks("PENDING", ["IN_PROGRESS": 1, "SUCCESS": 1], nil) == .running)
        #expect(checks("PENDING", ["QUEUED": 1], nil) == .running)
        #expect(checks("EXPECTED", [:], ["EXPECTED": 1]) == .running)
        // A failure outranks what is still running.
        #expect(checks("FAILURE", ["IN_PROGRESS": 1, "FAILURE": 1], nil) == .failed)
        #expect(checks("SUCCESS", ["SKIPPED": 1, "NEUTRAL": 1], nil) == .passed)
        // No rollup at all is no checks; a rollup with nothing counted is none too.
        #expect(checks(nil, nil, nil) == ChecksState.none)
        #expect(checks("SUCCESS", ["SUCCESS": 0], [:]) == ChecksState.none)
    }

    /// As observed on two pull requests: the only run was cancelled and GitHub said `FAILURE`.
    @Test func cancelledRunsAreNotAFailure() {
        #expect(PullRequestStatus.checks(state: "FAILURE", checkRuns: ["CANCELLED": 1, "FAILURE": 0], contexts: [:]) == .cancelled)
        // As observed on #16 of bayhill/niche: a run cancelled by the newer run of the same check, which passed.
        #expect(PullRequestStatus.checks(state: "FAILURE", checkRuns: ["CANCELLED": 1, "SUCCESS": 1], contexts: [:]) == .passed)
        #expect(PullRequestStatus.checks(state: "FAILURE", checkRuns: ["CANCELLED": 1], contexts: ["SUCCESS": 1]) == .passed)
        #expect(PullRequestStatus.checks(state: "FAILURE", checkRuns: ["CANCELLED": 2, "SUCCESS": 0], contexts: [:]) == .cancelled)
        // The same rollup with one real failure among them is a failure.
        #expect(PullRequestStatus.checks(state: "FAILURE", checkRuns: ["CANCELLED": 1, "FAILURE": 1], contexts: [:]) == .failed)
        // Without counts, `FAILURE` cannot be told from cancelled, and stays quiet.
        #expect(PullRequestStatus.checks(state: "FAILURE", checkRuns: nil, contexts: nil) == .cancelled)
        #expect(PullRequestStatus.checks(state: "PENDING", checkRuns: nil, contexts: nil) == .running)
    }

    @Test func aMissingDecisionFallsBackToTheReviews() {
        let review = PullRequestStatus.review
        #expect(review("CHANGES_REQUESTED", []) == .changesRequested)
        #expect(review("APPROVED", []) == .approved)
        #expect(review("REVIEW_REQUIRED", ["APPROVED"]) == .required)
        #expect(review(nil, ["COMMENTED", "APPROVED"]) == .approved)
        #expect(review(nil, ["APPROVED", "CHANGES_REQUESTED"]) == .changesRequested)
        #expect(review(nil, ["COMMENTED"]) == ReviewState.none)
        #expect(review(nil, []) == ReviewState.none)
    }

    /// Each headline wins over the ones after it.
    @Test func theHeadlineIsTheFirstThatApplies() {
        func headline(_ pr: PullRequest) -> Headline { PullRequestStatus.headline(pr, in: .authored) }
        #expect(headline(makePR(checks: .failed, review: .changesRequested, mergeable: .conflicting)) == .conflicts)
        #expect(headline(makePR(checks: .failed, review: .changesRequested)) == .checksFailed)
        #expect(headline(makePR(checks: .running, review: .changesRequested)) == .changesRequested)
        #expect(headline(makePR(checks: .running, review: .approved)) == .checksRunning)
        #expect(headline(makePR(checks: .cancelled, review: .approved)) == .checksCancelled)
        #expect(headline(makePR(review: .required)) == .waitingForReview)
        #expect(headline(makePR(review: .approved)) == .readyToMerge)
        #expect(headline(makePR(checks: .none, review: .none)) == .readyToMerge)
        #expect(headline(makePR(review: .none, isDraft: true)) == .draft)
        // Mergeability never known: not ready, only open.
        #expect(headline(makePR(review: .approved, mergeable: .unknown)) == .open)
    }

    /// A comment from a person not yet seen puts yours in Needs action as "New comment", under conflicts and failed
    /// checks, over everything else; To review is unchanged.
    @Test func anUnreadCommentNeedsAction() {
        func headline(_ pr: PullRequest, _ list: PullRequestList = .authored) -> Headline {
            PullRequestStatus.headline(pr, in: list, unreadComment: true)
        }
        #expect(headline(makePR(review: .approved)) == .newComment)
        #expect(headline(makePR(checks: .running, review: .changesRequested)) == .newComment)
        #expect(headline(makePR(isDraft: true)) == .newComment)
        #expect(PullRequestStatus.group(.newComment, isDraft: true) == .needsAction)
        #expect(headline(makePR(checks: .failed)) == .checksFailed)
        #expect(headline(makePR(mergeable: .conflicting)) == .conflicts)
        #expect(headline(makePR(), .toReview) == .reviewRequested)
        #expect(PullRequestStatus.headline(makePR(review: .approved), in: .authored) == .readyToMerge)
    }

    /// As observed: no review needed on the base, but a request outstanding. It must not read "Ready to merge".
    @Test func aPendingRequestIsWaitingWhateverTheRules() {
        #expect(PullRequestStatus.headline(makePR(review: .none, pending: 1), in: .authored) == .waitingForReview)
        #expect(PullRequestStatus.headline(makePR(review: .approved, pending: 1), in: .authored) == .waitingForReview)
    }

    /// Yours with no request outstanding and no review from anyone: "No reviewer yet", in Needs action, under what
    /// is broken and what reviewers said, over running checks and ready to merge. Never a draft, never once someone
    /// reviewed, never while a request is outstanding, and never when it cannot be told.
    @Test func noReviewerYetIsYoursToAskFor() {
        func headline(_ pr: PullRequest) -> Headline { PullRequestStatus.headline(pr, in: .authored) }
        #expect(headline(makePR(review: .required, unreviewed: true)) == .noReviewer, "required, and no one asked")
        #expect(headline(makePR(checks: .running, review: .required, unreviewed: true)) == .noReviewer)
        #expect(headline(makePR(checks: .failed, review: .required, unreviewed: true)) == .checksFailed)
        #expect(headline(makePR(review: .required, mergeable: .conflicting, unreviewed: true)) == .conflicts)
        // Where the branch rules need no review, none was meant to be asked for: as before.
        #expect(headline(makePR(review: .none, unreviewed: true)) == .readyToMerge, "no branch rule: no nagging")
        #expect(headline(makePR(checks: .running, review: .none, unreviewed: true)) == .checksRunning)
        #expect(PullRequestStatus.headline(makePR(unreviewed: true), in: .authored, unreadComment: true) == .newComment)
        // A draft is not nagged: it reads as it did.
        #expect(headline(makePR(review: .none, isDraft: true, unreviewed: true)) == .draft)
        #expect(headline(makePR(review: .required, isDraft: true, unreviewed: true)) == .waitingForReview)
        // Asked of someone: waiting, as before.
        #expect(headline(makePR(review: .none, pending: 1, unreviewed: true)) == .waitingForReview)
        // Reviewed, or not known: as before.
        #expect(headline(makePR(review: .none)) == .readyToMerge)
        #expect(headline(makePR(review: .required)) == .waitingForReview)
        #expect(PullRequestStatus.headline(makePR(unreviewed: true), in: .toReview) == .reviewRequested)

        #expect(Headline.noReviewer.label == "No reviewer yet")
        #expect(PullRequestStatus.group(.noReviewer, isDraft: false) == .needsAction)
        #expect(NSImage(systemSymbolName: "person.crop.circle.badge.plus", accessibilityDescription: nil) != nil)
    }

    /// The words under the title say that a review was asked for, never of whom; any other headline keeps its own.
    @Test func aRequestedReviewSaysSoWithoutNames() {
        func label(_ pr: PullRequest, _ list: PullRequestList = .authored) -> String {
            PullRequestStatus.label(PullRequestStatus.headline(pr, in: list), for: pr)
        }
        #expect(label(makePR(review: .none, pending: 1)) == "Review requested")
        #expect(label(makePR(review: .required, pending: 2)) == "Review requested")
        #expect(label(makePR(review: .required)) == "Waiting for review", "required, none outstanding, not known to be unreviewed")
        #expect(label(makePR(review: .required, unreviewed: true)) == "No reviewer yet")
        #expect(label(makePR(checks: .running, pending: 1)) == "Checks running", "the headline outranks it")
        #expect(label(makePR(review: .reReviewRequested, pending: 1)) == "Waiting for re-review")
        #expect(label(makePR(review: .approved)) == "Ready to merge", "reviewed: the review's own state")
        #expect(label(makePR(review: .none, unreviewed: true)) == "Ready to merge · Not reviewed", "no review needed, none given")
        #expect(label(makePR(review: .none)) == "Ready to merge", "not known to be unreviewed")
        #expect(label(makePR(review: .changesRequested)) == "Changes requested")
        #expect(label(makePR(pending: 1), .toReview) == "Review requested", "To review is unchanged")
        #expect(label(makePR(review: .none, isDraft: true, unreviewed: true)) == "Draft")
    }

    /// Approved and passing is ready to merge only when GitHub would merge it: blocked by a rule of the base, or
    /// behind a base that wants it up to date, it waits and says why. What outranks ready to merge still does.
    @Test func aBlockedMergeIsNotReady() {
        func headline(_ pr: PullRequest) -> Headline { PullRequestStatus.headline(pr, in: .authored) }
        #expect(headline(makePR(review: .approved, isBlocked: true)) == .mergeBlocked)
        #expect(headline(makePR(review: .none, isBlocked: true)) == .mergeBlocked)
        #expect(headline(makePR(review: .approved, isBehind: true)) == .behind)
        #expect(headline(makePR(review: .approved)) == .readyToMerge)
        // GitHub says BLOCKED for a review still needed too: that stays "Waiting for review".
        #expect(headline(makePR(review: .required, isBlocked: true)) == .waitingForReview)
        #expect(headline(makePR(review: .required, isBlocked: true, unreviewed: true)) == .noReviewer)
        #expect(headline(makePR(checks: .running, review: .approved, isBlocked: true)) == .checksRunning)
        #expect(headline(makePR(review: .approved, isDraft: true, isBlocked: true)) == .draft)
        #expect(PullRequestStatus.group(.mergeBlocked, isDraft: false) == .waiting)
        #expect(PullRequestStatus.group(.behind, isDraft: false) == .waiting)
        #expect(Headline.mergeBlocked.label == "Merging blocked")
        for name in ["lock.circle", "arrow.down.circle"] {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
        // Worked out again (UNKNOWN), it keeps what was known, so it is not ready for a round.
        let blocked = makePR(review: .approved, isBlocked: true)
        let working = makePR(review: .approved, mergeable: .unknown)
        #expect(headline(working.keepingKnownMergeable(from: blocked)) == .mergeBlocked)
    }

    /// What the author has done about changes requested, from the reviews, the requests and the head.
    @Test func changesRequestedFollowUp() {
        typealias Request = PullRequestStatus.ChangeRequest
        func followUp(_ requests: [Request], requested: [String], head: String = "new") -> ReviewState {
            PullRequestStatus.followUp(changeRequests: requests, requestedReviewers: requested, headCommit: head)
        }
        let sam = Request(reviewer: "sam", commit: "old"), kim = Request(reviewer: "kim", commit: "old")
        #expect(followUp([sam], requested: ["SAM"]) == .reReviewRequested, "re-requested: waiting")
        #expect(followUp([sam], requested: []) == .changesPushed, "pushed, not re-requested")
        #expect(followUp([sam], requested: [], head: "old") == .changesRequested, "neither")
        #expect(followUp([sam, kim], requested: ["sam"]) == .changesPushed, "two reviewers, one re-requested")
        #expect(followUp([sam, kim], requested: ["sam", "kim"], head: "old") == .reReviewRequested, "re-requested without a push")
        #expect(followUp([Request(reviewer: "sam", commit: nil)], requested: []) == .changesRequested, "the commit unknown")
        #expect(followUp([sam], requested: [], head: "") == .changesRequested, "the head unknown")
        #expect(followUp([], requested: ["sam"]) == .changesRequested, "no change request read: as GitHub says")
    }

    /// The two new states take their places in the rollup; a broken build or conflicts still come first.
    @Test func reReviewAndPushedFixesRankAmongTheRest() {
        func headline(_ pr: PullRequest) -> Headline { PullRequestStatus.headline(pr, in: .authored) }
        #expect(headline(makePR(review: .reReviewRequested, pending: 1)) == .waitingForReReview)
        #expect(headline(makePR(review: .changesPushed)) == .changesPushed)
        #expect(headline(makePR(checks: .failed, review: .changesPushed)) == .checksFailed, "failed checks still win")
        #expect(headline(makePR(checks: .failed, review: .reReviewRequested)) == .checksFailed, "failed checks still win")
        #expect(headline(makePR(review: .changesPushed, mergeable: .conflicting)) == .conflicts)
        #expect(headline(makePR(review: .reReviewRequested, mergeable: .conflicting)) == .conflicts)
        #expect(headline(makePR(checks: .running, review: .changesPushed)) == .changesPushed, "as changes requested")
        #expect(headline(makePR(checks: .running, review: .reReviewRequested)) == .checksRunning, "as waiting for review")
        #expect(headline(makePR(checks: .cancelled, review: .reReviewRequested)) == .checksCancelled)
        #expect(headline(makePR(review: .reReviewRequested, isDraft: true)) == .waitingForReReview)

        #expect(group(makePR(review: .reReviewRequested, pending: 1)) == .waiting)
        #expect(group(makePR(review: .changesPushed)) == .needsAction)
        #expect(group(makePR(review: .changesPushed, isDraft: true)) == .needsAction)
        #expect(group(makePR(review: .reReviewRequested, isDraft: true)) == .drafts)
        #expect(group(makePR(checks: .failed, review: .reReviewRequested)) == .needsAction)
    }

    @Test func toReviewIsAlwaysReviewRequested() {
        #expect(PullRequestStatus.headline(makePR(checks: .failed, mergeable: .conflicting), in: .toReview) == .reviewRequested)
    }

    /// The group a pull request lands in, through the same rollup as its headline.
    private func group(_ pr: PullRequest, in list: PullRequestList = .authored) -> PullRequestGroup {
        PullRequestStatus.group(PullRequestStatus.headline(pr, in: list), isDraft: pr.isDraft, isTeamReviewRequest: pr.isTeamReviewRequest)
    }

    @Test func aReviewRequestIsYoursOrYourTeams() {
        #expect(group(makePR(), in: .toReview) == .needsYourReview, "requested from you by name")
        #expect(group(makePR(team: true), in: .toReview) == .needsYourTeamsReview, "requested only from a team you are on")
        #expect(group(makePR(checks: .failed, mergeable: .conflicting, isDraft: true, team: true), in: .toReview) == .needsYourTeamsReview,
                "someone else's trouble is not yours to fix")
        // Only a review request reads the team flag: yours never lands in a review group.
        #expect(group(makePR(team: true)) == .waiting)
    }

    @Test func needsActionIsYoursWithFailedChecksChangesRequestedOrConflicts() {
        #expect(group(makePR(review: .changesRequested)) == .needsAction)
        #expect(group(makePR(checks: .failed, review: .none)) == .needsAction)
        #expect(group(makePR(review: .none, mergeable: .conflicting)) == .needsAction)
        #expect(group(makePR(checks: .failed, review: .approved)) == .needsAction, "approved, but its checks failed")
        #expect(group(makePR(checks: .failed, isDraft: true)) == .needsAction, "a draft that needs action is not in Drafts")
        #expect(group(makePR(review: .changesRequested, isDraft: true)) == .needsAction)
        #expect(group(makePR(checks: .cancelled, review: .none)) == .waiting, "cancelled checks need no action")
    }

    @Test func theGroupsAreGitHubsInboxThenRecentlyMerged() {
        #expect(PullRequestGroup.allCases.map(\.title) == [
            "Needs your review", "Needs your teams' review", "Needs action", "Ready to merge", "Waiting for review or checks", "Your drafts",
            "Recently merged",
        ])
    }

    @Test func readyToMergeIsApprovedOrUnneededPassingOrNoneAndMergeable() {
        #expect(group(makePR(checks: .passed, review: .approved)) == .readyToMerge)
        #expect(group(makePR(checks: .none, review: .none)) == .readyToMerge)
        #expect(group(makePR(checks: .passed, review: .approved, mergeable: .unknown)) == .waiting)
        #expect(group(makePR(checks: .running, review: .approved)) == .waiting)
    }

    @Test func aDraftNeverReachesReadyToMerge() {
        #expect(group(makePR(checks: .passed, review: .approved, isDraft: true)) == .drafts)
        #expect(group(makePR(checks: .none, review: .none, isDraft: true)) == .drafts)
        // The headline says "Waiting for review" or "Checks running" first; the group is still Drafts.
        #expect(group(makePR(review: .required, isDraft: true)) == .drafts)
        #expect(group(makePR(checks: .running, review: .none, isDraft: true)) == .drafts)
    }

    @Test func waitingIsOnReviewersChecksOrMergeability() {
        #expect(group(makePR(review: .required)) == .waiting)
        #expect(group(makePR(review: .approved, pending: 1)) == .waiting, "a request still outstanding")
        #expect(group(makePR(checks: .running, review: .none)) == .waiting)
        #expect(group(makePR(checks: .cancelled, review: .approved)) == .waiting, "cancelled is neither failed nor passed")
        #expect(group(makePR(review: .none, mergeable: .unknown)) == .waiting)
    }

    @Test func mergedIsRecentlyMerged() {
        #expect(PullRequestStatus.group(.merged, isDraft: false) == .recentlyMerged)
        #expect(PullRequestStatus.group(.merged, isDraft: true) == .recentlyMerged)
    }

    /// "Unknown" is replaced by what an earlier answer knew, and only "unknown".
    @Test func anUnknownMergeableKeepsTheLastKnown() {
        let known = makePR(mergeable: .conflicting)
        #expect(makePR(mergeable: .unknown).keepingKnownMergeable(from: known).mergeable == .conflicting)
        #expect(makePR(mergeable: .unknown).keepingKnownMergeable(from: nil).mergeable == .unknown)
        #expect(makePR(mergeable: .mergeable).keepingKnownMergeable(from: known).mergeable == .mergeable)
    }
}
