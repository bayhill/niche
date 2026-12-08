import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PullRequestsModule

/// The memory kept between launches, and what the first answer after one says from it.
@Suite struct MemoryTests {
    private let now = Date(timeIntervalSince1970: 1_772_359_200)

    private func tracker(_ answer: PullRequestSnapshot) -> PullRequestTracker {
        var tracker = PullRequestTracker()
        _ = tracker.observe(answer, left: [])
        return tracker
    }

    @Test func keepsNoTitlesOrNames() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pr-memory-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories.rooted(at: root)
        let url = PullRequestFiles.storeURL(in: directories)
        #expect(url.path.hasSuffix("AppSupport/PullRequests/memory.json"))

        let merged = MergedPullRequest(pullRequest: makePR(3, title: "Secret merged work"), mergedAt: now)
        var answer = snapshot(viewer: "octocat", authored: [makePR(1, title: "Secret plan", checks: .failed)], toReview: [makePR(2, title: "Their secret")])
        answer.merged = [merged]
        let memory = PullRequestMemory(tracker(answer), savedAt: now)
        try PullRequestFiles.save(memory, to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        for secret in ["Secret", "octocat", "you", "https://"] { #expect(!text.contains(secret), "\(secret)") }
        #expect(memory.entries.map(\.id) == ["PR_1", "PR_2", "PR_3"])
        #expect(memory.entries.map(\.headline) == [.checksFailed, .reviewRequested, .merged])
        #expect(memory.entries.map(\.state) == [.open, .open, .merged])
        #expect(memory.lists == [.toReview, .authored])
        #expect(PullRequestFiles.load(from: url, now: now) == memory)
    }

    /// The review requests seen are kept by id, and a relaunch takes them back: one the first answer after it
    /// missed, coming back, is neither recalled nor announced; another account's are not taken.
    @Test func seenRequestsOutliveARelaunch() throws {
        let theirs = makePR(2, author: "sam")
        let before = PullRequestMemory(tracker(snapshot(authored: [], toReview: [theirs])), savedAt: now)
        #expect(before.requests == [PullRequestTracker.SeenRequest(id: "PR_2", yoursUpTo: nil)])

        // After the relaunch the search misses it, then finds it again.
        var after = tracker(snapshot(authored: [], toReview: []))
        after.restore(from: before)
        #expect(PullRequestRecall.changes(since: before, now: tracker(snapshot(authored: [], toReview: [theirs])), left: []).isEmpty)
        #expect(after.observe(snapshot(authored: [], toReview: [theirs]), left: []).isEmpty)

        var stranger = tracker(snapshot(viewer: "someone", authored: [], toReview: []))
        stranger.restore(from: before)
        #expect(stranger.seenRequests.isEmpty)

        // An older file has none, and reads as before.
        var old = before
        old.requests = nil
        let data = try JSONEncoder().encode(old)
        #expect(try JSONDecoder().decode(PullRequestMemory.self, from: data).requests == nil)
    }

    /// Unread rows are kept by id and come back after a relaunch, those still listed; another account's do not.
    @Test func unreadOutlivesARelaunch() throws {
        var before = tracker(snapshot(authored: [makePR(1), makePR(2), makePR(3)]))
        _ = before.observe(snapshot(authored: [makePR(1, review: .approved), makePR(2, review: .approved), makePR(3)]), left: [])
        before.markRead("PR_1")
        let memory = PullRequestMemory(before, savedAt: now)
        #expect(memory.unread == ["PR_2"])
        #expect(!memory.sameContent(as: PullRequestMemory(tracker(snapshot(authored: [makePR(1), makePR(2), makePR(3)])), savedAt: now)))

        var after = tracker(snapshot(authored: [makePR(1, review: .approved), makePR(2, review: .approved), makePR(3)]))
        #expect(after.unread.isEmpty, "the first answer after a launch is a baseline")
        after.restore(from: memory)
        #expect(after.unread == ["PR_2"])

        var gone = tracker(snapshot(authored: [makePR(1)]))
        gone.restore(from: memory)
        #expect(gone.unread.isEmpty, "only what is still listed")
        var stranger = tracker(snapshot(viewer: "someone", authored: [makePR(2)]))
        stranger.restore(from: memory)
        #expect(stranger.unread.isEmpty)
    }

    /// A file that is there but ignored is deleted.
    @Test func missingCorruptOldOrForeignIsAFirstRun() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pr-memory-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = PullRequestFiles.storeURL(in: AppDirectories.rooted(at: root))
        #expect(PullRequestFiles.load(from: url, now: now) == nil)

        let memory = PullRequestMemory(tracker(snapshot(authored: [makePR(1)])), savedAt: now)
        try PullRequestFiles.save(memory, to: url)
        #expect(PullRequestFiles.load(from: url, now: now.addingTimeInterval(7 * 86_400)) != nil, "a week to the second")
        #expect(PullRequestFiles.load(from: url, now: now.addingTimeInterval(7 * 86_400 + 1)) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path), "too old: deleted")

        var other = memory
        other.version = 2
        try PullRequestFiles.save(other, to: url)
        #expect(PullRequestFiles.load(from: url, now: now) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path), "another version: deleted")

        try Data("{ not json".utf8).write(to: url)
        #expect(PullRequestFiles.load(from: url, now: now) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path), "unreadable: deleted")
    }

    @Test func recallsWhatChangedByTheTrackersRules() {
        let before = PullRequestMemory(
            tracker(snapshot(authored: [makePR(1), makePR(2), makePR(3), makePR(4), makePR(5)], toReview: [makePR(8, author: "sam")])), savedAt: now
        )
        // 1 now fails, 2 is ready, 3 unchanged; 4 merged by someone, 5 merged by you; 9 is a new review request.
        let after = tracker(snapshot(
            authored: [makePR(1, checks: .failed), makePR(2, review: .approved), makePR(3)],
            toReview: [makePR(8, author: "sam"), makePR(9, author: "sam")]
        ))
        let left = [LeftPullRequest(id: "PR_4", outcome: .merged(by: "sam")), LeftPullRequest(id: "PR_5", outcome: .merged(by: "you"))]
        #expect(PullRequestRecall.missing(before, in: after) == ["PR_4", "PR_5"])
        let recall = PullRequestRecall.changes(since: before, now: after, left: left)
        #expect(recall.ids == ["PR_1", "PR_2", "PR_4", "PR_9"])
        #expect(recall.summary == "1 needs action, 1 to review, 1 ready to merge, 1 merged")
        #expect(recall.needsYou)
        let words = recall.announcement
        #expect(words?.leadingText == "While Niche was closed")
        #expect(words?.trailingText == "1 needs action, 1 to review, 1 ready to merge, 1 merged")
        #expect(words?.pullRequestID == nil)

        let news = PullRequestRecall.changes(since: before, now: tracker(snapshot(authored: [makePR(1), makePR(2), makePR(3)], toReview: [makePR(8, author: "sam")])), left: [
            LeftPullRequest(id: "PR_4", outcome: .merged(by: "sam")), LeftPullRequest(id: "PR_5", outcome: .closed(by: "sam")),
        ])
        #expect(news.summary == "1 merged, 1 closed")
        #expect(!news.needsYou)
    }

    /// The note reads naturally for one and for many.
    @Test func theSummaryAgreesWithItsCount() {
        var recall = PullRequestRecall()
        recall.needsAction = 1
        #expect(recall.summary == "1 needs action")
        recall.needsAction = 2
        recall.toReview = 1
        #expect(recall.summary == "2 need action, 1 to review")
    }

    /// Open in the memory only means GitHub had not yet worked out whether it merges: turning Ready to merge from
    /// there is no news. Your own pull request in To review is never a review request.
    @Test func openToReadyAndYourOwnAreNotRecalled() {
        let unknown = PullRequestMemory(tracker(snapshot(authored: [makePR(1, review: .approved, mergeable: .unknown)], toReview: [])), savedAt: now)
        #expect(unknown.entries.first?.headline == .open)
        let ready = tracker(snapshot(authored: [makePR(1, review: .approved)], toReview: [makePR(7)]))
        #expect(PullRequestRecall.changes(since: unknown, now: ready, left: []).isEmpty)
        let waiting = PullRequestMemory(tracker(snapshot(authored: [makePR(1)], toReview: [])), savedAt: now)
        #expect(PullRequestRecall.changes(since: waiting, now: ready, left: []).summary == "1 ready to merge")
    }

    /// A review not yet asked for is yours to ask: the row says "No reviewer yet", and the launch says nothing of
    /// it, whether the request was withdrawn while Niche was closed or the memory is from before rows said it.
    @Test func noReviewerYetIsNotRecalled() {
        let unreviewed = tracker(snapshot(authored: [makePR(1, review: .required, unreviewed: true)]))
        let asked = PullRequestMemory(tracker(snapshot(authored: [makePR(1, review: .required, pending: 1)])), savedAt: now)
        #expect(PullRequestRecall.changes(since: asked, now: unreviewed, left: []).isEmpty)
        let ready = PullRequestMemory(tracker(snapshot(authored: [makePR(1, review: .none)])), savedAt: now)
        #expect(PullRequestRecall.changes(since: ready, now: unreviewed, left: []).isEmpty)
        #expect(!PullRequestMemory(unreviewed, savedAt: now).entries.isEmpty)
        // Leaving it without an approval is no news either; an approval is.
        let before = PullRequestMemory(unreviewed, savedAt: now)
        #expect(PullRequestRecall.changes(since: before, now: tracker(snapshot(authored: [makePR(1, review: .none)])), left: []).isEmpty)
        #expect(PullRequestRecall.changes(since: before, now: tracker(snapshot(authored: [makePR(1, review: .approved)])), left: []).summary == "1 ready to merge")
    }

    /// Fixes pushed while Niche was closed are your own doing: quiet, as they are while it runs. Another round of
    /// changes asked for after a re-request is recalled.
    @Test func pushedFixesAreNotRecalled() {
        let asked = PullRequestMemory(tracker(snapshot(authored: [makePR(1, review: .changesRequested)])), savedAt: now)
        let pushed = tracker(snapshot(authored: [makePR(1, review: .changesPushed, head: "b")]))
        #expect(PullRequestRecall.changes(since: asked, now: pushed, left: []).isEmpty)
        let waiting = PullRequestMemory(tracker(snapshot(authored: [makePR(1, review: .reReviewRequested, pending: 1)])), savedAt: now)
        let again = tracker(snapshot(authored: [makePR(1, review: .changesRequested, head: "b")]))
        #expect(PullRequestRecall.changes(since: waiting, now: again, left: []).summary == "1 needs action")
    }

    @Test func recallsNothingForAnotherAccountOrAListThatWasOff() {
        let before = PullRequestMemory(tracker(snapshot(authored: [makePR(1)], toReview: nil)), savedAt: now)
        let failing = snapshot(authored: [makePR(1, checks: .failed)], toReview: [makePR(9, author: "sam")])
        #expect(PullRequestRecall.changes(since: before, now: tracker(failing), left: []).summary == "1 needs action", "To review was off")
        var someoneElse = failing
        someoneElse.viewer = "sam"
        #expect(PullRequestRecall.changes(since: before, now: tracker(someoneElse), left: []).isEmpty)
        // An id that is not one GitHub would give is never looked up.
        var odd = before
        odd.entries.append(.init(id: "PR_1 @file", number: 2, repository: "acme/widget", list: .authored, state: .open, headline: .open, changedAt: now))
        #expect(PullRequestRecall.missing(odd, in: tracker(failing)) == [])
    }

    /// The merged search fills Recently merged without a word: after a relaunch it is whole.
    @Test func theMergedSearchSeedsRecentlyMergedQuietly() {
        var tracker = PullRequestTracker()
        var answer = snapshot(authored: [makePR(1)])
        answer.merged = [MergedPullRequest(pullRequest: makePR(3), mergedAt: now)]
        #expect(tracker.observe(answer, left: []).isEmpty)
        #expect(tracker.merged.map(\.id) == ["PR_3"])
        #expect(tracker.observe(answer, left: []).isEmpty)
        #expect(tracker.merged.count == 1, "not added twice")
    }
}
