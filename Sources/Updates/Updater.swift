import AppKit
import Foundation
import NotchCore
import Observation

public enum UpdateSettings {
    /// Ask the clone whether main has new pull requests when Niche opens, when the Mac wakes and once a day.
    /// Settings › General.
    public static let check = SettingsKey("updates.check", default: true)
    /// The update nudges the user has answered, newest last; each is shown once.
    static let answered = SettingsKey<[String]>("updates.answered", default: [])
    /// How many answered ids are kept.
    static let answeredLimit = 20
    /// When the user last answered an update nudge; the next one waits a day from then.
    static let lastAnswered = SettingsKey<Date?>("updates.lastAnswered", default: nil)
}

/// The one shared update state: the notch's nudge, the line under the version in Settings › General and the menu bar
/// icon's "Update Niche…" all read it.
///
/// It checks a short while after launch, a short while after each wake from sleep, and once a day for a Mac that
/// never sleeps, while "Check for updates" is on. It never updates on its own: only `update()`, from the Update button
/// in Settings › General, starts the updater. The notch is told about an update only when Update can install it, and
/// at most once a day; its nudge opens Settings, where the update is described beside that button, and builds
/// nothing itself. Settings and the menu always say what there is.
@MainActor
@Observable
public final class Updater: NudgeSource {
    public enum Phase: Equatable, Sendable {
        case idle
        /// The updater was started at this instant. It quits and reopens Niche once the new copy is built.
        case updating(since: Date)
        /// The updater stopped without installing; its log says why.
        case failed
    }

    /// What the last check found; `nil` when there is nothing to tell.
    public private(set) var notice: UpdateNotice?
    public private(set) var phase: Phase = .idle
    /// Whether a check is under way.
    public private(set) var isChecking = false
    /// How the last check that found nothing to install ended, for Settings' line under the version (its `line`);
    /// `nil` before the first check and while there is a notice.
    public private(set) var lastQuiet: UpdateCheckResult?
    /// When the last check finished. Read by `nudge`, so a nudge held back for the day is looked at again by the next
    /// check even when that check finds the same notice.
    private var lastChecked: Date?

    /// The id the notch's nudges are published under.
    public static let source: ModuleID = "updates"
    /// How long "Updating Niche" stays beside the notch.
    static let updatingNudgeDuration: TimeInterval = 20
    /// How long after an answered update nudge the next one waits.
    static let nudgeInterval: TimeInterval = 24 * 60 * 60
    /// How old a failed update may be and still be shown when Niche opens: one that failed after quitting Niche
    /// reopens it at once.
    static let recentFailure: TimeInterval = 10 * 60

    @ObservationIgnored private let checker: any UpdateChecking
    @ObservationIgnored private let launcher: (any UpdateLaunching)?
    /// The commit this copy was built from, to tell whether a clash the updater recorded is about this copy.
    @ObservationIgnored private let builtCommit: String?
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let launchDelay: Duration
    @ObservationIgnored private let wakes: @MainActor () -> AsyncStream<Void>
    @ObservationIgnored private let statusPoll: Duration
    @ObservationIgnored private let dailyCheck: Duration
    /// Long enough for a first update, which makes the updater's copy of the code and builds everything.
    @ObservationIgnored private let updateTimeout: Duration
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let openFile: @MainActor (URL) -> Void
    /// Opens Settings › General, where the update is described and its button is.
    @ObservationIgnored private let showSettings: @MainActor () -> Void
    /// This copy is signed ad-hoc: with no certificate, so macOS takes each new copy for another app.
    @ObservationIgnored private let signedAdHoc: Bool
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var daily: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private let log = Log.logger("updates")

    public init(
        checker: any UpdateChecking, launcher: (any UpdateLaunching)?, settings: SettingsStore, builtCommit: String? = nil,
        launchDelay: Duration = .seconds(20), wakes: @escaping @MainActor () -> AsyncStream<Void> = Updater.systemWakes,
        statusPoll: Duration = .seconds(2), dailyCheck: Duration = .seconds(24 * 60 * 60),
        updateTimeout: Duration = .seconds(60 * 60),
        now: @escaping @MainActor () -> Date = { Date() },
        openFile: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        showSettings: @escaping @MainActor () -> Void = {}, signedAdHoc: Bool = false
    ) {
        self.checker = checker; self.launcher = launcher; self.settings = settings; self.builtCommit = builtCommit
        self.launchDelay = launchDelay; self.wakes = wakes; self.statusPoll = statusPoll
        self.dailyCheck = dailyCheck; self.updateTimeout = updateTimeout
        self.now = now; self.openFile = openFile
        self.showSettings = showSettings; self.signedAdHoc = signedAdHoc
    }

    /// For the running app; `nil` when it was not bundled from a git checkout, so there is nothing to compare.
    /// `showSettings` opens Settings › General.
    public static func live(
        settings: SettingsStore, directories: AppDirectories, showSettings: @escaping @MainActor () -> Void
    ) -> Updater? {
        guard let build = BuildInfo.current else { return nil }
        return Updater(
            checker: GitUpdateCheck(build: build),
            launcher: ScriptUpdateLauncher.live(build: build, caches: directories.caches),
            settings: settings, builtCommit: build.commit,
            showSettings: showSettings, signedAdHoc: CodeSignature.isAdHoc(at: Bundle.main.bundleURL)
        )
    }

    public var isOn: Bool { settings.get(UpdateSettings.check) }

    /// Whether an Update button does anything now.
    public var canUpdate: Bool {
        guard launcher != nil, notice?.canInstall == true else { return false }
        if case .updating = phase { return false }
        return true
    }

    /// What an update costs a copy signed ad-hoc, in one plain line for Settings; `nil` for a copy signed with a
    /// certificate, which the updater signs the new copy with too, and while there is no update to install.
    public var signingNote: String? {
        guard signedAdHoc, canUpdate else { return nil }
        return "After an update, macOS will ask for Niche's permissions again, and after each one while the keychain has no \"Niche Local Signing\" certificate."
    }

    /// The updater's log, to show after a failure.
    public var logFile: URL? { launcher?.log }

    // MARK: Checking

    public func start() {
        guard !running else { return }
        running = true
        showRecentFailure()
        followSetting()
    }

    public func stop() {
        running = false
        loop?.cancel(); loop = nil
        daily?.cancel(); daily = nil
        watch?.cancel(); watch = nil
    }

    /// An update that failed after quitting Niche reopened it: say so, as the copy that started it would have.
    private func showRecentFailure() {
        guard let launcher, launcher.status() == .failed, let at = launcher.statusChanged(),
              now().timeIntervalSince(at) < Self.recentFailure
        else { return }
        phase = .failed
    }

    /// Each wake of the Mac from sleep, as the workspace announces it.
    public static func systemWakes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let center = NSWorkspace.shared.notificationCenter
            let token = ObserverToken(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
                continuation.yield()
            })
            continuation.onTermination = { _ in center.removeObserver(token.value) }
        }
    }

    /// Starts or stops checking with "Check for updates", now and whenever it changes.
    private func followSetting() {
        guard running else { return }
        let on = withObservationTracking { isOn } onChange: { [weak self] in
            Task { @MainActor in self?.followSetting() }
        }
        if on, loop == nil {
            let wakes = wakes()
            loop = Task { [weak self, launchDelay] in
                try? await Task.sleep(for: launchDelay)
                guard !Task.isCancelled else { return }
                await self?.check()
                for await _ in wakes {
                    // The network takes a moment to come back after a wake.
                    try? await Task.sleep(for: launchDelay)
                    guard !Task.isCancelled else { return }
                    await self?.check()
                }
            }
            daily = Task { [weak self, dailyCheck] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: dailyCheck)
                    guard !Task.isCancelled else { return }
                    await self?.check()
                }
            }
        } else if !on {
            loop?.cancel(); loop = nil
            daily?.cancel(); daily = nil
            notice = nil
            lastQuiet = nil
        }
    }

    /// Checks now, from "Check for Updates…" or Check Now; a check already under way is left to finish.
    public func checkNow() {
        guard isOn, !isChecking else { return }
        Task { await check() }
    }

    /// Asks the clone once.
    public func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let result = await checker.check()
        guard isOn else { return }
        lastChecked = now()
        lastQuiet = result.notice == nil ? result : nil
        let found = withClash(result.notice)
        guard found != notice else { return }
        // A failure was about the merges known then; newer ones start afresh. One shown when Niche opened came before
        // any notice, and stays until a later check finds something newer.
        if phase == .failed, let shown = notice, found?.newestMerge != shown.newestMerge { phase = .idle }
        notice = found
        if let found {
            let oneClick = found.canInstall
            log.notice("main has \(found.merges.count, privacy: .public) new merges; one click: \(oneClick, privacy: .public)")
        }
    }

    /// The notice as it stands once the updater has found this copy's branch to clash with main: there is then no
    /// Update, and a reason instead. The updater's record names the commit that clashed, so a copy built from another
    /// commit is offered Update again; it is read each time, since it outlives this run of the app.
    private func withClash(_ notice: UpdateNotice?) -> UpdateNotice? {
        guard var notice, notice.path == .withBranch, let builtCommit, launcher?.clashedCommit() == builtCommit
        else { return notice }
        notice.path = .clashesWithMain
        return notice
    }

    // MARK: Updating

    /// Starts the updater, which builds main (added to the branch, for a copy built from one) and, once that has
    /// worked, quits and reopens Niche.
    public func update() {
        guard canUpdate, let launcher else { return }
        phase = .updating(since: now())
        log.notice("update started")
        watch?.cancel()
        watch = Task { [weak self, statusPoll, updateTimeout] in
            guard await launcher.launch() else {
                self?.fail()
                return
            }
            let deadline = ContinuousClock.now.advanced(by: updateTimeout)
            while !Task.isCancelled {
                try? await Task.sleep(for: statusPoll)
                switch launcher.status() {
                case .running:
                    guard ContinuousClock.now < deadline else {
                        self?.fail()
                        return
                    }
                    continue
                // Installed: the updater quits this copy any moment now.
                case .installed: return
                // The log says which files; Update is not offered for this copy again.
                case .clashed:
                    self?.clash()
                    return
                case .failed, nil:
                    self?.fail()
                    return
                }
            }
        }
    }

    private func clash() {
        notice = withClash(notice)
        fail()
    }

    private func fail() {
        phase = .failed
        log.error("update failed; see the log in Niche's caches folder")
    }

    public func showLog() {
        if let logFile { openFile(logFile) }
    }

    // MARK: Nudge

    public var nudge: Nudge? {
        guard isOn, let notice else { return nil }
        // Telling about an update that cannot be installed only interrupts: Settings says why instead. That holds for
        // a branch that clashed with main too, however many merges follow.
        if phase == .idle, !canUpdate || answeredRecently { return nil }
        let candidate = Self.nudge(for: notice, phase: phase)
        return settings.get(UpdateSettings.answered).contains(candidate.id) ? nil : candidate
    }

    public func performNudgeAction(_ id: Nudge.ID) {
        guard let current = nudge, current.id == id else { return }
        answer(id)
        switch phase {
        // Settings says what the update brings, and has its button: a click beside the notch builds nothing.
        case .idle: showSettings()
        case .failed: showLog()
        case .updating: break
        }
    }

    public func dismissNudge(_ id: Nudge.ID) { answer(id) }

    /// Whether an update nudge was answered less than a day ago.
    private var answeredRecently: Bool {
        _ = lastChecked
        guard let last = settings.get(UpdateSettings.lastAnswered) else { return false }
        return now().timeIntervalSince(last) < Self.nudgeInterval
    }

    private func answer(_ id: Nudge.ID) {
        if phase == .idle { settings.set(UpdateSettings.lastAnswered, now()) }
        var answered = settings.get(UpdateSettings.answered).filter { $0 != id }
        answered.append(id)
        settings.set(UpdateSettings.answered, Array(answered.suffix(UpdateSettings.answeredLimit)))
    }

    /// What the notch says. Each nudge's id names the newest merge, so a later merge is news again.
    static func nudge(for notice: UpdateNotice, phase: Phase) -> Nudge {
        let key = notice.newestMerge
        switch phase {
        case .idle:
            let title = notice.merges.count == 1 ? "Niche has an update" : "Niche has \(notice.merges.count) updates"
            let message = notice.path.reason ?? UpdateText.titles(notice.merges)
            return Nudge(
                id: "updates.\(key)", module: source, symbol: "arrow.down.circle", title: title, message: message,
                actionTitle: notice.canInstall ? "Review…" : nil, accessibilityLabel: "\(title). \(message)"
            )
        case .updating(let since):
            let message = "Niche reopens when the new copy is built."
            return Nudge(
                id: "updates.updating.\(key)", module: source, symbol: "arrow.trianglehead.2.clockwise",
                title: "Updating Niche", message: message,
                expiresAt: since.addingTimeInterval(updatingNudgeDuration), accessibilityLabel: "Updating Niche. \(message)",
                isWorking: true
            )
        case .failed:
            let message = "The log says what went wrong."
            return Nudge(
                id: "updates.failed.\(key)", module: source, symbol: "exclamationmark.triangle",
                title: "Niche could not be updated", message: message, actionTitle: "Show Log",
                accessibilityLabel: "Niche could not be updated. \(message)"
            )
        }
    }
}

/// How updates are written, wherever they are shown.
public enum UpdateText {
    /// The newest title, and how many more: "Fix the shelf" or "Fix the shelf, and 2 more".
    public static func titles(_ merges: [Merge]) -> String {
        guard let first = merges.first?.title else { return "" }
        return merges.count == 1 ? first : "\(first), and \(merges.count - 1) more"
    }
}

/// A notification observer's token, held to remove it when the stream ends. Removing an observer is safe from any
/// thread, which `NSObjectProtocol` cannot say.
private final class ObserverToken: @unchecked Sendable {
    let value: any NSObjectProtocol
    init(_ value: any NSObjectProtocol) { self.value = value }
}
