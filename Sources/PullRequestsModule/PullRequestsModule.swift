import AppKit
import GitHubSupport
import NotchCore
import Observation
import os
import SwiftUI

/// The open pull requests you opened and those waiting for your review, through the user's own `gh` login, and a
/// word beside the notch when one changes in a way that matters.
///
/// It runs the GitHub CLI the user already signed in to, never installs it and never signs in with it. Only when gh is
/// not installed does it use a token: from "Sign In with GitHub", else one pasted in Settings, both kept in the
/// Keychain (`PullRequestsSource`). What it learns stays in memory, apart from a minimal memory on disk (`PullRequestMemory`: ids,
/// numbers, repositories, states and headlines, no titles or names), so the first answer after a launch can say in one
/// note what changed while Niche was closed.
///
/// It queries on a cadence (a minute while checks run, else five), and between queries asks GitHub's notifications
/// feed, which costs nothing while unchanged, so a comment or a review shows within a minute (`PullRequestFeed`).
@MainActor
@Observable
public final class PullRequestsModule: NotchModule {
    /// List the pull requests you opened.
    public static let showAuthoredKey = SettingsKey<Bool>("pullRequests.showAuthored", default: true)
    /// List the pull requests waiting for your review, yours or your team's.
    public static let showReviewRequestsKey = SettingsKey<Bool>("pullRequests.showReviewRequests", default: true)
    /// Say beside the notch when one changes.
    public static let showBesideNotchKey = SettingsKey<Bool>("pullRequests.showBesideNotch", default: true)
    /// Name the pull request beside the notch. Off shows a glyph and a count, for people who share their screen:
    /// a private repository's title is as private as a Claude session's name.
    /// The tokens Niche removed that GitHub may still honour, by `GitHubTokenKind`, so Settings keeps saying where to
    /// revoke them, after a relaunch too, until signing in, saving a token, or Hide.
    public static let revokeRemindersKey = SettingsKey<[String]>("pullRequests.revokeReminders", default: [])
    public static let showTitlesInNotchKey = SettingsKey<Bool>("pullRequests.showTitlesInNotch", default: true)
    static let activityID = "pullRequests.changed"

    public let id: ModuleID = .pullRequests
    public let title = "Pull requests"
    public let symbol = "arrow.triangle.pull"
    /// After Builds.
    public let placement: PanelPlacement = .page(order: 65)
    /// Any span: every row, scrolling, most urgent first, in a box smaller than 3×2; the page in one at least 3×2.
    public let homeSizes = HomeSizes(minimum: .small)

    public enum Status: Sendable, Equatable {
        /// Both lists are turned off in Settings.
        case nothingChosen
        /// gh is in none of the places it is looked for.
        case ghMissing
        /// gh has no sign-in for github.com.
        case signedOut
        /// Before the first answer.
        case loading
        /// No answer yet, and the last try failed.
        case failed
        /// Rows, or none open.
        case ready
    }

    public var status: Status {
        if !showsAuthored && !showsReviewRequests { return .nothingChosen }
        switch problem {
        case .ghMissing: return .ghMissing
        case .signedOut: return .signedOut
        default: break
        }
        if lastFetched == nil { return problem == nil ? .loading : .failed }
        return .ready
    }

    /// What the page and the widget say in place of rows; `nil` when they list them.
    var prompt: PullRequestsPrompt? {
        PullRequestsPrompt(
            status, isEmpty: sections.isEmpty, retry: retryText, viaToken: usesToken, viaSignIn: isSignedIn, hidden: restrictionText
        )
    }

    /// The page's groups, most urgent first (`PullRequestBoard.sections`).
    public var sections: [PullRequestSection] { PullRequestBoard.sections(tracker, now: now()) }

    /// Every row, in the page's order.
    public var rows: [PullRequestRow] { sections.flatMap(\.rows) }

    /// The groups the Home widget shows, at every size: all but Recently merged, which only the tab keeps.
    public var homeSections: [PullRequestSection] { PullRequestBoard.homeSections(sections) }

    /// The Home widget's rows: open pull requests only.
    public var homeRows: [PullRequestRow] { homeSections.flatMap(\.rows) }

    /// What the widget says in place of rows: with only merged ones, "No open pull requests".
    var homePrompt: PullRequestsPrompt? {
        PullRequestsPrompt(
            status, isEmpty: homeSections.isEmpty, retry: retryText, viaToken: usesToken, viaSignIn: isSignedIn, hidden: restrictionText
        )
    }

    /// "Showing 30 of 42 of yours" when a search was cut short; `nil` when every one is shown.
    public var cutText: String? { PullRequestBoard.cutText(tracker) }

    /// The account gh is signed in to, from the last answer.
    public var viewer: String? { tracker.viewer }

    public var showsAuthored: Bool { setting(Self.showAuthoredKey) }
    public var showsReviewRequests: Bool { setting(Self.showReviewRequestsKey) }

    /// When the last answer came; `nil` before one.
    public private(set) var lastFetched: Date?
    public private(set) var isFetching = false
    /// Why the last refresh failed; `nil` after a success.
    public private(set) var problem: FetchProblem?
    /// When the loop asks again, for the quiet line a failed refresh leaves under the header.
    public private(set) var nextAttempt: Date?
    /// True for a moment after "Copy Command", while its button says "Copied".
    public private(set) var commandCopied = false
    /// A pasted token is saved in the Keychain, as far as can be told without reading it.
    public private(set) var hasToken = false
    /// A token from "Sign In with GitHub" is saved.
    public private(set) var isSignedIn = false
    /// The pasted token in use is a classic one (GitHub named its scopes), not the fine-grained, read-only kind
    /// Settings asks for: Settings says so.
    public private(set) var pastedTokenIsClassic = false
    /// Signed out since the last sign-in: Settings says where on GitHub to revoke Niche's access, which Sign Out
    /// cannot do (`revokeRemindersKey`).
    public var showsRevokeHint: Bool { settings.map { Self.revokeReminders(in: $0).contains(.signedIn) } ?? false }
    /// Organisations whose pull requests the last answer left out because they restrict OAuth apps
    /// (`PullRequestSnapshot.restrictedOrganizations`).
    public private(set) var restrictedOrganizations: [String] = []
    /// A token is the way in: one is saved and gh is not installed.
    public var usesToken: Bool { (isSignedIn || hasToken) && !ghInstalled() }
    /// Where "Sign In with GitHub" stands.
    public private(set) var signIn: SignInState = .idle
    /// "Sign In with GitHub" is offered: there is an OAuth app to sign in with (`PullRequestsAuth.oauthClientID`).
    public var canSignIn: Bool { !oauthClientID.isEmpty && tokens != nil && transport != nil && !isFixture }

    public enum SignInState: Sendable, Equatable {
        case idle
        /// Asking GitHub for a code.
        case asking
        /// The code is shown, and GitHub is polled until it is entered.
        case waiting(userCode: String, url: URL)
        case failed(PullRequestDeviceFlow.Failure)
    }
    /// True when the app can open Settings on this module's pane.
    public var canOpenSettings: Bool { context?.services.openSettings != nil }

    public var liveActivity: LiveActivity? {
        guard let announcement, setting(Self.showBesideNotchKey), let words = words(for: announcement) else { return nil }
        return LiveActivity(
            id: Self.activityID, module: .pullRequests, priority: .passive,
            leading: words.glyph.activityGlyph,
            leadingText: words.leadingText, trailingText: words.trailingText,
            expiresAt: announcement.at.addingTimeInterval((words.needsYou ? needsYouDuration : newsDuration).timeInterval),
            updatedAt: announcement.at,
            accessibilityLabel: words.accessibilityLabel
        )
    }

    /// The pull request beside the notch, if one; its status mark is the hero.
    var announcedID: String? { announcement.flatMap(words)?.pullRequestID }

    /// Worded when it is read, so turning titles off hides one already showing.
    private func words(for announcement: Announcement) -> PullRequestAnnouncement? {
        if let recall = announcement.recall { return recall.announcement }
        return PullRequestDigest.announcement(
            for: announcement.events, gap: announcement.gap, showTitles: setting(Self.showTitlesInNotchKey),
            headlines: Dictionary(rows.map { ($0.id, $0.headline) }, uniquingKeysWith: { first, _ in first })
        )
    }

    /// "acme hides its pull requests from Niche: …", while Sign In with GitHub is the way in and an organisation
    /// restricts OAuth apps; `nil` otherwise. With gh or a pasted token the restriction is not Niche's to name.
    var restrictionText: String? {
        guard usesToken, isSignedIn, !restrictedOrganizations.isEmpty else { return nil }
        let names = restrictedOrganizations.count < 3
            ? restrictedOrganizations.joined(separator: " and ")
            : restrictedOrganizations.dropLast().joined(separator: ", ") + " and " + restrictedOrganizations.last!
        let one = restrictedOrganizations.count == 1
        return "\(names) \(one ? "hides its" : "hide their") pull requests from Niche: \(one ? "it restricts" : "they restrict") "
            + "OAuth apps. An owner can approve Niche, or use gh or a token."
    }

    /// A failed refresh with rows still shown: "GitHub did not answer. Tries again in 2 min."
    var problemLine: String? {
        guard status == .ready, let problem, problem != .ghMissing, problem != .signedOut else { return nil }
        let reason = problem == .unreadable ? "The gh answer was not understood." : "GitHub did not answer."
        return [reason, retryText].compactMap { $0 }.joined(separator: " ")
    }

    private var tracker = PullRequestTracker()
    private var announcement: Announcement?
    private var settings: SettingsStore?
    private var context: ModuleContext?

    @ObservationIgnored private let fetcher: (any PullRequestFetching)?
    /// Where a pasted token is kept; `nil` in the sample.
    @ObservationIgnored private let tokens: (any GitHubTokenStoring)?
    @ObservationIgnored private let ghInstalled: @Sendable () -> Bool
    @ObservationIgnored private let transport: (any HTTPTransport)?
    @ObservationIgnored private let oauthClientID: String
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let sleep: (@Sendable (Duration) async throws -> Void)?
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    @ObservationIgnored private let copyText: @MainActor (String) -> Void
    @ObservationIgnored private let isLowPower: @MainActor () -> Bool
    @ObservationIgnored private let activeInterval: Duration
    @ObservationIgnored private let idleInterval: Duration
    @ObservationIgnored private let gapAfter: TimeInterval
    @ObservationIgnored private let wakeDelay: Duration
    @ObservationIgnored private let seenDelay: Duration
    @ObservationIgnored private let newsDuration: Duration
    @ObservationIgnored private let needsYouDuration: Duration
    /// Fixture mode: sample rows, no commands, no settings writes.
    @ObservationIgnored private let isFixture: Bool
    @ObservationIgnored private var log: Logger?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var rateLimit: RateLimit?
    /// When the query is next due by the usual cadence, whatever the feed says.
    @ObservationIgnored private var fullDue: Date?
    /// The notifications feed's ETag from its last `200`; `nil` before one, or after it was unavailable.
    @ObservationIgnored private var feedETag: String?
    /// How often the feed may be asked, from its last answer.
    @ObservationIgnored private var feedInterval = PullRequestFeed.minimumInterval
    /// When the feed was last asked, so opening the panel never asks it sooner than `feedInterval`.
    /// When opening the panel last asked anything, so opening it again within `PullRequestSchedule.freshOnOpen` does
    /// nothing even when the feed said nothing new.
    @ObservationIgnored private var lastOpenCheck: Date?
    /// Where the memory is kept; `nil` before `start` and in fixture mode.
    @ObservationIgnored private var memoryURL: URL?
    /// The memory from the last run, until what changed since has been said, or found to be nothing. While it is
    /// here the file is not written over, so a lookup that fails, or Niche quitting first, loses nothing.
    @ObservationIgnored private var recalled: PullRequestMemory?
    /// Lookups for the recall that failed in a row: after `recallTries` it is worked out without one.
    @ObservationIgnored private var recallFailures = 0
    static let recallTries = 3
    /// The tracker as the recall first saw it, at the first answer after a launch. A recall that waits on a lookup
    /// still compares the memory with this, not with a later answer: `observe` has already said what changed since.
    @ObservationIgnored private var recallBaseline: PullRequestTracker?
    /// The memory from the last run, until the first answer has been taken: what it carries over (the review
    /// requests already seen) goes into the tracker then.
    @ObservationIgnored private var restoring: PullRequestMemory?
    /// The memory as last written, so an unchanged one is not written every round.
    @ObservationIgnored private var savedMemory: PullRequestMemory?
    /// Only the first start in a run recalls: a later one is the feature turned back on, not Niche relaunched.
    @ObservationIgnored private var hasStarted = false
    /// The Mac woke since the last good answer: whatever changed is folded into one summary.
    @ObservationIgnored private var wokeSinceAnswer = false
    /// Views showing the page or the widget now. Nothing is announced while one is.
    @ObservationIgnored private var viewers = 0
    /// Bumped by every refresh and by `stop`; a refresh whose number is no longer current drops its results.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var announceTask: Task<Void, Never>?
    @ObservationIgnored private var seenTask: Task<Void, Never>?
    @ObservationIgnored private var copiedTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?

    /// - Parameters:
    ///   - runner: runs gh (`ProcessCommandRunner` in the app).
    ///   - isExecutable: whether a candidate path for gh exists and can be run.
    ///   - environment: the app's environment, handed to gh without enterprise tokens and with its quiet flags added.
    ///   - now: clock for staleness, gaps and the live activity.
    ///   - sleep: waits between refreshes; tests hand in one they control.
    ///   - openURL: opens a pull request in the browser.
    ///   - copy: puts a command or a link on the clipboard. Nothing by default, so a test never reaches the
    ///     pasteboard; `live()` hands in the general pasteboard.
    ///   - isLowPower: Low Power Mode, which holds the loop at `idleInterval`.
    ///   - activeInterval: time between refreshes while checks run.
    ///   - idleInterval: time between refreshes otherwise.
    ///   - gapAfter: seconds without a good answer after which what changed is folded into one summary.
    ///   - wakeDelay: how long after the Mac wakes it asks, once the network is back.
    ///   - seenDelay: how long the page or the widget is on screen before its marks count as seen.
    ///   - newsDuration: how long good news stays beside the notch.
    ///   - needsYouDuration: how long something that needs you stays beside the notch.
    ///   - tokens: where a pasted token is kept, used only while gh is not installed. None by default, so a test never
    ///     reaches the Keychain; `live()` hands in the Keychain.
    ///   - transport: sends the requests made with that token, and those of "Sign In with GitHub".
    ///   - oauthClientID: the OAuth app to sign in with; empty hides the button.
    public convenience init(
        runner: any CommandRunning = ProcessCommandRunner(),
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: @escaping @MainActor () -> Date = { Date() },
        sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        copy: @escaping @MainActor (String) -> Void = { _ in },
        isLowPower: @escaping @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        activeInterval: Duration = .seconds(60),
        idleInterval: Duration = .seconds(300),
        gapAfter: TimeInterval = 600,
        wakeDelay: Duration = .seconds(5),
        seenDelay: Duration = .milliseconds(1500),
        newsDuration: Duration = .seconds(8),
        needsYouDuration: Duration = .seconds(30),
        tokens: any GitHubTokenStoring = NoTokenStore(),
        transport: any HTTPTransport = URLSessionTransport(),
        oauthClientID: String = PullRequestsAuth.oauthClientID
    ) {
        let log = Log.logger(for: .pullRequests)
        let cli = GitHubCLIFetcher(runner: runner, isExecutable: isExecutable, environment: environment) { message in
            log.info("GitHub answered with an error: \(message, privacy: .private)")
        }
        let store = CachedTokenStore(tokens)
        self.init(
            fetcher: PullRequestsSource(cli: cli, tokens: store, transport: transport), now: now, sleep: sleep,
            openURL: openURL, copy: copy, isLowPower: isLowPower,
            activeInterval: activeInterval, idleInterval: idleInterval, gapAfter: gapAfter,
            wakeDelay: wakeDelay, seenDelay: seenDelay, newsDuration: newsDuration, needsYouDuration: needsYouDuration,
            tokens: store, ghInstalled: { GitHubCLI.locate(isExecutable: isExecutable) != nil },
            transport: transport, oauthClientID: oauthClientID
        )
    }

    /// The same, with the fetcher itself handed in.
    init(
        fetcher: (any PullRequestFetching)?, now: @escaping @MainActor () -> Date,
        sleep: (@Sendable (Duration) async throws -> Void)?, openURL: @escaping @MainActor (URL) -> Void,
        copy: @escaping @MainActor (String) -> Void, isLowPower: @escaping @MainActor () -> Bool,
        activeInterval: Duration, idleInterval: Duration, gapAfter: TimeInterval,
        wakeDelay: Duration, seenDelay: Duration, newsDuration: Duration, needsYouDuration: Duration,
        tokens: (any GitHubTokenStoring)? = nil, ghInstalled: @escaping @Sendable () -> Bool = { true },
        transport: (any HTTPTransport)? = nil, oauthClientID: String = "",
        fixture: PullRequestTracker? = nil
    ) {
        self.fetcher = fetcher; self.tokens = tokens; self.ghInstalled = ghInstalled; self.now = now
        self.transport = transport; self.oauthClientID = oauthClientID; self.sleep = sleep; self.openURL = openURL; self.copyText = copy
        self.isLowPower = isLowPower; self.activeInterval = activeInterval; self.idleInterval = idleInterval
        self.gapAfter = gapAfter; self.wakeDelay = wakeDelay; self.seenDelay = seenDelay
        self.newsDuration = newsDuration; self.needsYouDuration = needsYouDuration
        isFixture = fixture != nil
        if let fixture {
            tracker = fixture
            lastFetched = now()
        }
    }

    /// The module the app runs: the user's gh, the browser, the general pasteboard, Low Power Mode, and the Keychain
    /// for a pasted token.
    public static func live() -> PullRequestsModule {
        PullRequestsModule(copy: GeneralPasteboard.copy, tokens: KeychainTokenStore())
    }

    /// Invented pull requests in every state, already showing. Runs no command.
    public static func sample() -> PullRequestsModule {
        let tracker = PullRequestsSamples.make(now: Date())
        return PullRequestsModule(
            fetcher: nil, now: { Date() }, sleep: nil, openURL: { _ in }, copy: { _ in }, isLowPower: { false },
            activeInterval: .seconds(60), idleInterval: .seconds(300), gapAfter: 600,
            wakeDelay: .seconds(5), seenDelay: .milliseconds(1500), newsDuration: .seconds(8), needsYouDuration: .seconds(30),
            fixture: tracker
        )
    }

    // MARK: Lifecycle

    public func start(_ context: ModuleContext) async {
        guard !running else { return }
        running = true
        self.context = context
        settings = context.settings
        log = context.log
        if !isFixture {
            hasToken = tokens?.hasToken(.pasted) ?? false
            isSignedIn = tokens?.hasToken(.signedIn) ?? false
            let url = PullRequestFiles.storeURL(in: context.directories)
            memoryURL = url
            savedMemory = PullRequestFiles.load(from: url, now: now())
            if !hasStarted { recalled = savedMemory }
            restoring = savedMemory
            hasStarted = true
            restartLoop()
            observeWake()
        }
        context.log.notice("started")
    }

    /// Cancels the loop and the note beside the notch, and forgets every baseline: the next start is silent. Turned
    /// off in Settings, rather than stopped as Niche quits, it also deletes the memory on disk and removes both tokens
    /// from the Keychain, so off leaves nothing behind; Settings then says where to revoke them on GitHub.
    public func stop() {
        running = false
        generation += 1
        loopTask?.cancel(); loopTask = nil
        announceTask?.cancel(); announceTask = nil
        seenTask?.cancel(); seenTask = nil
        copiedTask?.cancel(); copiedTask = nil
        cancelSignIn()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        commandCopied = false
        announcement = nil
        isFetching = false
        fullDue = nil
        recalled = nil
        recallFailures = 0
        recallBaseline = nil
        restoring = nil
        savedMemory = nil
        feedETag = nil
        feedInterval = PullRequestFeed.minimumInterval
        lastOpenCheck = nil
        rateLimit = nil
        nextAttempt = nil
        wokeSinceAnswer = false
        if !isFixture, let settings, !CoreSettings.isEnabled(id, in: settings) {
            if let memoryURL { PullRequestFiles.remove(at: memoryURL) }
            removeTokens()
        }
        if !isFixture {
            tracker = PullRequestTracker()
            lastFetched = nil
            problem = nil
            failures = 0
            restrictedOrganizations = []
        }
    }

    // MARK: Being looked at

    /// The page or the widget came into view: the panel opened on it, or it was chosen. Nothing is announced while it
    /// shows; a moment later its new comments count as seen. Its unread dots stay until each row is opened.
    ///
    /// With the last answer older than `PullRequestSchedule.freshOnOpen`, it runs the query, as the notifications feed
    /// never shows your own pull requests changing (`PullRequestSchedule.queriesOnOpen`). Nothing while backing off or waiting
    /// out the rate limit, and nothing again within those 30 seconds. Low Power Mode does not hold it back: opening the
    /// panel is someone asking to see it. While gh is missing or signed out it
    /// asks at once, since there is no "Try Again": opening the panel is the retry; but no more than once in those 30
    /// seconds either, as each try runs gh.
    public func pageAppeared() {
        viewers += 1
        if viewers == 1 { scheduleSeen() }
        guard running, !isFixture, !isFetching else { return }
        let at = now()
        if problem == .ghMissing || problem == .signedOut {
            if let lastOpenCheck, at.timeIntervalSince(lastOpenCheck) <= PullRequestSchedule.freshOnOpen { return }
            lastOpenCheck = at
            restartLoop()
            return
        }
        guard PullRequestSchedule.queriesOnOpen(
            sinceAnswer: lastFetched.map { at.timeIntervalSince($0) },
            sinceOpenCheck: lastOpenCheck.map { at.timeIntervalSince($0) }, failures: failures,
            rateLimit: rateLimit, now: at
        ) else { return }
        lastOpenCheck = at
        restartLoop()
    }

    /// The page or the widget left the screen.
    public func pageDisappeared() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        seenTask?.cancel(); seenTask = nil
    }

    /// Whether the page or the widget is on screen.
    public var isOnScreen: Bool { viewers > 0 }

    private func scheduleSeen() {
        seenTask?.cancel()
        let delay = seenDelay
        seenTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.viewers > 0 else { return }
            Motion.animate(Motion.quick) { self.tracker.markCommentsRead() }
            // Seen on the page, it has no more to say beside the notch.
            self.announceTask?.cancel()
            self.announcement = nil
        }
    }

    // MARK: Refreshing

    /// Refresh now, then carry on with the usual rhythm.
    public func refreshNow() {
        guard running, !isFixture else { return }
        restartLoop()
    }

    /// The Mac woke: what changed while it slept is folded into one summary, asked for once the network is back.
    func macWoke() {
        guard running, !isFixture else { return }
        wokeSinceAnswer = true
        restartLoop(after: wakeDelay)
    }

    private func observeWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.macWoke() }
        }
    }

    /// Runs the query (after `first`, if given), then waits as `PullRequestSchedule` says, and again. Between queries
    /// it may ask the notifications feed, and queries at once when that changed.
    private func restartLoop(after first: Duration? = nil) {
        loopTask?.cancel()
        let sleep = self.sleep
        loopTask = Task { [weak self] in
            var wait = first
            var step = PullRequestSchedule.Step.full
            while !Task.isCancelled {
                if let wait {
                    do { try await RealClock.sleep(wait, using: sleep) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                await self.round(step)
                guard !Task.isCancelled else { return }
                (wait, step) = self.plan()
            }
        }
    }

    /// One turn of the loop. The query's turn asks the feed first, so its ETag covers what the query is about to read
    /// and a change already read is not read twice.
    private func round(_ step: PullRequestSchedule.Step) async {
        switch step {
        case .full:
            if usesFeed() { _ = await pollFeed() }
            // Restarted while the feed answered (the refresh button, the page appearing): the new loop asks instead.
            guard !Task.isCancelled else { return }
            await refresh()
        case .feed:
            guard await pollFeed(), !Task.isCancelled else { return }
            log?.info("the notifications feed changed; asking now")
            await refresh()
        }
        fullDue = now().addingTimeInterval(nextWait().timeInterval)
    }

    /// The next wait and step; `nextAttempt` is when the query is next due, which a failure's line reports.
    private func plan() -> (Duration, PullRequestSchedule.Step) {
        let at = now()
        let due = fullDue ?? at
        nextAttempt = due
        let untilFull = Duration.seconds(Int(max(0, due.timeIntervalSince(at)).rounded(.up)))
        let feed = usesFeed() && feedETag != nil ? feedInterval : nil
        return PullRequestSchedule.next(untilFull: untilFull, feedInterval: feed)
    }

    private func nextWait() -> Duration {
        PullRequestSchedule.wait(
            failures: failures, waitingOnGh: problem == .ghMissing || problem == .signedOut, lowPower: isLowPower(),
            checksRunning: PullRequestBoard.hasRunningChecks(tracker), rateLimit: rateLimit, now: now(),
            active: activeInterval, idle: idleInterval
        )
    }

    private func usesFeed() -> Bool {
        PullRequestSchedule.usesFeed(
            failures: failures, waitingOnGh: problem == .ghMissing || problem == .signedOut, lowPower: isLowPower(),
            checksRunning: PullRequestBoard.hasRunningChecks(tracker), rateLimit: rateLimit, now: now(),
            anyList: showsAuthored || showsReviewRequests
        )
    }

    /// Asks the notifications feed with its last ETag. True when it changed since then; the first answer only sets
    /// the ETag. An unavailable feed is forgotten until the next query's turn asks it again. Touches nothing the page
    /// shows: no `lastFetched`, no `isFetching`, no problem.
    private func pollFeed() async -> Bool {
        guard running, !isFixture, let fetcher else { return false }
        let asked = feedETag
        let answer = await fetcher.notifications(etag: asked)
        guard running else { return false }
        switch answer {
        case .unchanged(let interval):
            feedInterval = interval
            return false
        case .changed(let etag, let interval):
            feedInterval = interval
            feedETag = etag
            return asked.map { !PullRequestFeed.same($0, etag) } ?? false
        case .unavailable:
            feedETag = nil
            return false
        }
    }

    /// One round: the lists, then a lookup of those that left them, then what changed.
    func refresh() async {
        guard running, !isFixture, let fetcher, settings != nil else { return }
        generation += 1
        let current = generation
        // Only the newest refresh speaks for `isFetching`; an older one finishing late leaves it alone.
        isFetching = true
        defer { if current == generation { isFetching = false } }
        let (authored, toReview) = (showsAuthored, showsReviewRequests)
        guard authored || toReview else {
            recallBaseline = nil
            Motion.animate(Motion.morph) {
                tracker = PullRequestTracker()
                problem = nil
            }
            return
        }

        let listed = await fetcher.list(
            authored: authored, toReview: toReview,
            mergedSince: now().addingTimeInterval(-PullRequestBoard.recentlyMergedWindow)
        )
        guard current == generation else { return }
        let snapshot: PullRequestSnapshot
        switch listed {
        case .success(let value) where PullRequestBoard.answersWhatWasAsked(value, authored: authored, toReview: toReview):
            snapshot = value
        case .success:
            // GraphQL can put `errors` beside `data` with a search `null`: that list is not empty, it is unknown.
            // Taken as "not asked for", its rows and baseline would go for a round, and the next good answer would be
            // a silent baseline, losing whatever changed in between.
            log?.info("a list that was asked for came back null")
            fail(.unreadable)
            return
        case .failure(let failure):
            fail(failure)
            return
        }
        let missing = tracker.missing(in: snapshot)
        var left: [LeftPullRequest]? = []
        if !missing.isEmpty {
            switch await fetcher.lookUp(missing) {
            case .success(let found): left = found
            case .failure(let failure):
                log?.info("lookup failed: \(String(describing: failure), privacy: .public); rows kept a round")
                left = nil
            }
            guard current == generation else { return }
        }
        // A switch flipped while the answer was on its way: that list's answer is not this round's.
        guard authored == showsAuthored, toReview == showsReviewRequests else { return }

        let at = now()
        let gap = wokeSinceAnswer || lastFetched.map { at.timeIntervalSince($0) > gapAfter } ?? false
        if let viewer = tracker.viewer, viewer != snapshot.viewer {
            log?.notice("GitHub answered for another account; starting again silently")
        }
        let showing = isOnScreen
        var next = tracker
        let events = next.observe(snapshot, left: left)
        if let memory = restoring {
            next.restore(from: memory)
            restoring = nil
        }
        next.dropMerged(before: at.addingTimeInterval(-PullRequestBoard.recentlyMergedWindow))
        Motion.animate(Motion.morph) {
            tracker = next
            problem = nil
        }
        failures = 0
        rateLimit = snapshot.rateLimit
        restrictedOrganizations = snapshot.restrictedOrganizations
        if let scopes = snapshot.pastedTokenScopes {
            let broad = !scopes.isEmpty
            if broad != pastedTokenIsClassic { pastedTokenIsClassic = broad }
            if broad { log?.notice("the pasted token is a classic one with scopes: \(scopes.joined(separator: " "), privacy: .public)") }
        }
        wokeSinceAnswer = false
        lastFetched = at
        for event in events {
            log?.info("\(event.kind.label, privacy: .public): \(event.pullRequest.reference, privacy: .private)")
        }
        if showing {
            if !events.isEmpty { scheduleSeen() }
        } else {
            announce(events, gap: gap, at: at)
        }
        remember(at: at)
        if let memory = recalled { await recall(memory, fetcher: fetcher, generation: current) }
    }

    /// Writes the memory when it says something new, or has not been written for an hour, so its age says when Niche
    /// last ran. Not while the last run's is still to be recalled: it would be lost if the recall's lookup failed.
    private func remember(at: Date) {
        guard let memoryURL, tracker.viewer != nil, recalled == nil else { return }
        let memory = PullRequestMemory(tracker, savedAt: at)
        if let savedMemory, memory.sameContent(as: savedMemory), at.timeIntervalSince(savedMemory.savedAt) < 3600 { return }
        do {
            try PullRequestFiles.save(memory, to: memoryURL)
            savedMemory = memory
        } catch {
            log?.error("saving the pull request memory failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The first good answer after launch, against the memory: what changed while Niche was closed, as one note
    /// beside the notch, its rows marked. Those of yours that left the list are looked up first. Kept until it has
    /// been said: a restart of the loop during the lookup, or a lookup that fails, leaves it for the next answer, and
    /// the file keeps it meanwhile. After `recallTries` failed lookups it is said without them, as it was before.
    private func recall(_ memory: PullRequestMemory, fetcher: any PullRequestFetching, generation current: Int) async {
        let baseline = recallBaseline ?? tracker
        recallBaseline = baseline
        let missing = PullRequestRecall.missing(memory, in: baseline)
        var left: [LeftPullRequest] = []
        if !missing.isEmpty {
            let found = await fetcher.lookUp(missing)
            guard current == generation else { return }
            switch found {
            case .success(let found): left = found
            case .failure(let failure):
                recallFailures += 1
                log?.info("the recall's lookup failed: \(String(describing: failure), privacy: .public)")
                guard recallFailures >= Self.recallTries else { return }
            }
        }
        recalled = nil
        recallFailures = 0
        recallBaseline = nil
        let recall = PullRequestRecall.changes(since: memory, now: baseline, left: left)
        if !recall.isEmpty { Motion.animate(Motion.quick) { tracker.markUnread(recall.ids) } }
        remember(at: now())
        guard !recall.isEmpty else { return }
        log?.info("while Niche was closed: \(recall.summary, privacy: .public)")
        if isOnScreen {
            scheduleSeen()
        } else {
            announce(recall: recall, at: now())
        }
    }

    private func fail(_ failure: FetchProblem) {
        if problem != failure { log?.notice("refresh failed: \(String(describing: failure), privacy: .public)") }
        // gh missing or signed out has its own rhythm; only a failure of GitHub or gh backs off.
        failures = failure == .ghMissing || failure == .signedOut ? 0 : failures + 1
        Motion.animate(Motion.morph) { problem = failure }
    }

    /// "Tries again in 2 min.", from when the loop asks next.
    private var retryText: String? {
        guard let nextAttempt else { return nil }
        let minutes = max(1, Int((nextAttempt.timeIntervalSince(now()) / 60).rounded(.up)))
        return "Tries again in \(minutes) min."
    }

    // MARK: Live activity

    /// A round's events, kept rather than their words, which follow the titles setting; or what changed while Niche
    /// was closed, which names no pull request.
    private struct Announcement: Equatable {
        var events: [PullRequestEvent] = []
        var gap = false
        var recall: PullRequestRecall?
        let at: Date
    }

    /// Says the round's events beside the notch, when any of them is worth a word.
    private func announce(_ events: [PullRequestEvent], gap: Bool, at: Date) {
        guard PullRequestDigest.announcement(for: events, gap: gap, showTitles: true) != nil else { return }
        show(Announcement(events: events, gap: gap, at: at))
    }

    /// Says beside the notch, once, what changed while Niche was closed.
    private func announce(recall: PullRequestRecall, at: Date) {
        show(Announcement(recall: recall, at: at))
    }

    private func show(_ next: Announcement) {
        guard let words = words(for: next) else { return }
        announcement = next
        announceTask?.cancel()
        let duration = words.needsYou ? needsYouDuration : newsDuration
        announceTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            self.announcement = nil
        }
    }

    // MARK: User actions

    /// Opens a pull request in the browser, and marks its row read: its dot goes, and the file says so, so it stays
    /// gone after a relaunch. A row with no address to open (`PullRequest.url`) is still read by clicking it.
    public func open(_ row: PullRequestRow) {
        if let url = row.pullRequest.url { openURL(url) }
        markRead(row)
    }

    /// "Mark as Read": the row's dot goes without opening it, and stays gone after a relaunch, as `open(_:)` does.
    public func markRead(_ row: PullRequestRow) {
        guard tracker.unread.contains(row.id) || tracker.unreadComments.contains(row.id) else { return }
        Motion.animate(Motion.quick) { tracker.markRead(row.id) }
        remember(at: now())
    }

    /// "Copy Link": the pull request's address.
    public func copyLink(_ row: PullRequestRow) {
        guard let url = row.pullRequest.url else { return }
        copyText(url.absoluteString)
        Haptics.tick()
    }

    public func openSettings() { context?.services.openSettings?(.pullRequests) }

    /// "Copy Command": copies the command, and the button says "Copied" for a moment.
    public func copyCommand(_ command: String) {
        copyText(command)
        Haptics.tick()
        Motion.animate(Motion.quick) { commandCopied = true }
        copiedTask?.cancel()
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, let self else { return }
            Motion.animate(Motion.quick) { self.commandCopied = false }
        }
    }

    /// Turns a list on or off. Its next answer is a fresh baseline, so turning it on announces nothing.
    public func setShows(_ list: PullRequestList, _ on: Bool) {
        guard !isFixture, let settings else { return }
        settings.set(list == .authored ? Self.showAuthoredKey : Self.showReviewRequestsKey, on)
        Motion.animate(Motion.morph) { tracker.reset(list) }
        if running { restartLoop() }
    }

    /// Saves a pasted token in the Keychain and asks again with it. `false`, and nothing stored, when it does not look
    /// like a GitHub token or the Keychain refused it. Off the main actor, as the Keychain may ask macOS first.
    @discardableResult
    public func saveToken(_ pasted: String) async -> Bool {
        guard !isFixture, let tokens, let token = PullRequestsAuth.cleaned(pasted) else { return false }
        let saved = await Task.detached { (try? tokens.save(token, as: .pasted)) != nil }.value
        if !saved { log?.error("the Keychain did not keep the token") }
        hasToken = tokens.hasToken(.pasted)
        if saved {
            setRevokeReminder(.pasted, false)
            pastedTokenIsClassic = false
        }
        if saved, running { restartLoop() }
        return saved
    }

    /// "Remove Token": removes it from the Keychain, and the memory on disk when the token was the way in. GitHub
    /// keeps the token valid until it is deleted there, so Settings says where (`revokeRemindersKey`).
    public func removeToken() async {
        guard !isFixture, let tokens else { return }
        let wayIn = usesToken && !isSignedIn
        let removed = await Task.detached { (try? tokens.remove(.pasted)) != nil }.value
        if !removed { log?.error("the Keychain did not remove the token") }
        hasToken = tokens.hasToken(.pasted)
        if removed {
            setRevokeReminder(.pasted, true)
            pastedTokenIsClassic = false
        }
        if wayIn { forgetMemory() }
        if running { restartLoop() }
    }

    // MARK: Sign in with GitHub

    /// "Sign In with GitHub": asks GitHub for a code, shows it, opens GitHub's page for it, and polls until it is
    /// entered (`PullRequestDeviceFlow`). The token is kept as the pasted one is, and used the same way.
    public func startSignIn() {
        guard canSignIn, let transport, let tokens else { return }
        signInTask?.cancel()
        setRevokeReminder(.signedIn, false)
        let clientID = oauthClientID, sleep = self.sleep
        signIn = .asking
        signInTask = Task { [weak self] in
            let answer = try? await transport.send(PullRequestDeviceFlow.codeRequest(clientID: clientID))
            guard let self, !Task.isCancelled else { return }
            guard let data = answer?.0, let code = PullRequestDeviceFlow.code(data, now: self.now()) else {
                self.signIn = .failed(.noCode)
                return
            }
            self.signIn = .waiting(userCode: code.userCode, url: code.verificationURL)
            self.openURL(code.verificationURL)
            var polling = PullRequestDeviceFlow.Polling(code)
            var wait = code.interval
            while true {
                do { try await RealClock.sleep(wait, using: sleep) } catch { return }
                guard !Task.isCancelled else { return }
                let request = PullRequestDeviceFlow.tokenRequest(clientID: clientID, deviceCode: code.deviceCode)
                // No answer at all (offline) is waited out like a pending one, until the code expires.
                let poll = (try? await transport.send(request)).map { PullRequestDeviceFlow.poll($0.0) } ?? .pending
                guard !Task.isCancelled else { return }
                switch polling.next(after: poll, at: self.now()) {
                case .wait(let next):
                    wait = next
                case .failed(let failure):
                    self.log?.notice("sign-in ended: \(String(describing: failure), privacy: .public)")
                    self.signIn = .failed(failure)
                    return
                case .signedIn(let token):
                    let saved = await Task.detached { (try? tokens.save(token, as: .signedIn)) != nil }.value
                    // Before the cancel check: a token saved is in use, and needs its Sign Out button.
                    self.isSignedIn = tokens.hasToken(.signedIn)
                    guard !Task.isCancelled else { return }
                    self.signIn = saved ? .idle : .failed(.refused)
                    if saved, self.running { self.restartLoop() }
                    return
                }
            }
        }
    }

    /// Stops waiting for the code to be entered.
    public func cancelSignIn() {
        signInTask?.cancel(); signInTask = nil
        if signIn != .idle { signIn = .idle }
    }

    /// "Copy Code": the code to enter on GitHub.
    public func copySignInCode() {
        guard case .waiting(let code, _) = signIn else { return }
        copyText(code)
        Haptics.tick()
    }

    /// "Sign Out": deletes the token from "Sign In with GitHub", and the memory on disk when that sign-in was the way
    /// in. A pasted token, if any, is used again. GitHub still lists Niche among your authorised apps: revoking it
    /// takes the client secret, so Settings says where to do it (`showsRevokeHint`).
    public func signOut() async {
        cancelSignIn()
        guard !isFixture, let tokens else { return }
        let wayIn = usesToken && isSignedIn
        let removed = await Task.detached { (try? tokens.remove(.signedIn)) != nil }.value
        if !removed { log?.error("the Keychain did not remove the sign-in") }
        isSignedIn = tokens.hasToken(.signedIn)
        if removed { setRevokeReminder(.signedIn, true) }
        if wayIn { forgetMemory() }
        if running { restartLoop() }
    }

    /// Removes both tokens from the Keychain, when the feature is turned off, and remembers which there were, for
    /// Settings to say where to revoke them. On the main actor, unlike Sign Out: `stop` cannot wait, and removing asks
    /// macOS nothing.
    private func removeTokens() {
        guard let tokens else { return }
        for kind in GitHubTokenKind.allCases where tokens.hasToken(kind) {
            if (try? tokens.remove(kind)) != nil {
                setRevokeReminder(kind, true)
            } else {
                log?.error("the Keychain did not remove the \(kind.rawValue, privacy: .public) token")
            }
        }
        hasToken = tokens.hasToken(.pasted)
        isSignedIn = tokens.hasToken(.signedIn)
        pastedTokenIsClassic = false
    }

    /// The tokens Settings reminds you to revoke on GitHub.
    public static func revokeReminders(in settings: SettingsStore) -> Set<GitHubTokenKind> {
        Set(settings.get(revokeRemindersKey).compactMap(GitHubTokenKind.init(rawValue:)))
    }

    /// "Hide" on the reminder: it is not said again.
    public static func hideRevokeReminders(in settings: SettingsStore) {
        settings.set(revokeRemindersKey, [])
    }

    private func setRevokeReminder(_ kind: GitHubTokenKind, _ on: Bool) {
        guard let settings else { return }
        var kinds = Self.revokeReminders(in: settings)
        if on { kinds.insert(kind) } else { kinds.remove(kind) }
        let names = kinds.map(\.rawValue).sorted()
        if names != settings.get(Self.revokeRemindersKey) { settings.set(Self.revokeRemindersKey, names) }
    }

    /// Deletes the memory on disk, and what was read from it: the account it belongs to is no longer the one in use.
    private func forgetMemory() {
        guard let memoryURL else { return }
        PullRequestFiles.remove(at: memoryURL)
        savedMemory = nil
        recalled = nil
        recallFailures = 0
        restoring = nil
    }

    public func setShowsBesideNotch(_ on: Bool) { settings?.set(Self.showBesideNotchKey, on) }

    public func setShowsTitlesInNotch(_ on: Bool) { settings?.set(Self.showTitlesInNotchKey, on) }

    public var showsBesideNotch: Bool { setting(Self.showBesideNotchKey) }
    public var showsTitlesInNotch: Bool { setting(Self.showTitlesInNotchKey) }

    private func setting(_ key: SettingsKey<Bool>) -> Bool { settings?.get(key) ?? key.defaultValue }

    // MARK: UI

    public func panelView() -> AnyView { AnyView(PullRequestsPanel(module: self)) }

    public func settingsView() -> AnyView? {
        guard settings != nil else { return nil }
        return AnyView(PullRequestsSettings(module: self))
    }

    public func settingsNotice(_ settings: SettingsStore) -> AnyView? {
        guard !isFixture, !Self.revokeReminders(in: settings).isEmpty else { return nil }
        return AnyView(PullRequestsRevokeNotice(settings: settings))
    }
}
