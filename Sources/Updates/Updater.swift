import AppKit
import Foundation
import NotchCore
import Observation

public enum UpdateSettings {
    /// Ask the clone whether main has new pull requests when Niche opens and when the Mac wakes. Settings › General.
    public static let check = SettingsKey("updates.check", default: true)
    /// The update nudges the user has answered, newest last; each is shown once.
    static let answered = SettingsKey<[String]>("updates.answered", default: [])
    /// How many answered ids are kept.
    static let answeredLimit = 20
}

/// The one shared update state: the notch's nudge, the line under the version in Settings › General and the menu bar
/// icon's "Update Niche…" all read it.
///
/// It checks a short while after launch and a short while after each wake from sleep, while "Check for updates" is
/// on: the moments someone comes back to the Mac, so nothing polls in between. It never updates
/// on its own: only `update()`, from an Update button, starts the updater.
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
    /// How the last check that found nothing to install ended, for Settings' line under the version: `.upToDate` or
    /// `.couldNotCheck`; `nil` before the first check and while there is a notice.
    public private(set) var lastQuiet: UpdateCheckResult?

    /// The id the notch's nudges are published under.
    public static let source: ModuleID = "updates"
    /// How long "Updating Niche" stays beside the notch.
    static let updatingNudgeDuration: TimeInterval = 20

    @ObservationIgnored private let checker: any UpdateChecking
    @ObservationIgnored private let launcher: (any UpdateLaunching)?
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let launchDelay: Duration
    @ObservationIgnored private let wakes: @MainActor () -> AsyncStream<Void>
    @ObservationIgnored private let statusPoll: Duration
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let openFile: @MainActor (URL) -> Void
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private let log = Log.logger("updates")

    public init(
        checker: any UpdateChecking, launcher: (any UpdateLaunching)?, settings: SettingsStore,
        launchDelay: Duration = .seconds(20), wakes: @escaping @MainActor () -> AsyncStream<Void> = Updater.systemWakes,
        statusPoll: Duration = .seconds(2),
        now: @escaping @MainActor () -> Date = { Date() },
        openFile: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.checker = checker; self.launcher = launcher; self.settings = settings
        self.launchDelay = launchDelay; self.wakes = wakes; self.statusPoll = statusPoll
        self.now = now; self.openFile = openFile
    }

    /// For the running app; `nil` when it was not bundled from a git checkout, so there is nothing to compare.
    public static func live(settings: SettingsStore, directories: AppDirectories) -> Updater? {
        guard let build = BuildInfo.current else { return nil }
        return Updater(
            checker: GitUpdateCheck(build: build),
            launcher: ScriptUpdateLauncher.live(build: build, caches: directories.caches),
            settings: settings
        )
    }

    public var isOn: Bool { settings.get(UpdateSettings.check) }

    /// Whether an Update button does anything now.
    public var canUpdate: Bool {
        guard launcher != nil, notice?.canInstall == true else { return false }
        if case .updating = phase { return false }
        return true
    }

    /// The updater's log, to show after a failure.
    public var logFile: URL? { launcher?.log }

    // MARK: Checking

    public func start() {
        guard !running else { return }
        running = true
        followSetting()
    }

    public func stop() {
        running = false
        loop?.cancel(); loop = nil
        watch?.cancel(); watch = nil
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
        } else if !on {
            loop?.cancel(); loop = nil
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
        lastQuiet = result.notice == nil ? result : nil
        let found = result.notice
        guard found != notice else { return }
        // A failure was about the merges known then; newer ones start afresh.
        if phase == .failed, found?.newestMerge != notice?.newestMerge { phase = .idle }
        notice = found
        if let found {
            let oneClick = found.canInstall
            log.notice("main has \(found.merges.count, privacy: .public) new merges; one click: \(oneClick, privacy: .public)")
        }
    }

    // MARK: Updating

    /// Starts the updater, which builds main and, once that has worked, quits and reopens Niche.
    public func update() {
        guard canUpdate, let launcher else { return }
        phase = .updating(since: now())
        log.notice("update started")
        watch?.cancel()
        watch = Task { [weak self, statusPoll] in
            guard await launcher.launch() else {
                self?.fail()
                return
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: statusPoll)
                switch launcher.status() {
                case .running: continue
                // Installed: the updater quits this copy any moment now.
                case .installed: return
                case .failed, nil:
                    self?.fail()
                    return
                }
            }
        }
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
        let candidate = Self.nudge(for: notice, phase: phase)
        return settings.get(UpdateSettings.answered).contains(candidate.id) ? nil : candidate
    }

    public func performNudgeAction(_ id: Nudge.ID) {
        guard let current = nudge, current.id == id else { return }
        answer(id)
        switch phase {
        case .idle: update()
        case .failed: showLog()
        case .updating: break
        }
    }

    public func dismissNudge(_ id: Nudge.ID) { answer(id) }

    private func answer(_ id: Nudge.ID) {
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
                actionTitle: notice.canInstall ? "Update" : nil, accessibilityLabel: "\(title). \(message)"
            )
        case .updating(let since):
            let message = "Niche reopens when the new copy is built."
            return Nudge(
                id: "updates.updating.\(key)", module: source, symbol: "arrow.triangle.2.circlepath",
                title: "Updating Niche", message: message,
                expiresAt: since.addingTimeInterval(updatingNudgeDuration), accessibilityLabel: "Updating Niche. \(message)"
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
