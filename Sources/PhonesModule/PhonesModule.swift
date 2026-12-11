import Darwin
import Foundation
import NotchCore
import Observation
import os
import SwiftUI

/// The phones on this Mac against the app servers (Metro) of the Claude Code sessions working on an app: which phone
/// is live on which branch, a build's progress, and the buttons to connect a phone or start a server.
///
/// The build-watch plugin, inside each Claude Code session, reports what only it can see (a build's output, the
/// session's folder) through the files in `BuildWatchPaths`; everything a person sees is drawn here. Without the
/// plugin it still lists the phones and the app servers and connects them, finding each server's app from its
/// folder's package.json.
///
/// A tab of its own, and on Home once it is arranged to hold it: the compact card at 2×2, the page at 3×2.
/// Off until switched on in Settings.
@MainActor
@Observable
public final class PhonesModule: NotchModule {
    public let id: ModuleID = .phones
    public let title = PhonesCopy.title
    public let symbol = "iphone.gen3"

    /// Where the tab sits: after Dev servers, before Builds.
    public static let pageOrder = 55

    /// A tab of its own; on Home only once it is arranged to hold it.
    public let placement: PanelPlacement = .page(order: PhonesModule.pageOrder)
    /// Never 1×1, which has no layout: from one column two rows tall, or one row two columns wide. The page in a box at
    /// least 3×2; the compact card below that, by its shape.
    public let homeSizes = HomeSizes(minimums: [.tall, .wide])

    /// On Home, only while there is a phone in reach or an app-folder session to show; its cells stay empty otherwise.
    public var hasHomeContent: Bool {
        snapshot.sessions.contains { $0.isAppFolder } || snapshot.phones.contains { $0.link != .off && !hiddenPhones.contains($0.id) }
    }

    /// The ids of the devices hidden from the lists, kept in Settings; one is forgotten when it comes back into reach.
    public static let hiddenKey = SettingsKey<[String]>("phones.hidden", default: [])
    /// The devices hidden from the lists (`hiddenKey`), until they next come into reach (`unhideReturning(_:)`).
    public internal(set) var hiddenPhones: Set<String> = []
    /// `hiddenUntilGone`, kept beside `hiddenKey` so a quit and relaunch keeps it.
    public static let hiddenUntilGoneKey = SettingsKey<[String]>("phones.hiddenUntilGone", default: [])

    /// The last reading of phones, servers and sessions.
    public internal(set) var snapshot: Snapshot
    /// The last Connect per phone id, until its app reaches the server it was sent to.
    var connects: [String: ConnectRecord] = [:]
    /// The last server each phone was sent to, kept after its Connect settles: the row is held against it.
    var sentTo: [String: SentRecord] = [:]
    /// Builds dismissed on the card (`SessionFile.buildKey(_:)`: session, platform and start), kept out of the card
    /// and the wing.
    var dismissed: Set<String> = []
    public internal(set) var liveActivity: LiveActivity?

    @ObservationIgnored let runner: any CommandRunning
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored let sleep: (@Sendable (Duration) async throws -> Void)?
    @ObservationIgnored let paths: BuildWatchPaths
    @ObservationIgnored let metro: any MetroReading
    @ObservationIgnored let processes: any ProcessTableReading
    @ObservationIgnored let rules: PhonesRules
    @ObservationIgnored let isExecutable: @Sendable (String) -> Bool
    /// A server folder's React Native app name, from its package.json (`readProject(folder:)` in the app).
    @ObservationIgnored let readProject: @Sendable (String) -> String?
    @ObservationIgnored let appEnvironment: [String: String]
    @ObservationIgnored let home: URL
    @ObservationIgnored let ownPID: Int32
    /// Fixture mode: sample data, no commands, no files.
    @ObservationIgnored let isFixture: Bool
    /// Sets up the build-watch plugin the app ships, and refreshes it at start for whoever did; `nil` in fixture mode.
    @ObservationIgnored let pluginInstaller: (any HookInstalling)?
    /// Whether build tracking is set up in Claude Code, from the app's copy (`BuildWatchPlugin`).
    public private(set) var pluginStatus: HookInstallStatus = .notInstalled
    /// What setting it up does, for "What this changes"; read when the settings show.
    public private(set) var pluginPlan: InstallPlan?
    /// The last setup or removal, said under the button.
    public private(set) var pluginResult: InstallResult?
    /// True while plugin work runs or waits: the refresh at start, Set Up or Remove.
    public private(set) var isChangingPlugin = false
    /// The last plugin work queued. Each waits for the one before, as all of them edit Claude Code's settings.json
    /// and `installed_plugins.json`.
    @ObservationIgnored private var pluginWork: Task<Void, Never>?
    @ObservationIgnored private var pluginJobs = 0
    /// Folders Claude Code loads build-watch from by `CLAUDE_CODE_PLUGIN_DIRS`, which take the place of the copy Niche
    /// keeps up to date (`BuildWatchPlugin.loadedTheOldWay`).
    public private(set) var pluginLoadedTheOldWay: [String] = []
    /// Whether build tracking can be set up here: not in the sample module, which installs nothing.
    public var offersBuildTracking: Bool { pluginInstaller != nil }
    @ObservationIgnored var log: Logger?
    /// Where `hiddenPhones` is kept; `nil` before `start` and in fixture mode.
    @ObservationIgnored var settings: SettingsStore?
    /// The hidden devices that were in reach when hidden (`hiddenUntilGoneKey`): each must be read out of reach, or
    /// not listed, before coming into reach lists it again.
    @ObservationIgnored var hiddenUntilGone: Set<String> = []
    @ObservationIgnored var running = false
    @ObservationIgnored var viewers = 0
    @ObservationIgnored var deviceTask: Task<Void, Never>?
    /// The device loop's current wait, cancelled to read sooner.
    @ObservationIgnored var nap: Task<Void, any Error>?
    /// How long the device loop is waiting now.
    @ObservationIgnored var loopInterval: Duration?
    @ObservationIgnored var sessionTask: Task<Void, Never>?
    @ObservationIgnored var heartbeatTask: Task<Void, Never>?
    /// Ticks the wing while it changes with time (`updateActivity`): each second of a running build's clock, or each
    /// turn of two or more failed builds; `nil` otherwise.
    @ObservationIgnored var turnTask: Task<Void, Never>?
    /// The Connects and Disconnects under way (`runAction(_:)`), cancelled by `stop()`.
    @ObservationIgnored var actionTasks: [UUID: Task<Void, Never>] = [:]

    // What one round keeps for the next.
    @ObservationIgnored var tools: ToolPaths?
    @ObservationIgnored var toolsRetried = false
    @ObservationIgnored var apple: [AppleDevice] = []
    @ObservationIgnored var hostAddresses: [String: Set<String>] = [:]
    @ObservationIgnored var lookupTimes: [String: Date] = [:]
    @ObservationIgnored var appleReadAt: Date?
    /// devicectl's last answer said Xcode is not installed.
    @ObservationIgnored var xcodeMissing = false
    @ObservationIgnored var lastUSB: Set<PhoneKind>?
    @ObservationIgnored var serverFacts: [ServerFacts] = []
    /// Port → the server process its builds are heard from (`hearBuilds`), and the listener.
    @ObservationIgnored var buildListeners: [Int: (pid: Int32, task: Task<Void, Never>)] = [:]
    /// Port → when its server's `/events` stream ended, while it is not listened to.
    @ObservationIgnored var buildsEnded: [Int: Date] = [:]
    /// Port → platform → when its server last finished building an app bundle for it.
    @ObservationIgnored var builds: [Int: [String: Date]] = [:]
    /// Port → the server process whose `/events` stream ended (`buildsEnded`): another one there is asked at once.
    @ObservationIgnored var buildsEndedPid: [Int: Int32] = [:]
    /// Port → when its server process was first listened to, and which: a new one whose stream fails is asked again soon.
    @ObservationIgnored var buildsFirstAsked: [Int: (pid: Int32, at: Date)] = [:]
    /// Port → the server process whose `/events` failed at once, with nothing heard, and how many times in a row.
    @ObservationIgnored var buildsRefused: [Int: (pid: Int32, count: Int)] = [:]
    /// Port → platform → when that build started, where it was heard.
    @ObservationIgnored var buildStarts: [Int: [String: Date]] = [:]
    /// Port → the connections to its server no phone held, by name → when each was first seen (`PhonesLogic.foreign`).
    @ObservationIgnored var foreignSeen: [Int: [String: Date]] = [:]
    /// The rounds set off by builds, waiting.
    /// The rounds `readSoon` set off and not yet run, each by its number; one removes itself once it has run.
    @ObservationIgnored var buildRoundTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored var buildRoundNext = 0
    @ObservationIgnored var folders: [Int32: FolderFacts] = [:]
    @ObservationIgnored var targetsByPort: [Int: [MetroTarget]] = [:]
    /// The last answer from each server, kept through a few missed ones (Metro is slow to answer while it bundles).
    @ObservationIgnored var metroMemory: [Int: MetroMemory] = [:]
    @ObservationIgnored var links = LinkFacts()
    /// Learned app ids per phone id, as `device-ids.json` keeps them; `nil` until loaded.
    @ObservationIgnored var learned: [String: [String]]?
    /// App ids found on a phone (`devicectl device info apps`, `pm list packages`), by phone and project.
    @ObservationIgnored var appIDs: [AppKey: String] = [:]
    /// Phones with a Connect running: further presses wait until it settles.
    @ObservationIgnored var inFlight: Set<String> = []
    /// Builds already connected after an iOS install, by `buildKey(_:)`.
    @ObservationIgnored var autoConnected: Set<String> = []
    /// The first session reading since `start` has been taken: builds already done then are not connected.
    @ObservationIgnored var sessionsSeeded = false
    @ObservationIgnored var isRefreshing = false
    /// What the readings remember of each phone on each server (`PhonesLogic.presence`).
    @ObservationIgnored var presence: [String: [Int: Presence]] = [:] {
        didSet {
            if presence != oldValue {
                savePresence(changedMoreThanSightings: !Presence.sameButSightings(presence, presenceSaved ?? oldValue))
            }
        }
    }
    /// When `presence` was last written: a round that only moved its sightings on writes at most once a minute.
    @ObservationIgnored var presenceSavedAt: Date?
    /// `presence` as last written, which a change is weighed against.
    @ObservationIgnored var presenceSaved: [String: [Int: Presence]]?
    /// `presence` was read from disk, once, before the first round.
    @ObservationIgnored var presenceLoaded = false
    /// Which Android devices are tablets, asked once per device: see `androidShapes(of:known:adb:at:runner:)`.
    @ObservationIgnored var androidShapes: [String: AndroidShape] = [:]
    /// Phone id → when Niche last restarted its app (a Connect or Restart App, pressed or sent).
    @ObservationIgnored var restartedAt: [String: Date] = [:]
    /// Contract versions of session files already logged as skipped: each is said once per launch.
    @ObservationIgnored var loggedVersions: Set<Int> = []

    /// - Parameters:
    ///   - runner: runs devicectl, adb, lsof, git, scutil (`ProcessCommandRunner` in the app).
    ///   - now: the clock, for the freshness of session files, timers and elapsed build time.
    ///   - sleep: waits between readings; `nil` sleeps on the real clock (see `RealClock`), tests hand in their own.
    ///   - directories: the roots the contract's files live under.
    public convenience init(
        runner: any CommandRunning = ProcessCommandRunner(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        directories: AppDirectories
    ) {
        self.init(
            runner: runner, now: now, sleep: sleep, directories: directories, metro: URLSessionMetro(),
            processes: SystemProcessTable(), rules: .standard, isExecutable: { ToolPaths.isExecutableFile($0) },
            environment: ProcessInfo.processInfo.environment, ownPID: getpid(),
            readProject: { PhonesModule.readProject(folder: $0) }
        )
    }

    /// Every seam, for tests.
    init(
        runner: any CommandRunning, now: @escaping @Sendable () -> Date, sleep: (@Sendable (Duration) async throws -> Void)?,
        directories: AppDirectories, metro: any MetroReading, processes: any ProcessTableReading, rules: PhonesRules,
        isExecutable: @escaping @Sendable (String) -> Bool, environment: [String: String], ownPID: Int32,
        readProject: @escaping @Sendable (String) -> String? = { _ in nil },
        pluginInstaller: (any HookInstalling)? = nil
    ) {
        self.runner = runner; self.now = now; self.sleep = sleep
        self.paths = BuildWatchPaths(directories: directories)
        self.home = directories.home
        self.metro = metro; self.processes = processes; self.rules = rules; self.isExecutable = isExecutable
        self.appEnvironment = environment; self.ownPID = ownPID
        self.readProject = readProject
        self.isFixture = false
        self.pluginInstaller = pluginInstaller ?? BuildWatchPlugin.installer(
            directories: directories,
            bundled: Bundle.main.resourceURL?.appending(path: "BuildWatchPlugin", directoryHint: .isDirectory)
        )
        self.snapshot = .empty(at: now())
    }

    /// Fixed data, touching nothing: no command, file, process or server is read.
    init(
        fixture snapshot: Snapshot, connects: [String: ConnectRecord] = [:], rules: PhonesRules = .standard,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        runner = NoCommands()
        self.now = now
        sleep = nil
        let nowhere = AppDirectories.rooted(at: URL(filePath: "/nonexistent", directoryHint: .isDirectory))
        paths = BuildWatchPaths(directories: nowhere)
        home = nowhere.home
        metro = NoMetro(); processes = NoProcesses(); self.rules = rules
        isExecutable = { _ in false }; readProject = { _ in nil }; appEnvironment = [:]; ownPID = 0
        isFixture = true
        pluginInstaller = nil
        self.snapshot = snapshot
        self.connects = connects
        liveActivity = PhonesActivity.make(sessions: snapshot.sessions, dismissed: [], now: now())
    }

    /// The module the app runs: the real tools, the real Application Support folder.
    public static func live() -> PhonesModule { PhonesModule(directories: .live) }

    /// Invented phones, servers and sessions, already showing. Runs no command and reads or writes no file.
    public static func sample() -> PhonesModule { PhonesModule(fixture: PhonesSamples.snapshot(now: Date())) }

    // MARK: Lifecycle

    /// Starts the readings: devices every 3 s while the card shows, 15 s while an app session is open, a minute
    /// otherwise; session files every 2 s, the heartbeat every 5 s. Nothing in fixture mode.
    public func start(_ context: ModuleContext) async {
        guard !running else { return }
        running = true
        log = context.log
        sessionsSeeded = false
        if !isFixture { loadHidden(from: context.settings) }
        if !isFixture {
            startDevicePolling()
            sessionTask = loop(every: .seconds(2)) { await $0.readSessions() }
            heartbeatTask = loop(every: .seconds(5)) { $0.writeHeartbeat() }
        }
        if let installer = pluginInstaller {
            let settings = home.appending(path: ".claude/settings.json")
            let environment = appEnvironment, home = home
            let read = { @Sendable () -> (HookInstallStatus, [String]) in
                (installer.status(), BuildWatchPlugin.loadedTheOldWay(settings: settings, environment: environment, home: home))
            }
            await queuePluginWork { module in
                // Read first: the refresh can take minutes, and the page's notes go by what is set up meanwhile.
                (module.pluginStatus, module.pluginLoadedTheOldWay) = await Task.detached { read() }.value
                let lines = await Task.detached { await installer.prepare() }.value
                (module.pluginStatus, module.pluginLoadedTheOldWay) = await Task.detached { read() }.value
                for line in lines { context.log.notice("build-watch plugin: \(line, privacy: .public)") }
            }
        }
        context.log.notice("started")
    }

    /// Stops every reading and removes the heartbeat, so the plugin shows its band again at once. A Connect or
    /// Disconnect under way is cancelled: it starts no further command and changes nothing it shows. A command already
    /// running (a launch on a phone) is left to finish or time out.
    public func stop() {
        turnTask?.cancel(); turnTask = nil
        for task in actionTasks.values { task.cancel() }
        actionTasks = [:]
        guard running else { return }
        running = false
        deviceTask?.cancel(); deviceTask = nil
        nap?.cancel(); nap = nil; loopInterval = nil
        for hearing in buildListeners.values { hearing.task.cancel() }
        buildListeners = [:]; builds = [:]; buildStarts = [:]; buildsEnded = [:]; buildsEndedPid = [:]; buildsFirstAsked = [:]
        buildsRefused = [:]; foreignSeen = [:]; hostAddresses = [:]; lookupTimes = [:]
        for task in buildRoundTasks.values { task.cancel() }
        buildRoundTasks = [:]
        sessionTask?.cancel(); sessionTask = nil
        heartbeatTask?.cancel(); heartbeatTask = nil
        if !isFixture { try? FileManager.default.removeItem(at: paths.heartbeat) }
    }

    /// The card appeared: read now, then every 3 s until it goes.
    func cardAppeared() {
        viewers += 1
        readSoonerIfDue()
    }

    /// The card went: the loop finishes its wait, then waits longer.
    func cardDisappeared() {
        viewers = max(0, viewers - 1)
    }

    /// The interval between device readings now: 3 s while the card shows, 15 s while an app session is open, else
    /// a minute (nothing to show, so only a phone turning up matters).
    var deviceInterval: Duration {
        if viewers > 0 { return .seconds(3) }
        return snapshot.sessions.contains(where: \.isAppFolder) ? .seconds(15) : .seconds(60)
    }

    /// Ends the device loop's wait when the interval is now shorter than the one it waits, so it reads at once and
    /// then keeps the new pace. A reading in progress is never interrupted: the loop picks the pace up after it.
    func readSoonerIfDue() {
        guard running, !isFixture, let waiting = loopInterval, deviceInterval < waiting else { return }
        nap?.cancel()
    }

    private func startDevicePolling() {
        deviceTask?.cancel()
        let sleep = sleep
        deviceTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshDevices()
                guard !Task.isCancelled else { return }
                let interval = self.deviceInterval
                let nap = Task { try await RealClock.sleep(interval, using: sleep) }
                self.nap = nap
                self.loopInterval = interval
                _ = try? await nap.value  // ends early when cut short by `readSoonerIfDue`
                self.loopInterval = nil
            }
        }
    }

    /// Runs a button's slow work in a task `stop()` can cancel.
    func runAction(_ work: @escaping @MainActor (PhonesModule) async -> Void) {
        let id = UUID()
        // On the main actor, like this method: the task starts only after it is noted.
        actionTasks[id] = Task { [weak self] in
            guard let self else { return }
            await work(self)
            self.actionTasks[id] = nil
        }
    }

    private func loop(every interval: Duration, _ work: @escaping @MainActor (PhonesModule) async -> Void) -> Task<Void, Never> {
        let sleep = sleep
        return Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await work(self)
                do { try await RealClock.sleep(interval, using: sleep) } catch { return }
            }
        }
    }

    // MARK: UI

    /// Each Claude Code window's name by session id, for naming its app server ("General UI fixes"). The app
    /// wires it to the Claude sessions module; read while drawing, so the names follow a rename.
    @ObservationIgnored public var windowNames: @MainActor () -> [String: String] = { [:] }

    /// What the card shows now.
    var card: PhonesCardModel {
        PhonesCardModel(
            snapshot: snapshot, connects: connects, dismissed: dismissed, now: now(), rules: rules, sentTo: sentTo,
            windowNames: windowNames(), hidden: hiddenPhones
        )
    }

    /// What brings a session's older plugin up to date: a restart only once Niche keeps the copy Claude Code loads.
    var olderPluginFix: PhonesCopy.OlderPluginFix {
        guard pluginInstaller != nil else { return .restart }
        if !pluginLoadedTheOldWay.isEmpty { return .removeOldFolder }
        return pluginStatus == .installed ? .restart : .setUp
    }

    /// What the page shows now, on its own tab or in a Home box: the same.
    var page: PhonesPageModel {
        PhonesPageModel(
            snapshot: snapshot, connects: connects, dismissed: dismissed, now: now(), rules: rules, sentTo: sentTo,
            windowNames: windowNames(), hidden: hiddenPhones, olderPluginFix: olderPluginFix
        )
    }

    /// The compact card in a Home box smaller than the whole grid, else the page.
    public func panelView() -> AnyView { AnyView(PhonesPanel(module: self)) }

    /// Show Hidden Devices, while any device is hidden.
    public func settingsView() -> AnyView? { AnyView(PhonesSettings(module: self)) }

    // MARK: Build tracking

    /// Reads again whether build tracking is set up, what setting it up does, and whether the plugin is also loaded
    /// the old way; when the settings show.
    public func reloadBuildTracking() {
        guard let installer = pluginInstaller else { return }
        let settings = home.appending(path: ".claude/settings.json")
        let environment = appEnvironment, home = home
        Task {
            let (status, plan, oldWay) = await Task.detached {
                (installer.status(), installer.plan(),
                 BuildWatchPlugin.loadedTheOldWay(settings: settings, environment: environment, home: home))
            }.value
            pluginStatus = status; pluginPlan = plan; pluginLoadedTheOldWay = oldWay
        }
    }

    /// Installs the build-watch plugin into Claude Code from the app's copy, after a backup of its settings.
    /// Waits for the refresh at start, if it still runs.
    public func setUpBuildTracking() async {
        guard let installer = pluginInstaller else { return }
        await queuePluginWork { module in
            module.pluginResult = await Task.detached { await installer.install() }.value
            await module.settle(installer)
        }
    }

    /// Removes the plugin from Claude Code, and Niche's copy with it. Waits for the refresh at start, if it still runs.
    public func removeBuildTracking() async {
        guard let installer = pluginInstaller else { return }
        await queuePluginWork { module in
            module.pluginResult = await Task.detached { await installer.uninstall() }.value
            await module.settle(installer)
        }
    }

    private func settle(_ installer: any HookInstalling) async {
        let (status, plan) = await Task.detached { (installer.status(), installer.plan()) }.value
        pluginStatus = status; pluginPlan = plan
        reloadBuildTracking()
    }

    /// Runs `work` once the plugin work queued before it is done, with `isChangingPlugin` set until nothing is left.
    func queuePluginWork(_ work: @escaping @MainActor (PhonesModule) async -> Void) async {
        let previous = pluginWork
        pluginJobs += 1
        isChangingPlugin = true
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
            self.pluginJobs -= 1
            if self.pluginJobs == 0 { self.isChangingPlugin = false }
        }
        pluginWork = task
        await task.value
    }

    // MARK: Hidden devices

    /// Reads the hidden devices from Settings, and keeps them there from now on.
    func loadHidden(from settings: SettingsStore) {
        self.settings = settings
        hiddenPhones = Set(settings.get(Self.hiddenKey))
        hiddenUntilGone = Set(settings.get(Self.hiddenUntilGoneKey)).intersection(hiddenPhones)
    }

    /// Stops listing a device, on the tab and on Home, until it next comes into reach: one in reach now must go out of
    /// reach first.
    func hide(_ phoneID: String) {
        guard !phoneID.isEmpty, hiddenPhones.insert(phoneID).inserted else { return }
        if snapshot.phones.contains(where: { $0.id == phoneID && $0.link != .off }) { hiddenUntilGone.insert(phoneID) }
        saveHidden()
    }

    /// Lists every hidden device again.
    func showHiddenPhones() {
        guard !hiddenPhones.isEmpty else { return }
        hiddenPhones = []
        hiddenUntilGone = []
        saveHidden()
    }

    /// Lists again the hidden devices `phones` has in reach, unless one was hidden while in reach and has not been
    /// out of reach, or unlisted, since. So a device hidden while away comes back when it does, even while Niche was
    /// not running, and one hidden while connected stays hidden while it stays connected.
    func unhideReturning(_ phones: [Phone]) {
        guard !hiddenPhones.isEmpty else { return }
        let inReach = Set(phones.filter { $0.link != .off }.map(\.id))
        let gone = hiddenUntilGone.subtracting(inReach)
        let back = hiddenPhones.intersection(inReach).subtracting(hiddenUntilGone)
        guard !gone.isEmpty || !back.isEmpty else { return }
        hiddenUntilGone.subtract(gone)
        hiddenPhones.subtract(back)
        saveHidden()
    }

    private func saveHidden() {
        settings?.set(Self.hiddenKey, hiddenPhones.sorted())
        settings?.set(Self.hiddenUntilGoneKey, hiddenUntilGone.sorted())
    }
}

/// A runner that runs nothing, for fixtures.
private struct NoCommands: CommandRunning {
    func run(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: Duration) async -> CommandResult {
        CommandResult(status: -1)
    }
}

private struct NoMetro: MetroReading {
    func list(port: Int) async -> Data? { nil }
}

private struct NoProcesses: ProcessTableReading {
    func parent(of pid: Int32) -> Int32? { nil }
    func workingDirectory(of pid: Int32) -> String? { nil }
    func isAlive(_ pid: Int32) -> Bool { false }
}
