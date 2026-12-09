import Foundation
import NotchCore
import NotchCoreTesting
import Synchronization
import Testing
@testable import PullRequestsModule

/// A module wired to fakes: scripted gh, a hand-driven sleep and clock, a recording browser and clipboard.
@MainActor
final class Harness {
    let env: TestEnvironment
    let gh = FakeGitHub()
    let sleeper = ManualSleeper()
    let clock = TestClock()
    let installed = Installed(true)
    let gate = Gate()
    let outside = Outside()
    let tokens = FakeTokenStore()
    let web = FakeTransport()
    let module: PullRequestsModule

    @MainActor final class Outside {
        var opened: [URL] = []
        var copied: [String] = []
        var lowPower = false
    }

    init(seenDelay: Duration = .seconds(60), environment: [String: String] = ["HOME": "/Users/example"], oauthClientID: String = "") throws {
        env = try TestEnvironment()
        let sleeper = sleeper, clock = clock, installed = installed, outside = outside
        module = PullRequestsModule(
            runner: GatedRunner(gate: gate, inner: gh.runner),
            isExecutable: { $0 == "/opt/homebrew/bin/gh" && installed.on },
            environment: environment,
            now: { clock.now },
            sleep: { try await sleeper.sleep($0) },
            openURL: { outside.opened.append($0) },
            copy: { outside.copied.append($0) },
            isLowPower: { outside.lowPower },
            seenDelay: seenDelay,
            tokens: tokens,
            transport: web,
            oauthClientID: oauthClientID
        )
    }

    func start() async { await module.start(env.context(for: .pullRequests)) }

    /// Waits for the loop to finish a round and go to sleep.
    func waitForSleep(_ count: Int = 1) async {
        await waitUntil { sleeper.pending == 1 && sleeper.requested.count >= count && !module.isFetching }
    }

    /// Ends the current wait, a minute later on the clock; the loop asks again and goes back to sleep.
    func nextRound(after seconds: TimeInterval = 60) async {
        clock.advance(seconds)
        let before = sleeper.requested.count
        sleeper.wake()
        await waitForSleep(before + 1)
    }

    func cleanUp() { module.stop(); env.cleanUp() }
}

@MainActor @Suite struct ModuleTests {
    @Test func isAnOptInPageAfterBuilds() {
        let module = PullRequestsModule.sample()
        #expect(module.id == .pullRequests)
        #expect(module.title == "Pull requests")
        #expect(module.symbol == "arrow.triangle.pull")
        #expect(module.placement == .page(order: 65))
        #expect(CoreSettings.optInModules.contains(.pullRequests))
        #expect(PullRequestsModule.showAuthoredKey.name == "pullRequests.showAuthored")
        #expect(PullRequestsModule.showReviewRequestsKey.name == "pullRequests.showReviewRequests")
        #expect(PullRequestsModule.showBesideNotchKey.name == "pullRequests.showBesideNotch")
        #expect(PullRequestsModule.showTitlesInNotchKey.name == "pullRequests.showTitlesInNotch")
    }

    @Test func sampleShowsInventedRowsAndRunsNothing() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let module = PullRequestsModule.sample()
        await module.start(env.context(for: .pullRequests))
        #expect(module.status == .ready)
        #expect(module.sections.map(\.group) == PullRequestGroup.allCases, "the sample fills every group")
        let headlines = Set(module.rows.map(\.headline))
        #expect(headlines.isSuperset(of: [.reviewRequested, .checksFailed, .checksRunning, .changesRequested, .readyToMerge, .waitingForReview, .noReviewer, .draft, .merged]))
        #expect(module.rows.contains { $0.label == "Review requested" && $0.headline == .waitingForReview })
        #expect(module.rows.allSatisfy { $0.pullRequest.repository.hasPrefix("acme/") })
        #expect(module.rows.contains { $0.isUnread })
        #expect(module.liveActivity == nil)
        module.refreshNow()
        #expect(!module.isFetching)
        module.stop()
    }

    @Test func asksGhWithAQuietEnvironmentAndShowsTheRows() async throws {
        let h = try Harness(environment: ["HOME": "/Users/example", "GH_ENTERPRISE_TOKEN": "invented", "GH_HOST": "git.example.org"])
        defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1), PRJSON(number: 2, rollup: "PENDING", runs: ["IN_PROGRESS": 1])], toReview: [PRJSON(number: 5, author: "sam")])
        #expect(h.module.status == .loading)
        await h.start()
        await h.waitForSleep()
        let call = try #require(h.gh.listCalls.first)
        #expect(call.executable.path == "/opt/homebrew/bin/gh")
        #expect(call.environment == ["HOME": "/Users/example", "GH_PROMPT_DISABLED": "1", "NO_COLOR": "1", "GH_NO_UPDATE_NOTIFIER": "1"])
        #expect(call.arguments == PullRequestsCLI.listArguments(authored: true, toReview: true, mergedSince: h.clock.now.addingTimeInterval(-86_400)))
        #expect(h.module.status == .ready)
        #expect(h.module.viewer == "you")
        #expect(h.module.rows.map(\.id) == ["PR_5", "PR_2", "PR_1"])
        #expect(h.module.lastFetched == h.clock.now)
        // Checks running: the loop asks again in a minute.
        #expect(h.sleeper.requested == [.seconds(60)])
        #expect(h.module.liveActivity == nil, "the first answer is a baseline")
    }

    @Test func ghMissingAndSignedOutAreStatesOpeningThePanelRetries() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.installed.on = false
        await h.start()
        await h.waitForSleep()
        #expect(h.module.status == .ghMissing)
        #expect(h.module.prompt?.action == .copy(command: "brew install gh"))
        #expect(h.gh.calls.isEmpty)
        #expect(h.sleeper.requested == [.seconds(300)])

        h.installed.on = true
        h.gh.list(CommandResult(status: 4, stderr: Data("To get started with GitHub CLI, please run:  gh auth login".utf8)))
        h.module.pageAppeared()
        await waitUntil { h.module.status == .signedOut }
        #expect(h.module.status == .signedOut)
        #expect(h.module.prompt?.action == .copy(command: "gh auth login"))
        h.module.copyCommand("gh auth login")
        #expect(h.outside.copied == ["gh auth login"])

        // Opened again within 30 seconds: gh is not run again.
        h.gh.list(authored: [PRJSON(number: 1)])
        let calls = h.gh.calls.count
        h.module.pageDisappeared()
        h.module.pageAppeared()
        await h.waitForSleep()
        #expect(h.gh.calls.count == calls, "once in 30 seconds")
        #expect(h.module.status == .signedOut)

        h.clock.advance(31)
        h.module.pageDisappeared()
        h.module.pageAppeared()
        await waitUntil { h.module.status == .ready }
        #expect(h.module.rows.map(\.id) == ["PR_1"])
    }

    /// A list asked for that comes back `null` beside GraphQL's `errors` (gh exits 1) is a failed round: the rows
    /// stay, and what changes meanwhile is said, rather than the next answer being taken as a silent baseline.
    @Test func aListThatComesBackNullIsAFailure() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.outside.lowPower = true  // no feed: every command is the list or a lookup
        h.gh.list(authored: [PRJSON(number: 1)], toReview: [PRJSON(number: 2, author: "sam")])
        await h.start()
        await h.waitForSleep()
        #expect(Set(h.module.rows.map(\.id)) == ["PR_1", "PR_2"])

        let partial = GraphQL.list(viewer: "you", authored: [PRJSON(number: 1)], toReview: nil)
            .replacingOccurrences(of: #"{"data":{"#, with: #"{"errors":[{"message":"Something went wrong"}],"data":{"toReview":null,"#)
        h.gh.list(CommandResult(status: 1, stdout: Data(partial.utf8)))
        await h.nextRound()
        #expect(h.module.problem == .unreadable)
        #expect(Set(h.module.rows.map(\.id)) == ["PR_1", "PR_2"], "the review request stays")
        #expect(h.gh.lookupCalls.isEmpty, "nothing is taken to have left")

        h.gh.list(authored: [PRJSON(number: 1)], toReview: [PRJSON(number: 2, author: "sam"), PRJSON(number: 3, author: "kim")])
        await h.nextRound()
        #expect(h.module.problem == nil)
        #expect(h.module.liveActivity?.trailingText == "Review requested", "not a silent baseline")
    }

    @Test func aFailedRoundKeepsTheRowsAndBacksOff() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.start()
        await h.waitForSleep()
        h.gh.list(CommandResult(status: 1, stdout: Data(Recorded.errorsOnly.utf8)))
        await h.nextRound()
        await h.nextRound()
        #expect(h.sleeper.requested == [.seconds(300), .seconds(60), .seconds(120)])
        #expect(h.module.status == .ready)
        #expect(h.module.rows.map(\.id) == ["PR_1"])
        #expect(h.module.problemLine == "GitHub did not answer. Tries again in 2 min.")

        h.gh.list(authored: [PRJSON(number: 1)])
        await h.nextRound()
        #expect(h.sleeper.requested.last == .seconds(300))
        #expect(h.module.problemLine == nil)
    }

    @Test func aFirstAnswerThatFailsSaysSo() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(CommandResult(status: 0, timedOut: true))
        await h.start()
        await h.waitForSleep()
        #expect(h.module.status == .failed)
        #expect(h.module.prompt?.title == "GitHub did not answer")
        #expect(h.module.prompt?.message == "Tries again in 1 min.")
    }

    @Test func lowPowerHoldsTheLongWait() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.outside.lowPower = true
        h.gh.list(authored: [PRJSON(number: 1, rollup: "PENDING", runs: ["QUEUED": 1])])
        await h.start()
        await h.waitForSleep()
        #expect(h.sleeper.requested == [.seconds(300)])
    }

    @Test func aChangeIsAnnouncedForItsTime() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1, title: "Fix the login", rollup: "PENDING", runs: ["IN_PROGRESS": 1])])
        await h.start()
        await h.waitForSleep()
        #expect(h.module.liveActivity == nil)

        h.gh.list(authored: [PRJSON(number: 1, title: "Fix the login", rollup: "FAILURE", runs: ["FAILURE": 1])])
        await h.nextRound()
        let activity = try #require(h.module.liveActivity)
        #expect(activity.id == "pullRequests.changed")
        #expect(activity.module == .pullRequests)
        #expect(activity.priority == .passive)
        #expect(activity.leading == .symbol("xmark.circle", tint: .failed), "the row's mark")
        #expect(activity.leadingText == "Fix the login")
        #expect(activity.trailingText == "Checks failed")
        #expect(activity.expiresAt == h.clock.now.addingTimeInterval(30), "needs you: 30 s")
        #expect(h.module.announcedID == "PR_1")
        #expect(h.module.rows.first?.isUnread == true)

        // Titles turned off hide the one already showing.
        h.env.settings.set(PullRequestsModule.showTitlesInNotchKey, false)
        #expect(h.module.liveActivity?.leadingText == "1 pull request")
        #expect(h.module.liveActivity?.trailingText == "Checks failed")

        h.gh.list(authored: [PRJSON(number: 1, title: "Fix the login", head: "new", rollup: "SUCCESS")])
        await h.nextRound()
        let good = try #require(h.module.liveActivity)
        #expect(good.trailingText == "Checks passed")
        #expect(good.leadingText == "1 pull request")
        #expect(good.expiresAt == h.clock.now.addingTimeInterval(8), "good news: 8 s")
        h.env.settings.set(PullRequestsModule.showTitlesInNotchKey, true)
        #expect(h.module.liveActivity?.leadingText == "Fix the login")

        h.env.settings.set(PullRequestsModule.showBesideNotchKey, false)
        #expect(h.module.liveActivity == nil)
    }

    /// Yours read from gh: one asked of someone says so without naming them, one asked of no one says so in Needs action, a reviewed one
    /// keeps its review's state and a draft its own. A request withdrawn says nothing beside the notch.
    @Test func showsWhetherAReviewWasAskedFor() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        let asked = PRJSON(number: 1, requested: ["emil"], filteredCount: 0)
        let unasked = PRJSON(number: 2, filteredCount: 0)
        let approved = PRJSON(number: 3, reviewDecision: "APPROVED", reviews: [("sam", "APPROVED", "c0ffee")], filteredCount: 1)
        var draft = PRJSON(number: 4, reviewDecision: nil, filteredCount: 0)
        draft.isDraft = true
        h.gh.list(authored: [asked, unasked, approved, draft])
        await h.start()
        await h.waitForSleep()
        func row(_ id: String) -> PullRequestRow? { h.module.rows.first { $0.id == id } }
        #expect(row("PR_1")?.label == "Review requested")
        #expect(row("PR_1")?.group == .waiting)
        #expect(row("PR_2")?.label == "No reviewer yet")
        #expect(row("PR_2")?.group == .needsAction)
        #expect(row("PR_3")?.label == "Ready to merge")
        #expect(row("PR_4")?.label == "Draft")
        #expect(row("PR_4")?.group == .drafts)

        var withdrawn = asked
        withdrawn.requested = []
        h.gh.list(authored: [withdrawn, unasked, approved, draft])
        await h.nextRound()
        #expect(row("PR_1")?.label == "No reviewer yet")
        #expect(h.module.liveActivity == nil, "your own to ask: nothing beside the notch")
    }

    @Test func nothingIsAnnouncedWhileThePageShows() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1, rollup: "PENDING", runs: ["IN_PROGRESS": 1])])
        await h.start()
        await h.waitForSleep()
        h.module.pageAppeared()
        h.gh.list(authored: [PRJSON(number: 1, rollup: "FAILURE", runs: ["FAILURE": 1])])
        await h.nextRound()
        #expect(h.module.liveActivity == nil)
        #expect(h.module.rows.first?.headline == .checksFailed)

        // Put away, the next change speaks.
        h.module.pageDisappeared()
        h.gh.list(authored: [PRJSON(number: 1, rollup: "FAILURE", runs: ["FAILURE": 1], comments: [("c1", "sam", 5, false)])])
        await h.nextRound()
        #expect(h.module.liveActivity?.trailingText == "New comment")
    }

    /// A row is unread from a change until it is opened from its row: being seen on the page does not read it. Read,
    /// it stays read across a relaunch; what is still unread stays so.
    @Test func aRowStaysUnreadUntilOpened() async throws {
        let h = try Harness(seenDelay: .milliseconds(30)); defer { h.cleanUp() }
        CoreSettings.setEnabled(.pullRequests, true, in: h.env.settings)
        let url = PullRequestFiles.storeURL(in: h.env.directories)
        h.gh.list(authored: [PRJSON(number: 1), PRJSON(number: 2)])
        await h.start()
        await h.waitForSleep()
        #expect(!h.module.rows.contains { $0.isUnread }, "the first answer marks nothing")

        h.gh.list(authored: [PRJSON(number: 1, comments: [("c1", "sam", 5, false)])])
        h.gh.lookup(CommandResult(status: 0, stdout: Data(GraphQL.lookup([("PR_2", "MERGED", "sam")]).utf8)))
        await h.nextRound()
        #expect(h.gh.lookupCalls.last?.arguments.last == "ids[]=PR_2")
        #expect(h.module.rows.map(\.headline) == [.newComment, .merged])
        #expect(h.module.rows.allSatisfy { $0.isUnread })

        h.module.pageAppeared()
        await waitUntil { h.module.rows.first?.headline != .newComment }
        #expect(h.module.rows.allSatisfy { $0.isUnread }, "seen is not read")
        #expect(h.module.rows.count == 2, "the merged row stays while the page shows")
        h.module.pageDisappeared()
        #expect(h.module.rows.map(\.id) == ["PR_1", "PR_2"], "and after: it is kept by time, not by being seen")

        let first = try #require(h.module.rows.first)
        h.module.open(first)
        #expect(h.outside.opened == [URL(string: "https://github.com/acme/widget/pull/1")!])
        #expect(h.module.rows.map(\.isUnread) == [false, true])
        #expect(PullRequestFiles.load(from: url, now: h.clock.now)?.unread == ["PR_2"], "written as it is read")

        // Quit and opened again: the file brings back what is unread, and only that.
        h.gh.list(authored: [PRJSON(number: 1, comments: [("c1", "sam", 5, false)])], merged: [(number: 2, at: "2026-03-01T09:30:00Z")])
        h.module.stop()
        await h.start()
        await h.waitForSleep(3)
        #expect(h.module.rows.map(\.id) == ["PR_1", "PR_2"])
        #expect(h.module.rows.map(\.isUnread) == [false, true])
    }

    /// A person's comment moves the row to Needs action as "New comment" until the page has been seen; a bot's does
    /// not, and failed checks still outrank it.
    @Test func aCommentNeedsActionUntilSeen() async throws {
        let h = try Harness(seenDelay: .milliseconds(30)); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1), PRJSON(number: 2), PRJSON(number: 3)])
        await h.start()
        await h.waitForSleep()
        h.gh.list(authored: [
            PRJSON(number: 1, comments: [("c1", "sam", 5, false)]),
            PRJSON(number: 2, comments: [("c2", "preview-bot", 5, true)]),
            PRJSON(number: 3, rollup: "FAILURE", runs: ["FAILURE": 1], comments: [("c3", "sam", 5, false)]),
        ])
        await h.nextRound()
        func row(_ id: String) -> PullRequestRow? { h.module.rows.first { $0.id == id } }
        #expect(row("PR_1")?.headline == .newComment)
        #expect(row("PR_1")?.group == .needsAction)
        #expect(row("PR_2")?.headline == .waitingForReview, "a bot's comment moves nothing")
        #expect(row("PR_2")?.isUnread == false, "nor leaves it unread")
        #expect(row("PR_3")?.headline == .checksFailed)

        h.module.pageAppeared()
        await waitUntil { h.module.rows.first { $0.id == "PR_1" }?.headline == .waitingForReview }
        #expect(row("PR_1")?.headline == .waitingForReview, "seen: back where it was")
        #expect(row("PR_1")?.group == .waiting)
        h.module.pageDisappeared()
    }

    /// Recently merged holds a merge for a rolling day from GitHub's `mergedAt`, on the module's clock.
    @Test func aMergeLeavesRecentlyMergedAfterADay() async throws {
        let h = try Harness(seenDelay: .milliseconds(30)); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1), PRJSON(number: 2)])
        await h.start()
        await h.waitForSleep()
        h.module.pageAppeared()
        h.gh.list(authored: [PRJSON(number: 1)])
        h.gh.lookup(CommandResult(status: 0, stdout: Data(GraphQL.lookup([("PR_2", "MERGED", "sam")], mergedAt: "2026-03-01T10:00:00Z").utf8)))
        await h.nextRound()
        #expect(h.module.sections.last?.group == .recentlyMerged, "merged while the page is open: shown")
        #expect(h.module.sections.last?.rows.map(\.id) == ["PR_2"])
        h.module.pageDisappeared()

        await h.nextRound(after: 23 * 3600 - 60)
        #expect(h.module.rows.map(\.id) == ["PR_1", "PR_2"], "23 hours after it merged")
        await h.nextRound(after: 2 * 3600)
        #expect(h.module.rows.map(\.id) == ["PR_1"], "25 hours after: gone by itself")
    }

    /// Shown for less than the moment it takes, nothing counts as seen, and the note beside the notch stays.
    @Test func aGlanceIsNotSeeing() async throws {
        let h = try Harness(seenDelay: .milliseconds(30)); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.start()
        await h.waitForSleep()
        h.gh.list(authored: [PRJSON(number: 1, comments: [("c1", "sam", 5, false)])])
        await h.nextRound()
        #expect(h.module.announcedID == "PR_1")
        h.module.pageAppeared()
        #expect(h.module.announcedID == "PR_1", "its mark is still the hero while the panel opens")
        h.module.pageDisappeared()
        try await Task.sleep(for: .milliseconds(120))
        #expect(h.module.rows.first?.headline == .newComment)
        #expect(h.module.liveActivity != nil)

        // Looked at for longer, it is seen, and has no more to say beside the notch; it stays unread until opened.
        h.module.pageAppeared()
        await waitUntil { h.module.liveActivity == nil }
        #expect(h.module.rows.first?.headline == .waitingForReview)
        #expect(h.module.rows.first?.isUnread == true)
        #expect(h.module.liveActivity == nil)
    }

    @Test func showingThePageRefreshesOnlyWhenStale() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        await h.start()
        await h.waitForSleep()
        let calls = h.gh.listCalls.count
        h.clock.advance(20)
        h.module.pageAppeared()
        await settle()
        #expect(h.gh.listCalls.count == calls)
        h.module.pageDisappeared()

        h.clock.advance(15)
        h.module.pageAppeared()
        await waitUntil { h.gh.listCalls.count > calls && h.sleeper.pending == 1 }
        #expect(h.gh.listCalls.count == calls + 1)
    }

    /// Opening the panel refreshes an answer older than 30 s, once: opened again within 30 s, or while backing off,
    /// it asks nothing. Here GitHub's feed is unavailable, so the open asks the query.
    @Test func openingThePanelRefreshesOnceInThirtySeconds() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.start()
        await h.waitForSleep()
        #expect(h.gh.listCalls.count == 1)
        func open(after seconds: TimeInterval) async {
            h.clock.advance(seconds)
            h.module.pageAppeared()
            await settle()
            await waitUntil { h.sleeper.pending == 1 && !h.module.isFetching }
            h.module.pageDisappeared()
        }
        await open(after: 40)
        #expect(h.gh.listCalls.count == 2, "open: refreshed")
        await open(after: 10)
        #expect(h.gh.listCalls.count == 2, "again at 10 s: nothing")
        await open(after: 30)
        #expect(h.gh.listCalls.count == 3, "at 40 s: refreshed")

        h.gh.list(CommandResult(status: 0, timedOut: true))
        await open(after: 40)
        #expect(h.gh.listCalls.count == 4, "refreshed, and failed")
        await open(after: 40)
        #expect(h.gh.listCalls.count == 4, "backing off: nothing")
    }

    /// Opening the panel runs the query, even with the feed unchanged, since GitHub's feed never shows your own pull
    /// requests: one you just opened would be missing. Never again within 30 seconds.
    @Test func openingThePanelRunsTheQueryEvenWhenTheFeedIsUnchanged() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.feed(etag: #"W/"one""#)
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.start()
        await h.waitForSleep()
        #expect(h.gh.listCalls.count == 1)
        func open(after seconds: TimeInterval) async {
            h.clock.advance(seconds)
            h.module.pageAppeared()
            await settle()
            await waitUntil { h.sleeper.pending == 1 && !h.module.isFetching }
            h.module.pageDisappeared()
        }
        h.gh.feedUnchanged()
        h.gh.list(authored: [PRJSON(number: 1), PRJSON(number: 2)])
        await open(after: 70)
        #expect(h.gh.listCalls.count == 2, "the feed is unchanged, and the query runs anyway")
        #expect(h.module.sections.flatMap(\.rows).count == 2, "the pull request you opened shows")
        await open(after: 10)
        #expect(h.gh.listCalls.count == 2, "opened again within 30 s: nothing")
        await open(after: 40)
        #expect(h.gh.listCalls.count == 3)
        #expect(h.module.nextAttempt == h.clock.now.addingTimeInterval(300))
    }

    /// Low Power Mode slows the loop, not opening the panel: someone opening it wants to see it now.
    @Test func openingThePanelInLowPowerStillAsks() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.outside.lowPower = true
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.start()
        await h.waitForSleep()
        h.clock.advance(60)
        h.module.pageAppeared()
        await waitUntil { h.gh.listCalls.count == 2 && h.sleeper.pending == 1 && !h.module.isFetching }
        #expect(h.gh.listCalls.count == 2)
        #expect(h.gh.feedCalls.isEmpty, "Low Power Mode never asks the feed")
        h.module.pageDisappeared()
    }

    /// Between queries the loop asks the notifications feed every minute; a `304` costs nothing and asks nothing more,
    /// a new ETag asks the query at once, and the query still comes when its own cadence is due.
    @Test func theFeedAsksTheQueryOnlyWhenItChanged() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.feed(etag: #"W/"one""#)
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.start()
        await h.waitForSleep()
        #expect(h.gh.feedCalls.count == 1, "the query's turn sets the ETag first")
        #expect(h.gh.listCalls.count == 1)
        #expect(h.sleeper.requested == [.seconds(60)])
        #expect(h.module.nextAttempt == h.clock.now.addingTimeInterval(300), "the query is still due in five minutes")

        h.gh.feedUnchanged()
        await h.nextRound()
        #expect(h.gh.feedCalls.last?.arguments.contains(#"If-None-Match: W/"one""#) == true)
        #expect(h.gh.listCalls.count == 1, "a 304 asks nothing more")
        let fetched = h.module.lastFetched
        #expect(fetched == h.clock.now.addingTimeInterval(-60), "a feed answer is not a refresh")

        h.gh.feed(etag: #"W/"two""#)
        h.gh.list(authored: [PRJSON(number: 1), PRJSON(number: 2)])
        await h.nextRound()
        #expect(h.gh.listCalls.count == 2, "a new ETag asks at once")
        #expect(h.module.rows.map(\.id).contains("PR_2"))

        // Five minutes on, the safety net asks whatever the feed says.
        h.gh.feedUnchanged()
        for _ in 0..<4 { await h.nextRound() }
        #expect(h.gh.listCalls.count == 2)
        await h.nextRound()
        #expect(h.gh.listCalls.count == 3)
        #expect(h.sleeper.requested.allSatisfy { $0 == .seconds(60) })
    }

    /// GitHub's `X-Poll-Interval` is honoured; an unavailable feed leaves the loop on its cadence.
    @Test func theFeedKeepsItsIntervalOrStandsAside() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.feed(etag: #"W/"one""#, pollInterval: 120)
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.start()
        await h.waitForSleep()
        #expect(h.sleeper.requested == [.seconds(120)])

        h.gh.feed(CommandResult(status: 1, stdout: Data(Included.unauthorized.utf8), stderr: Data("gh: Bad credentials (HTTP 401)".utf8)))
        await h.nextRound(after: 120)
        #expect(h.sleeper.requested.last == .seconds(180), "straight to the query's own time")
        #expect(h.module.status == .ready, "the feed's failure is not the page's")
    }

    @Test func noFeedWhileSavingPowerOrBackingOff() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.outside.lowPower = true
        h.gh.feed(etag: #"W/"one""#)
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.start()
        await h.waitForSleep()
        #expect(h.gh.feedCalls.isEmpty)
        #expect(h.sleeper.requested == [.seconds(300)])

        h.outside.lowPower = false
        h.gh.list(CommandResult(status: 0, timedOut: true))
        await h.nextRound(after: 300)
        #expect(h.sleeper.requested.last == .seconds(60), "backs off with the query alone")
        await h.nextRound()
        #expect(h.gh.feedCalls.count == 1, "asked once, before the round that failed, and not while backing off")
    }

    /// After the Mac wakes, whatever changed is one summary.
    @Test func afterWakingOneSummary() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1, rollup: "PENDING", runs: ["IN_PROGRESS": 1]), PRJSON(number: 2)])
        await h.start()
        await h.waitForSleep()
        h.module.macWoke()
        await h.waitForSleep(2)
        #expect(h.sleeper.requested.last == .seconds(5), "asks a moment after waking")
        h.gh.list(authored: [PRJSON(number: 1, rollup: "FAILURE", runs: ["FAILURE": 1]), PRJSON(number: 2, reviewDecision: "CHANGES_REQUESTED")])
        await h.nextRound(after: 5)
        #expect(h.module.liveActivity?.leadingText == "2 pull requests")
        #expect(h.module.liveActivity?.trailingText == "Updated")
    }

    @Test func aLongGapIsOneSummaryToo() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1, rollup: "PENDING", runs: ["IN_PROGRESS": 1])])
        await h.start()
        await h.waitForSleep()
        h.gh.list(authored: [PRJSON(number: 1, rollup: "FAILURE", runs: ["FAILURE": 1])])
        await h.nextRound(after: 601)
        #expect(h.module.liveActivity?.trailingText == "Updated")
    }

    /// Turning a list on starts it from a fresh baseline: nothing in it is news.
    @Test func turningAListOnIsSilent() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1)], toReview: [])
        await h.start()
        await h.waitForSleep()
        h.module.setShows(.toReview, false)
        await h.waitForSleep(2)
        #expect(h.gh.listCalls.last?.arguments.suffix(1) == ["withToReview=false"])
        h.gh.list(authored: [PRJSON(number: 1)], toReview: [PRJSON(number: 7, author: "sam")])
        h.module.setShows(.toReview, true)
        await waitUntil { h.module.rows.contains { $0.id == "PR_7" } && h.sleeper.pending == 1 }
        #expect(h.module.liveActivity == nil)
        #expect(!h.module.rows.contains { $0.isUnread })

        // Both off: nothing is asked, and the page says how to choose.
        let calls = h.gh.calls.count
        h.module.setShows(.authored, false)
        h.module.setShows(.toReview, false)
        await h.waitForSleep(4)
        #expect(h.module.status == .nothingChosen)
        #expect(h.gh.calls.count == calls)
    }

    @Test func aReviewRequestIsAnnounced() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [], toReview: [])
        await h.start()
        await h.waitForSleep()
        h.gh.list(authored: [], toReview: [PRJSON(number: 9, title: "Add retries", author: "sam")])
        await h.nextRound()
        #expect(h.module.liveActivity?.trailingText == "Review requested")
        #expect(h.module.liveActivity?.leadingText == "Add retries")
    }

    @Test func anAnswerArrivingAfterStopIsDropped() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        await h.start()
        await h.waitForSleep()
        h.gate.close()
        h.gh.list(authored: [PRJSON(number: 1)])
        h.module.refreshNow()
        await waitUntil { h.gate.waiting == 1 }
        h.module.stop()
        h.gate.open()
        await settle()
        #expect(h.module.rows.isEmpty)
        #expect(h.module.lastFetched == nil)
        #expect(!h.module.isFetching)
    }

    /// The same answer, not stopped, is used: the test above can fail.
    @Test func anAnswerArrivingLateIsUsedWhileRunning() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        await h.start()
        await h.waitForSleep()
        h.gate.close()
        h.gh.list(authored: [PRJSON(number: 1)])
        h.module.refreshNow()
        await waitUntil { h.gate.waiting == 1 }
        h.gate.open()
        await waitUntil { !h.module.rows.isEmpty }
        #expect(h.module.rows.map(\.id) == ["PR_1"])
    }

    @Test func stopDropsALateAnswer() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        await h.start()
        await h.waitForSleep()
        h.module.stop()
        #expect(h.sleeper.pending == 0)
        #expect(h.module.nextAttempt == nil, "a stopped loop tries nothing")
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.module.refresh()
        #expect(h.module.rows.isEmpty)
        #expect(h.module.lastFetched == nil)
    }

    @Test func rowsOpenAndCopyTheirAddress() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 3)])
        await h.start()
        await h.waitForSleep()
        let row = try #require(h.module.rows.first)
        h.module.open(row)
        h.module.copyLink(row)
        #expect(h.outside.opened == [URL(string: "https://github.com/acme/widget/pull/3")!])
        #expect(h.outside.copied == ["https://github.com/acme/widget/pull/3"])
    }

    /// "Mark as Read" takes the dot away without opening the pull request, and the file keeps it read.
    @Test func markAsReadReadsARowWithoutOpeningIt() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        let url = PullRequestFiles.storeURL(in: h.env.directories)
        h.gh.list(authored: [PRJSON(number: 1), PRJSON(number: 2)])
        await h.start()
        await h.waitForSleep()
        h.gh.list(authored: [
            PRJSON(number: 1, comments: [("c1", "sam", 5, false)]), PRJSON(number: 2, comments: [("c2", "sam", 5, false)]),
        ])
        await h.nextRound()
        #expect(h.module.rows.allSatisfy { $0.isUnread })

        let first = try #require(h.module.rows.first { $0.id == "PR_1" })
        h.module.markRead(first)
        #expect(h.outside.opened.isEmpty, "nothing opens")
        #expect(h.module.rows.first { $0.id == "PR_1" }?.isUnread == false)
        #expect(h.module.rows.first { $0.id == "PR_2" }?.isUnread == true)
        #expect(PullRequestFiles.load(from: url, now: h.clock.now)?.unread == ["PR_2"])
    }

    /// A row with no address to open is still read by clicking it.
    @Test func aRowWithoutAnAddressIsReadByOpeningIt() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 3, host: "example.com")])
        await h.start()
        await h.waitForSleep()
        h.gh.list(authored: [PRJSON(number: 3, comments: [("c1", "sam", 5, false)], host: "example.com")])
        await h.nextRound()
        let row = try #require(h.module.rows.first)
        #expect(row.pullRequest.url == nil)
        #expect(row.isUnread)
        h.module.open(row)
        #expect(h.outside.opened.isEmpty)
        #expect(h.module.rows.first?.isUnread == false)
    }
}

/// The memory across launches, through the module.
@MainActor @Suite struct ModuleMemoryTests {
    @Test func theFirstAnswerAfterALaunchSaysWhatChangedOnce() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        let url = PullRequestFiles.storeURL(in: h.env.directories)
        var before = PullRequestTracker()
        _ = before.observe(snapshot(authored: [makePR(1), makePR(2), makePR(4)], toReview: []), left: [])
        try PullRequestFiles.save(PullRequestMemory(before, savedAt: h.clock.now.addingTimeInterval(-3600)), to: url)

        h.gh.list(
            authored: [PRJSON(number: 1, rollup: "FAILURE", runs: ["FAILURE": 1]), PRJSON(number: 2)],
            merged: [(number: 4, at: "2026-03-01T09:30:00Z")]
        )
        h.gh.lookup(CommandResult(status: 0, stdout: Data(GraphQL.lookup([("PR_4", "MERGED", "sam")], mergedAt: "2026-03-01T09:30:00Z").utf8)))
        await h.start()
        await h.waitForSleep()
        #expect(h.gh.lookupCalls.count == 1, "the one that left is looked up")
        let activity = try #require(h.module.liveActivity)
        #expect(activity.leadingText == "While Niche was closed")
        #expect(activity.trailingText == "1 needs action, 1 merged")
        #expect(Set(h.module.rows.filter(\.isUnread).map(\.id)) == ["PR_1", "PR_4"])
        #expect(h.module.sections.last?.group == .recentlyMerged)

        // Only the first answer recalls; the memory now says what was seen.
        let saved = try #require(PullRequestFiles.load(from: url, now: h.clock.now))
        #expect(saved.entries.first { $0.id == "PR_1" }?.headline == .checksFailed)
        #expect(saved.entries.first { $0.id == "PR_4" }?.state == .merged)
    }

    @Test func withoutAMemoryTheFirstAnswerIsSilentAndRemembered() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.gh.list(authored: [PRJSON(number: 1, rollup: "FAILURE", runs: ["FAILURE": 1])], merged: [(number: 4, at: "2026-03-01T09:30:00Z")])
        await h.start()
        await h.waitForSleep()
        #expect(h.module.liveActivity == nil)
        #expect(h.module.rows.map(\.id) == ["PR_1", "PR_4"], "Recently merged is whole without having seen the merge")
        #expect(PullRequestFiles.load(from: PullRequestFiles.storeURL(in: h.env.directories), now: h.clock.now)?.entries.count == 2)
    }

    @Test func aCorruptMemoryIsAFirstRun() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        let url = PullRequestFiles.storeURL(in: h.env.directories)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("nonsense".utf8).write(to: url)
        h.gh.list(authored: [PRJSON(number: 1, rollup: "FAILURE", runs: ["FAILURE": 1])])
        await h.start()
        await h.waitForSleep()
        #expect(h.module.liveActivity == nil)
        #expect(PullRequestFiles.load(from: url, now: h.clock.now) != nil, "written afresh")
    }

    /// Turned off in Settings, the memory goes; stopped as Niche quits, it stays for the next launch.
    @Test func turningOffDeletesTheMemoryQuittingKeepsIt() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        let url = PullRequestFiles.storeURL(in: h.env.directories)
        CoreSettings.setEnabled(.pullRequests, true, in: h.env.settings)
        h.gh.list(authored: [PRJSON(number: 1)])
        await h.start()
        await h.waitForSleep()
        #expect(FileManager.default.fileExists(atPath: url.path))
        h.module.stop()
        #expect(FileManager.default.fileExists(atPath: url.path), "quitting keeps it")

        await h.start()
        await h.waitForSleep(2)
        CoreSettings.setEnabled(.pullRequests, false, in: h.env.settings)
        h.module.stop()
        #expect(!FileManager.default.fileExists(atPath: url.path), "turned off, nothing is left")
    }

    /// The loop restarted while the recall's lookup was on its way: the note is not lost, the next answer says it.
    @Test func aRestartDuringTheRecallKeepsIt() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.outside.lowPower = true  // no feed: every command is the list or a lookup
        var before = PullRequestTracker()
        _ = before.observe(snapshot(authored: [makePR(1), makePR(4)], toReview: []), left: [])
        try PullRequestFiles.save(
            PullRequestMemory(before, savedAt: h.clock.now.addingTimeInterval(-3600)), to: PullRequestFiles.storeURL(in: h.env.directories)
        )
        h.gh.list(authored: [PRJSON(number: 1)])
        h.gh.lookup(CommandResult(status: 0, stdout: Data(GraphQL.lookup([("PR_4", "MERGED", "sam")]).utf8)))
        h.gate.close()
        await h.start()
        await waitUntil { h.gate.waiting == 1 }
        h.gate.release()
        await waitUntil { h.gate.waiting == 1 && h.gh.calls.count == 1 }
        #expect(h.gh.lookupCalls.isEmpty)
        // The recall's lookup is held; the panel's refresh restarts the loop under it.
        h.module.refreshNow()
        await waitUntil { h.gate.waiting == 2 }
        h.gate.open()
        await waitUntil { h.module.liveActivity != nil }
        #expect(h.module.liveActivity?.leadingText == "While Niche was closed")
        #expect(h.module.liveActivity?.trailingText == "1 merged")
    }

    /// The recall's lookup failed: nothing is said yet, the file keeps the last run's memory, and the next answer,
    /// whose lookup works, says what changed.
    @Test func aFailedRecallLookupKeepsTheMemory() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.outside.lowPower = true  // no feed: every command is the list or a lookup
        let url = PullRequestFiles.storeURL(in: h.env.directories)
        var before = PullRequestTracker()
        _ = before.observe(snapshot(authored: [makePR(1), makePR(4)], toReview: []), left: [])
        let memory = PullRequestMemory(before, savedAt: h.clock.now.addingTimeInterval(-3600))
        try PullRequestFiles.save(memory, to: url)
        h.gh.list(authored: [PRJSON(number: 1)])
        h.gh.lookup(CommandResult(status: 1, stderr: Data("gh: HTTP 502".utf8)))
        await h.start()
        await h.waitForSleep()
        #expect(h.gh.lookupCalls.count == 1)
        #expect(h.module.liveActivity == nil)
        #expect(PullRequestFiles.load(from: url, now: h.clock.now) == memory, "not written over")

        h.gh.lookup(CommandResult(status: 0, stdout: Data(GraphQL.lookup([("PR_4", "MERGED", "sam")]).utf8)))
        await h.nextRound(after: 300)
        #expect(h.module.liveActivity?.leadingText == "While Niche was closed")
        #expect(h.module.liveActivity?.trailingText == "1 merged")
        #expect(PullRequestFiles.load(from: url, now: h.clock.now)?.entries.map(\.id) == ["PR_1"], "written once said")
    }

    /// What changed after the first answer was said as it happened: a recall that waited on its lookup still says
    /// only what changed while Niche was closed, not that again.
    @Test func aLateRecallDoesNotRepeatWhatWasSaidSince() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.outside.lowPower = true
        let url = PullRequestFiles.storeURL(in: h.env.directories)
        var before = PullRequestTracker()
        _ = before.observe(snapshot(authored: [makePR(1), makePR(4)], toReview: []), left: [])
        try PullRequestFiles.save(PullRequestMemory(before, savedAt: h.clock.now.addingTimeInterval(-3600)), to: url)
        h.gh.list(authored: [PRJSON(number: 1)])
        h.gh.lookup(CommandResult(status: 1, stderr: Data("gh: HTTP 502".utf8)))
        await h.start()
        await h.waitForSleep()
        #expect(h.module.liveActivity == nil)

        // Checks fail on #1 after the first answer: said now, by the round itself.
        h.gh.list(authored: [PRJSON(number: 1, rollup: "FAILURE", runs: ["FAILURE": 1])])
        h.gh.lookup(CommandResult(status: 0, stdout: Data(GraphQL.lookup([("PR_4", "MERGED", "sam")]).utf8)))
        await h.nextRound(after: 300)
        #expect(h.module.liveActivity?.leadingText == "While Niche was closed")
        #expect(h.module.liveActivity?.trailingText == "1 merged", "the failed checks are not counted again")
    }

    @Test func theSampleWritesNothing() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let module = PullRequestsModule.sample()
        await module.start(env.context(for: .pullRequests))
        #expect(!FileManager.default.fileExists(atPath: PullRequestFiles.storeURL(in: env.directories).path))
        module.stop()
    }
}
