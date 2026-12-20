import Foundation
import NotchCore

// What the card and the wing show, worked out from one reading. Pure: the view only draws `PhonesCardModel`.

/// The server a Connect sent a phone to, and when it got there.
struct SentRecord: Sendable, Equatable {
    var port: Int
    var at: Date
}

/// The module's timers, in seconds.
enum PhonesTimers {
    /// A Connect that has not reached its server by then has failed (`PhonesLogic.state` keeps the same wait).
    static let connect: TimeInterval = 30
    /// A failed Connect says so this long, then the row goes back to where the phone stands.
    static let failedConnect: TimeInterval = 120
    /// A Connect whose server stopped is kept this long, its row Not live with nothing to try again; then the row
    /// goes back to where the phone stands.
    static let serverStopped: TimeInterval = 10
    /// After an install the app restarts and reconnects: no "not live" note until then.
    static let reconnectGrace: TimeInterval = 15
    /// A finished build stays on the card this long.
    static let doneRow: TimeInterval = 120
    /// An iOS build that finished longer ago than this is not connected automatically.
    static let autoConnect: TimeInterval = 120
    /// A failed build's attention activity lasts this long.
    static let failedActivity: TimeInterval = 600
    /// A finished build's activity lasts this long.
    static let doneActivity: TimeInterval = 30
    /// A session file older than this is ignored.
    static let sessionFresh: TimeInterval = 60
    /// A session file older than this is deleted.
    static let sessionKeep: TimeInterval = 86_400
    /// A running build with no estimate that has run this long may be stuck, so it can be cleared.
    static let stuckWithoutEstimate: TimeInterval = 1_200

    /// Whether a running build is so far past its estimate (twice it, and five minutes over), or has run so long
    /// with none, that it may be stuck: a signing prompt, or a shell that died while its session lives on.
    static func isStuck(elapsed: TimeInterval, estimate: TimeInterval) -> Bool {
        estimate > 0 ? elapsed > max(estimate * 2, estimate + 300) : elapsed > stuckWithoutEstimate
    }

    /// How far a running build's ring is. Where the build-watch plugin says (`reported`): it revises its estimate from
    /// the build's own output and never goes back, so it is drawn as it is. Otherwise along the estimate; for a guess,
    /// along a curve that is about 63% of the way at the guess (`1 - e^(-elapsed / estimate)`), the plugin's own,
    /// and with no estimate at all at `ringWithoutEstimate`. Never past 95% before it ends, so a slow build waits
    /// almost full rather than turning into a spinner or looking done.
    static func progress(
        elapsed: TimeInterval, estimate: TimeInterval, isGuess: Bool = false, reported: Double? = nil
    ) -> Double {
        if let reported { return min(0.95, max(0, reported)) }
        let along = estimate > 0 && !isGuess
            ? elapsed / estimate : 1 - exp(-max(0, elapsed) / (estimate > 0 ? estimate : ringWithoutEstimate))
        return min(0.95, max(0, along))
    }

    /// With no estimate at all, the ring is about 63% of the way after this long.
    static let ringWithoutEstimate: TimeInterval = 180
}

extension SessionFile {
    /// One build of one session: the session, the build's platform and its start. Dismissals and the auto-connect
    /// are kept by it, so a new build after a dismissal shows again.
    func buildKey(_ build: Build) -> String { "\(sessionID)@\(build.platform.rawValue)@\(Int64(build.startedAt))" }

    /// The builds `dismissed` leaves, with their session, oldest first.
    func shownBuilds(dismissed: Set<String>) -> [SessionBuild] {
        allBuilds.filter { !dismissed.contains(buildKey($0)) }.map { SessionBuild(session: self, build: $0) }
    }
}

/// One build and the session it belongs to.
struct SessionBuild: Sendable, Equatable {
    var session: SessionFile
    var build: SessionFile.Build
}

/// Taking turns: while two or more builds run (or two or more failed), the wing and the card's header show each in
/// turn for `length`, in step, the turn worked out from the clock alone.
enum PhonesTurns {
    static let length: TimeInterval = 3

    /// `builds` in turn order: by start, then by session and platform, so every reading orders them alike.
    static func ordered(_ builds: [SessionBuild]) -> [SessionBuild] {
        builds.sorted {
            ($0.build.startedAt, $0.session.sessionID, $0.build.platform.rawValue)
                < ($1.build.startedAt, $1.session.sessionID, $1.build.platform.rawValue)
        }
    }

    /// floor(now / length) mod count; 0 with fewer than two.
    static func index(count: Int, now: Date) -> Int {
        guard count > 1 else { return 0 }
        let turn = Int((now.timeIntervalSince1970 / length).rounded(.down))
        return ((turn % count) + count) % count
    }

    /// The one whose turn it is, in turn order.
    static func current(_ builds: [SessionBuild], now: Date) -> SessionBuild? {
        let ordered = ordered(builds)
        return ordered.isEmpty ? nil : ordered[index(count: ordered.count, now: now)]
    }

    /// Seconds until the next turn begins.
    static func untilNext(after now: Date) -> TimeInterval {
        length - now.timeIntervalSince1970.truncatingRemainder(dividingBy: length)
    }
}

extension SessionFile.Build.Platform {
    var label: String {
        switch self {
        case .iOS: "iOS"
        case .android: "Android"
        }
    }
}

/// The card's words for what went wrong, in Niche's voice.
enum PhonesCopy {
    /// A server's line while something builds for it: "Building iOS", "Building iOS and Android".
    static func building(_ platforms: [SessionFile.Build.Platform]) -> String {
        "Building " + platforms.map(\.label).joined(separator: " and ")
    }

    /// The module's name: its tab, its Settings pane and its cards' header.
    static let title = "Test devices"

    /// The empty list's next action, and under it what a phone needs before the Mac lists it; without the tools
    /// that find them, which to install.
    static func empty(missing: Set<PhoneTool>) -> (title: String, message: String) {
        let plugIn = "Plug in a phone or tablet and unlock it"
        if missing.isSuperset(of: [.xcode, .adb]) {
            return (
                "Install Xcode or Android's adb to list devices",
                "Xcode finds iPhones and iPads; the Android platform tools (adb) find Android devices."
            )
        } else if missing.contains(.xcode) {
            return (plugIn, "Android: turn on USB debugging. iPhones and iPads need Xcode, which isn't installed.")
        } else if missing.contains(.adb) {
            return (plugIn, "iPhone and iPad: pair it in Xcode. Android devices need adb, which wasn't found.")
        }
        return (plugIn, "iPhone and iPad: pair it in Xcode. Android: turn on USB debugging.")
    }

    /// "How it works", on the tab: what the module is for, then where each of its three parts comes from.
    enum Guide {
        static let title = "How it works"
        static let intro = "For React Native apps: which project's code each device runs, and whether it shows changes live."
        static let steps = [
            "Devices: an iPhone or iPad paired in Xcode, or an Android device with USB debugging on.",
            "Code: a project with its dev server (Metro) running, named after its Claude Code window.",
            "Run opens the app on a device with that code. A green dot: changes show as they are saved.",
        ]
        static let open = "How It Works"
        static let close = "Back to Builds and Dev Servers"
    }

    /// What the pointer says over each part, for what a short line leaves out.
    enum Help {
        static func run(_ code: String, on phone: String) -> String {
            "Opens the app on \(phone) with the code from \(code). Changes saved there then show on it at once."
        }
        static func runMenu(on phone: String) -> String {
            "Opens the app on \(phone) with the code from the chosen Claude Code window."
        }
        static func restartWithMenu(on phone: String) -> String {
            "Restarts the app on \(phone) with another Claude Code window's code."
        }
        static func restart(on phone: String, code: String) -> String {
            "Quits and reopens the app on \(phone), connected to \(code), so the latest changes show. Unlock it first."
        }
        static func inNativeFolder(_ folder: String, port: Int, of app: String) -> String {
            "Started in \(app)/\(folder), where imports set from the folder it starts in (such as ~/) may not resolve, so an app that loads from it can show an error. If it does, stop it and start it again from the \(app) folder, on port \(port)."
        }
        static func live(_ code: String, phone: String, via: String) -> String {
            "The app on \(phone) runs the code from \(code) and shows changes as they are saved. Connected by \(via)."
        }
        static func oldBuild(_ code: String, phone: String, via: String) -> String {
            "A new build is on its way to \(phone). Until it installs, the app there is the one built before, and it still shows changes saved in \(code). Connected by \(via)."
        }
        static func notLive(phone: String, via: String) -> String {
            "\(phone) is connected to the Mac by \(via), but its app follows no project now. Run opens it on one."
        }
        static let noServer = "A phone runs code from a React Native project's dev server (Metro). Start one in the project, and it shows here to run."
        static let approval = "Android asks once for each Mac whether to allow USB debugging. With no prompt on its screen, unplug it and plug it in again."
        static let releaseCopy = "A release build has live changes turned off. A debug build, installed from the project, shows them."
        static func ready(_ servers: [String]) -> String {
            "Projects with a dev server running, by Claude Code window and port: \(servers.joined(separator: ", ")). Any phone can run any of them."
        }
        /// Out of date: the app is open, but its Fast Refresh connection is gone.
        static func stale(_ code: String, phone: String, via: String) -> String {
            "The app on \(phone) is open, but saved changes from \(code) no longer reach it: its dev server restarted, the cable was pulled, or the phone slept on Wi‑Fi. Restart the app to see them again. Connected by \(via)."
        }
        /// The same, back on another branch than the one the app loaded its code from.
        static func stale(running new: String, still old: String) -> String {
            "The app still runs the code it loaded from \(old); its dev server now runs \(new). Restart the app to run \(new)."
        }
        /// Opening, on the project it opens with.
        static func opening(_ code: String) -> String { "Opening the app with \(code). Unlock the phone if nothing happens." }
    }

    /// Out of date: the app is open but saved changes no longer reach it. The project, and a branch that changed
    /// under it, are the tooltip's to say.
    static let stale = "Restart to see changes"
    /// While Run, Restart or Try Again opens the app.
    static let opening = "Opening the app…"
    /// Live, from whichever server it is: a phone has no server it ought to be on.
    static func live(_ code: String) -> String { "Live from \(code)" }
    /// Live, while a build for it runs: what it shows is the app built before, until the new one installs.
    static let oldBuild = "Showing an old build"
    /// A server's line when it runs in its app's `ios` or `android` folder: the place named as its tooltip names it.
    static func inNativeFolder(_ folder: String, of app: String) -> String { "in \(app)/\(folder)" }
    /// What opens the app on a project: a phone not live's button for one, a menu for more; a live or out-of-date
    /// phone's menu of the others, which restarts it with one.
    static let run = "Run"
    /// A device's menu: stop listing it until it next comes into reach.
    static let hide = "Hide"
    /// An Android device's menu, on adb over Wi‑Fi: end that connection.
    static let disconnect = "Disconnect"
    /// Settings › Test devices, while any device is hidden.
    enum Hidden {
        static let title = "Hidden devices"
        static let show = "Show Hidden Devices"
        static func count(_ n: Int) -> String { n == 1 ? "1 device is hidden." : "\(n) devices are hidden." }
        static let footer = "A hidden device is listed again on its own once it comes back into reach."
    }

    /// A phone row's one button: quits and relaunches the app on that phone, on the project it is on.
    static let restart = "Restart App"
    /// The header over the other projects in a live or out-of-date phone's Run menu.
    static let restartWith = "Restart With Another Project"

    /// The words written for "the phone" said of the device they are about: a tablet is no phone. Said as "tablet",
    /// so the same words serve an Android tablet once one can be told apart. Phones, and devices not known, stay
    /// "the phone".
    static func naming(_ text: String, for kind: PhoneKind?) -> String {
        guard kind == .iPad else { return text }
        return text
            .replacingOccurrences(of: "The phone", with: "The tablet")
            .replacingOccurrences(of: "the phone", with: "the tablet")
            .replacingOccurrences(of: "this phone", with: "this tablet")
            .replacingOccurrences(of: "Phone is", with: "Tablet is")
    }

    /// Why opening the app failed, as its row says it: one short line for each thing to do, the full sentence in the
    /// tooltip.
    enum Failure: Equatable {
        /// Locked.
        case locked
        /// Too slow to answer: devicectl's wait ran out, most often on a phone that locked meanwhile.
        case slow
        /// The Mac lost the phone, on the cable or the Wi‑Fi.
        case unreachable
        /// Android asking whether to allow USB debugging.
        case allow
        /// Nothing to open: the app was never built to the phone.
        case noApp
        /// The app opened, but never reached its dev server in the wait (another Wi‑Fi, a VPN, a first bundle slow
        /// to build).
        case timedOut
        /// Anything else; `canRetry` false where trying again can only fail again.
        case other(canRetry: Bool)

        var line: String {
            switch self {
            case .locked: "Phone is locked"
            case .slow: "Took too long to answer"
            case .unreachable: "Mac can't reach the phone"
            case .allow: PhonesCopy.approval
            case .noApp: "App isn't on the phone"
            case .timedOut: "Didn't reach the dev server"
            case .other: "Couldn't open the app"
            }
        }

        /// Try Again can help: not without the app, nor without adb or an app to tell.
        var canRetry: Bool {
            switch self {
            case .noApp: false
            case .other(let canRetry): canRetry
            default: true
            }
        }

        /// The kind of one of the sentences Niche words a failed opening in (`PhonesLogic.connectError`, the
        /// constants here). A sentence not known is `other`.
        init(_ sentence: String) {
            switch sentence {
            case PhonesLogic.connectLocked: self = .locked
            case PhonesLogic.connectSlow: self = .slow
            case PhonesLogic.connectUnreachableCable, PhonesLogic.connectUnreachableWifi: self = .unreachable
            case PhonesLogic.connectUnauthorized: self = .allow
            case PhonesLogic.connectNoApp: self = .noApp
            case PhonesLogic.connectTimedOut: self = .timedOut
            case PhonesCopy.noAdb, PhonesCopy.unknownServer: self = .other(canRetry: false)
            default: self = .other(canRetry: true)
            }
        }
    }

    /// A failed build, by the kind the plugin read from its output.
    static func buildError(_ kind: BuildErrorKind?) -> String {
        switch kind ?? .unknown {
        case .locked: "The phone is locked. Unlock it, then build again."
        case .diskFull: "The Mac's disk is full. Free some space, then build again."
        case .phoneFull: "The phone is out of space. Free some space on it, then build again."
        case .oldCopy: "An older copy of the app blocks the install. Delete it from the phone, then build again."
        case .signing: "Xcode couldn't sign the app for this phone: a setup problem, not the code."
        case .noDevice: "The Mac can't see the phone. Unlock it and keep it on the Mac's Wi‑Fi or cable."
        case .stopped: "The build was stopped before it finished."
        case .unknown: "The build stopped with an error."
        }
    }

    /// Where a build to a Simulator (iOS) or an emulator (Android) went.
    static func simulator(_ platform: SessionFile.Build.Platform) -> String {
        platform == .iOS ? "the Simulator" : "the emulator"
    }

    /// A build's target that the Mac cannot reach.
    static func cantReach(_ target: String) -> String {
        "\(target) can't be reached from the Mac. Unlock it and join the Mac's Wi‑Fi."
    }

    static let noMacName = "The Mac's network name isn't known yet. Wait a moment, then try again."
    static let noAdb = "Android's adb wasn't found. Install the Android platform tools, then run the app again."
    static let unknownApp = "Which app is this project's isn't known yet. Build it to the phone once."
    /// A Connect to a server whose folder holds no React Native app and no session: which app it serves can't be told.
    static let unknownServer = "This dev server's folder has no React Native app, so which app to open isn't known."
    /// A Connect whose dev server stopped before the app opened on it: the log's words, and what keeps its row Not
    /// live for `PhonesTimers.serverStopped`.
    static let serverStopped = "The dev server stopped before the app could open."
    static let releaseCopy = "Has a release build of the app, which can't show live changes."
    /// The release build's line: the tooltip says the rest.
    static let releaseLine = "Release build, no live changes"
    /// An Android phone that has not yet allowed this Mac to debug it.
    static let approval = "Allow USB debugging"
    /// A phone in reach whose app follows no project, with one to run beside it.
    static let notLive = "Not live"
    /// A phone in reach with no project to run: as not live, its tooltip says why there is no Run.
    static let nothingToRun = notLive
    /// The page's servers column with nothing in it, centered as the devices column's empty state: what is missing,
    /// then the next action.
    static let noServerTitle = "No dev server running"
    static let noServerMessage = "Start Metro in a React Native project, or ask Claude Code to run the app."
    /// The same as one line, under builds that have no server yet.
    static let noServer = "\(noServerTitle). \(noServerMessage)"
    /// What brings an older session's plugin up to date. A restart does only when Niche keeps the plugin Claude Code
    /// loads: not when build tracking is not set up from Niche, nor while a folder in `CLAUDE_CODE_PLUGIN_DIRS` takes
    /// its place, where a restart loads the same old copy.
    enum OlderPluginFix: Equatable {
        case restart
        case setUp
        case removeOldFolder
    }

    /// Sessions whose plugin speaks another version of the contract: older ones restart, or first need build tracking
    /// set up or the old folder removed (`fix`); newer ones need Niche updated.
    static func outOfStep(_ versions: [Int], fix: OlderPluginFix = .restart) -> String? {
        let older = versions.filter { $0 < SessionFile.currentVersion }.count
        let newer = versions.filter { $0 > SessionFile.currentVersion }.count
        let lead = older == 1
            ? "A Claude Code session runs an older build-watch plugin."
            : "\(older) Claude Code sessions run an older build-watch plugin."
        let it = older == 1 ? "it" : "them", its = older == 1 ? "its" : "their"
        let olderLine: String = switch fix {
        case .restart: "\(lead) Restart \(it) to see \(its) builds here."
        case .setUp: "\(lead) Set up build tracking in Niche\u{2019}s Test devices settings, then restart \(it) to see \(its) builds here."
        case .removeOldFolder:
            "\(lead) \(older == 1 ? "It comes" : "They come") from a folder named in CLAUDE_CODE_PLUGIN_DIRS: remove it from there (in ~/.claude/settings.json or your shell), then restart \(it) to see \(its) builds here."
        }
        let lines = [
            older == 0 ? nil : olderLine,
            newer == 0 ? nil : newer == 1
                ? "A Claude Code session runs a newer build-watch plugin than this Niche. Update Niche to see its builds here."
                : "\(newer) Claude Code sessions run a newer build-watch plugin than this Niche. Update Niche to see their builds here.",
        ].compactMap(\.self)
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// Shown while no Claude Code session reports through the plugin: what the plugin adds.
    static let pluginNote = "With the build-watch plugin for Claude Code, each build shows its progress here."

    static func link(_ link: PhoneLink) -> String {
        switch link {
        case .cable: "cable"
        case .wifi: "Wi‑Fi"
        case .off: "off"
        }
    }

    /// "1:05".
    static func clock(_ seconds: TimeInterval) -> String { Format.playback(seconds: seconds) }
}

/// One action a button on the card performs.
enum CardAction: Sendable, Equatable, Hashable {
    /// Connect the phone to the server on `port`.
    case show(phoneID: String, port: Int)
    /// Connect again, to the port of the last Connect.
    case tryAgain(phoneID: String, port: Int)
    /// Ask the session to fix its failed build on `platform` (`nil`: its most recent one).
    case askFix(sessionID: String, platform: SessionFile.Build.Platform?)
    /// Dismiss the session's build on `platform` (`nil`: its most recent one).
    case dismissBuild(sessionID: String, platform: SessionFile.Build.Platform?)
    /// Stop listing the device until it next comes into reach (`PhonesModule.hiddenPhones`).
    case hide(phoneID: String)
    /// End adb's Wi‑Fi connection to an Android device (`adb disconnect`).
    case disconnect(phoneID: String)
}

/// Everything the card draws, in the order and amount it fits (about 430×184).
struct PhonesCardModel: Sendable, Equatable {
    enum Tone: Sendable, Equatable { case live, other, working, problem, off }

    struct Button: Sendable, Equatable, Identifiable {
        var title: String
        var action: CardAction
        var prominent = false
        /// In a menu, grey at the item's right edge: its server's port, where another has the same title.
        var badge: String?
        /// What the pointer says over it: what pressing it does, in a sentence.
        var help: String?
        var id: CardAction { action }
    }

    /// The build in the header: a ring while it runs, a mark when it ended.
    struct BuildLine: Sendable, Equatable {
        enum State: Sendable, Equatable { case running(progress: Double?), failed, stopped, done }
        var sessionID: String
        var platform: SessionFile.Build.Platform
        var state: State
        var text: String
        var canDismiss: Bool
        /// A running build: the device it builds for ("Månss iPhone", "the Simulator"), and how long it has run
        /// ("1:32"), for a server's row, which says them apart, with no phase and no estimate.
        var target: String? = nil
        var elapsed: String? = nil
    }

    struct Row: Sendable, Equatable, Identifiable {
        enum Mark: Sendable, Equatable {
            case dot(Tone, pulsing: Bool)
            case symbol(String, Tone)
        }
        var id: String
        var mark: Mark
        var title: String
        var detail: String
        var buttons: [Button]
        /// Shows a small Dismiss button at the end.
        var dismiss: CardAction?
        /// The detail goes under the title and the buttons, across the whole row, so a reason is not cut beside them.
        var isStacked = false
        /// More than the row shows: a tool's own error line, for the pointer and VoiceOver.
        var help: String?
        /// Restarts the app on the phone, on the server it is live on: a live or stale phone's one button, prominent
        /// while the phone is flagged. A dropped Fast Refresh connection never comes back by itself, and the server
        /// cannot tell.
        var restart: Button?
        /// How the Mac reaches the phone ("cable", "Wi‑Fi"), beside its name on the page; `nil` for one out of reach.
        var link: String?
        /// The other projects the phone can run (each choice's title), as one menu however many there are, titled Run:
        /// a live or out-of-date phone's restarts it with another project; one on none runs it, one click with one.
        var choices: [Button] = []
        /// The menu's title while there are `choices`.
        var menuTitle: String?
        /// A section header over the menu's choices: "Restart With Another Project" for a live or out-of-date phone,
        /// none for one on none.
        var menuHeader: String?
        var menuHelp: String?
        /// Its `choices` run a phone not live: at the row's end, and one click with one project to run. A live or
        /// out-of-date phone's restart it with another project, a menu however few there are: beside Restart, one
        /// click would move the phone without naming where. Set where the row is made, not read from the menu's title.
        var offersRun = false
        /// Run with one project to run: no choice to make, so one click runs it, and its label and tooltip say which.
        var runsAtOnce: Bool { offersRun && choices.count == 1 }
        /// Its menu goes on the button line, beside Restart, not at the end of the name's: a phone out of date, whose
        /// menu moves it to another project, which in a narrow column would leave the name a few characters.
        var menuOnButtonLine: Bool { !offersRun && liveFrom == nil && !choices.isEmpty }
        /// A live phone: the project it is live from, which the page's status line offers as the chosen one of
        /// its menu, beside `choices`.
        var liveFrom: String?
        /// Beside `liveFrom` in that menu, as `Button.badge` beside a choice.
        var liveFromBadge: String?
        /// A device's row: what it is, for its picture on the page; its model code when an Apple device.
        var device: PhoneKind?
        var modelCode: String?
        /// An iPad, or an Android device that says it is a tablet: drawn as one, with a tablet's wallpaper.
        var isTablet = false
        /// The device's right-click menu on the page, and the same as VoiceOver actions: Hide, and Disconnect for an
        /// Android device on adb over Wi‑Fi. None on a build's row.
        var deviceMenu: [Button] = []
    }

    struct ServerLine: Sendable, Equatable {
        var text: String
        var tone: Tone
        var button: Button?
        /// More than the line shows (a log's path), for the pointer and VoiceOver.
        var help: String?
    }

    var build: BuildLine?
    /// Every phone in reach, then a failed build's row: a card shows as many as its box holds, and lists the rest
    /// under them, scrolling (`PhonesCardLayout`).
    var rows: [Row]
    /// Shown when no phone can be reached.
    var emptyTitle: String?
    /// Under the title where the box has room, while no phone is known at all.
    var emptyMessage: String?
    var servers: ServerLine?

    /// The most rows the card holds; the servers line shows only when there are fewer.
    static let maxRows = 3
}

/// What the card and the page work out from one reading, before either picks what fits.
struct PhonesReading {
    let snapshot: Snapshot
    let connects: [String: ConnectRecord]
    let now: Date
    let rules: PhonesRules
    let sentTo: [String: SentRecord]
    /// Each Claude Code window's name by session id, as the Claude sessions card shows it.
    let windowNames: [String: String]
    /// The sessions shown: app folders only.
    let appSessions: [SessionFile]
    /// By port.
    let servers: [AppServer]
    /// The builds worth showing, every build of every session, the most pressing first: failed, running, then
    /// finished in the last two minutes; the latest of each. Dismissed builds are left out.
    let builds: [SessionBuild]

    init(
        snapshot: Snapshot, connects: [String: ConnectRecord], dismissed: Set<String>,
        now: Date, rules: PhonesRules, sentTo: [String: SentRecord], windowNames: [String: String] = [:]
    ) {
        self.snapshot = snapshot; self.connects = connects; self.now = now; self.rules = rules
        self.sentTo = sentTo; self.windowNames = windowNames
        appSessions = snapshot.sessions.filter(\.isAppFolder)
        servers = snapshot.servers.sorted { $0.port < $1.port }
        let shown = appSessions.flatMap { $0.shownBuilds(dismissed: dismissed) }.filter { pair in
            let b = pair.build
            let isOver = b.status == .done || b.isStopped
            return !isOver || now.timeIntervalSince(b.endedDate ?? b.startedDate) <= PhonesTimers.doneRow
        }
        func rank(_ b: SessionFile.Build) -> Int {
            if b.isStopped { return 2 }
            switch b.status { case .failed: return 0; case .running: return 1; case .done: return 2 }
        }
        builds = shown.sorted { a, b in
            rank(a.build) != rank(b.build) ? rank(a.build) < rank(b.build) : a.build.startedAt > b.build.startedAt
        }
    }

    /// The build the card's header shows: two or more failed take turns, else the one failed; with none failed,
    /// two or more running take turns; else the most pressing one. In step with the wing (`PhonesTurns`).
    var headline: SessionBuild? {
        let failed = builds.filter { $0.build.status == .failed && !$0.build.isStopped }
        let running = builds.filter { $0.build.status == .running }
        if failed.count > 1 { return PhonesTurns.current(failed, now: now) }
        if failed.isEmpty, running.count > 1 { return PhonesTurns.current(running, now: now) }
        return builds.first
    }

    func session(_ id: String?) -> SessionFile? { id.flatMap { id in snapshot.sessions.first { $0.sessionID == id } } }

    /// What a server is called on the card: the name of the Claude Code window it belongs to, whatever its branch is
    /// called; else its branch, shortened.
    func branch(of server: AppServer) -> String {
        if let id = server.ownerSessionID, let name = windowNames[id]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }
        return rules.shortBranch(server.branch ?? session(server.ownerSessionID)?.branch)
    }

    /// What is building for `server` now: the platforms of the running builds whose session it serves, or, for a
    /// session no server serves, whose command named its port. As an iOS install connects its phone (`Actions`).
    func building(on server: AppServer) -> [SessionFile.Build.Platform] {
        let platforms = appSessions.flatMap { s in
            s.allBuilds.filter { b in
                b.status == .running && (PhonesLogic.servingPort(for: s, servers: servers) ?? b.port) == server.port
            }.map(\.platform)
        }
        return [.iOS, .android].filter(platforms.contains)
    }

    func branch(port: Int) -> String {
        servers.first { $0.port == port }.map(branch(of:)) ?? "port \(port)"
    }

    /// A server's port, for a menu to show beside its name, when another server is called the same (two servers on
    /// one branch), so the two can be told apart. Nil otherwise, and the line never shows it.
    func portBadge(of port: Int) -> String? {
        guard let server = servers.first(where: { $0.port == port }) else { return nil }
        let name = branch(of: server)
        return servers.contains { $0.port != port && branch(of: $0) == name } ? "\(port)" : nil
    }

    /// The header line for one session's build, and a row when it failed or its phone can't be reached.
    /// - Parameter rowID: the row's id (one build on the card, one per build on the page).
    func build(_ s: SessionFile, _ b: SessionFile.Build, rowID: String) -> (line: PhonesCardModel.BuildLine, row: PhonesCardModel.Row?) {
        typealias Card = PhonesCardModel
        let elapsed = (b.endedDate ?? now).timeIntervalSince(b.startedDate)
        let target = rules.phone(for: b, in: snapshot.phones)
        // A Simulator or an emulator is named as such, never by its UDID, and is never out of reach.
        let named = b.onSimulator ? PhonesCopy.simulator(b.platform) : (b.target?.isEmpty == false ? b.target : nil) ?? target?.name
        let cantReach = !b.onSimulator && (b.target?.isEmpty == false) && (target == nil || target?.link == .off)
        switch b.status {
        case .running where b.isLost:
            return (Card.BuildLine(
                sessionID: s.sessionID, platform: b.platform, state: .running(progress: nil),
                text: "\(b.platform.label) · building · \(PhonesCopy.clock(elapsed))", canDismiss: true
            ), nil)
        case .running:
            let estimate = (b.estimateMs ?? 0) / 1000
            // A ring always, waiting at 95% past its estimate until the build ends.
            let progress = PhonesTimers.progress(elapsed: elapsed, estimate: estimate, isGuess: b.estimateIsGuess, reported: b.progress)
            let place = named.map { " for \($0)" } ?? ""
            // No × while it runs as expected: there it reads as cancel, which it is not. A build long overdue may
            // be stuck (a signing prompt, a shell that died while its session lives on), so it can be cleared.
            let line = Card.BuildLine(
                sessionID: s.sessionID, platform: b.platform, state: .running(progress: progress),
                // Where it goes and how long it has run, "Android for Pixel 8 · 2:26": no phase, no estimate, which
                // the ring alone shows.
                text: "\(b.platform.label)\(place) · \(PhonesCopy.clock(elapsed))",
                // Stuck by the best estimate there is: a cold build the plugin knows to be slow is not stuck yet.
                canDismiss: PhonesTimers.isStuck(elapsed: elapsed, estimate: (b.revisedEstimateMs ?? b.estimateMs ?? 0) / 1000),
                target: named,
                elapsed: PhonesCopy.clock(elapsed)
            )
            guard cantReach, let name = b.target else { return (line, nil) }
            return (line, Card.Row(
                id: rowID, mark: .symbol("exclamationmark.triangle.fill", .problem), title: "Building for \(name)",
                detail: PhonesCopy.cantReach(name), buttons: [], dismiss: nil
            ))
        case .failed where b.isStopped:
            return (Card.BuildLine(
                sessionID: s.sessionID, platform: b.platform, state: .stopped,
                text: "\(b.platform.label) build stopped after \(PhonesCopy.clock(elapsed))", canDismiss: true
            ), nil)
        case .failed:
            let line = Card.BuildLine(
                sessionID: s.sessionID, platform: b.platform, state: .failed,
                text: "\(b.platform.label) build failed after \(PhonesCopy.clock(elapsed))", canDismiss: false
            )
            return (line, Card.Row(
                id: rowID, mark: .symbol("exclamationmark.triangle.fill", .problem),
                title: "\(b.platform.label) build for \(named ?? (b.platform == .iOS ? "the device" : "the phone"))",
                detail: cantReach
                    ? PhonesCopy.cantReach(b.target ?? "")
                    : PhonesCopy.naming(PhonesCopy.buildError(b.errorKind), for: target?.kind),
                buttons: [Card.Button(title: "Ask Claude to Fix It", action: .askFix(sessionID: s.sessionID, platform: b.platform), prominent: true)],
                dismiss: .dismissBuild(sessionID: s.sessionID, platform: b.platform), isStacked: true, help: b.error
            ))
        case .done:
            let myPort = PhonesLogic.servingPort(for: s, servers: servers) ?? b.port
            let isLiveNow = myPort.map { target?.isLive(on: $0, since: b.startedDate) ?? false } ?? false
            let settling = now.timeIntervalSince(b.endedDate ?? now) < PhonesTimers.reconnectGrace
            let took = PhonesCopy.clock(elapsed)
            // The end it came to: live on the phone, installed and waiting for the app or not live, or an app built
            // and put on no phone.
            let text = b.outcome == .built ? "\(b.platform.label) app built in \(took)"
                : isLiveNow ? "Live on \(named ?? b.platform.label) · built in \(took)"
                : "Installed \(b.onSimulator ? "in" : "on") \(named ?? b.platform.label) in \(took)"
                    + (target == nil ? "" : settling ? " · waiting for the app" : " · not live yet")
            return (Card.BuildLine(sessionID: s.sessionID, platform: b.platform, state: .done, text: text, canDismiss: true), nil)
        }
    }

    /// The server a phone's row is held against: where it was last put, by a Connect or by a build from a session,
    /// whichever came later and still runs. It decides which Connect's outcome the row shows (connecting, failed, a
    /// release copy); a phone live anywhere is shown live from there.
    func homePort(_ phone: Phone) -> Int? {
        var put = appSessions.flatMap { s in s.allBuilds.map { (s, $0) } }.compactMap { s, b -> (Date, Int)? in
            guard rules.phone(for: b, in: snapshot.phones)?.id == phone.id,
                  let port = PhonesLogic.servingPort(for: s, servers: servers) ?? b.port else { return nil }
            return (b.startedDate, port)
        }
        if let sent = sentTo[phone.id] { put.append((sent.at, sent.port)) }
        return put.filter { at in servers.contains { $0.port == at.1 } }.max { $0.0 < $1.0 }?.1
    }

    /// One phone's row: the project it runs live, an opening under way or failed, a release build, or nothing; and
    /// the menu of the other projects it can run. One that has not allowed the Mac yet has no buttons. Only phones
    /// the Mac can reach get a row: the card and the page leave the others out.
    func phoneRow(_ phone: Phone) -> PhonesCardModel.Row {
        var row = stateRow(phone)
        row.device = phone.kind
        row.modelCode = phone.modelCode
        row.isTablet = phone.kind == .iPad || phone.isAndroidTablet
        row.deviceMenu = [PhonesCardModel.Button(title: PhonesCopy.hide, action: .hide(phoneID: phone.id))]
        if phone.kind == .android, phone.link == .wifi {
            row.deviceMenu.append(PhonesCardModel.Button(title: PhonesCopy.disconnect, action: .disconnect(phoneID: phone.id)))
        }
        return row
    }

    /// `phoneRow(_:)` without its menu.
    private func stateRow(_ phone: Phone) -> PhonesCardModel.Row {
        typealias Card = PhonesCardModel
        let via = PhonesCopy.link(phone.link)
        guard !phone.needsApproval else {
            return Card.Row(
                id: phone.id, mark: .dot(.problem, pulsing: false), title: phone.name,
                detail: PhonesCopy.naming(PhonesCopy.approval, for: phone.kind), buttons: [], help: PhonesCopy.Help.approval, link: via
            )
        }
        let record = connects[phone.id]
        let state = rules.state(phone, record?.port ?? homePort(phone) ?? phone.livePort, record, now)
        let others = servers.filter { $0.port != phone.livePort }
        let choices = others.map {
            Card.Button(title: branch(of: $0), action: .show(phoneID: phone.id, port: $0.port), badge: portBadge(of: $0.port))
        }
        // Not live: Run, at the row's end, a button for the one project, which its tooltip names, a menu for more.
        func notLive() -> Card.Row {
            guard !servers.isEmpty else {
                return Card.Row(
                    id: phone.id, mark: .dot(.off, pulsing: false), title: phone.name, detail: PhonesCopy.nothingToRun,
                    buttons: [], help: PhonesCopy.Help.noServer, link: via
                )
            }
            let menuHelp = choices.count == 1
                ? PhonesCopy.Help.run(choices[0].title, on: phone.name) : PhonesCopy.Help.runMenu(on: phone.name)
            return Card.Row(
                id: phone.id, mark: .dot(.off, pulsing: false), title: phone.name, detail: PhonesCopy.notLive, buttons: [],
                help: PhonesCopy.Help.notLive(phone: phone.name, via: via), link: via, choices: choices,
                menuTitle: PhonesCopy.run, menuHelp: menuHelp, offersRun: true
            )
        }
        switch state {
        // Live where it was last put, or elsewhere: the same, "Live from" where it is.
        case .live, .other:
            let port = phone.livePort ?? record?.port ?? 0
            let code = branch(port: port)
            // Live from whichever server it is, said the same way: a phone has no server it ought to be on. Saved
            // changes no longer reaching it is `.stale`. While a build for it runs, what it shows is the app built
            // before: still live, until the new one installs.
            // A build dismissed with its × is no longer shown, nor said here.
            let rebuilding = builds.contains {
                $0.build.status == .running && !$0.build.isLost && rules.phone(for: $0.build, in: snapshot.phones)?.id == phone.id
            }
            return Card.Row(
                id: phone.id, mark: .dot(.live, pulsing: false), title: phone.name,
                detail: rebuilding ? PhonesCopy.oldBuild : PhonesCopy.live(code), buttons: [],
                help: rebuilding
                    ? PhonesCopy.Help.oldBuild(code, phone: phone.name, via: via)
                    : PhonesCopy.Help.live(code, phone: phone.name, via: via),
                restart: port == 0 ? nil : restartButton(phone, port: port, code: code, flagged: false),
                link: via, choices: choices, menuTitle: choices.isEmpty ? nil : PhonesCopy.run,
                menuHeader: PhonesCopy.restartWith, menuHelp: PhonesCopy.Help.restartWithMenu(on: phone.name),
                liveFrom: port == 0 ? nil : code, liveFromBadge: portBadge(of: port)
            )
        case .stale:
            // Attached again, but Fast Refresh is gone: Restart App brings it back, and stands out.
            let port = phone.livePort ?? 0
            let code = branch(port: port)
            // Back from another branch than the app's code: the tooltip says both; the line is the same.
            let now = servers.first { $0.port == port }.flatMap { rules.shortBranch($0.branch) }
            let then = phone.loadedBranch.map(rules.shortBranch)
            let help = if let now, let then, now != then { PhonesCopy.Help.stale(running: now, still: then) }
                else { PhonesCopy.naming(PhonesCopy.Help.stale(code, phone: phone.name, via: via), for: phone.kind) }
            return Card.Row(
                id: phone.id, mark: .dot(.problem, pulsing: false), title: phone.name, detail: PhonesCopy.stale,
                buttons: [],
                help: help,
                restart: restartButton(phone, port: port, code: code, flagged: true),
                link: via, choices: choices, menuTitle: choices.isEmpty ? nil : PhonesCopy.run,
                menuHeader: PhonesCopy.restartWith, menuHelp: PhonesCopy.Help.restartWithMenu(on: phone.name)
            )
        case .connecting:
            return Card.Row(
                id: phone.id, mark: .dot(.working, pulsing: true), title: phone.name,
                detail: PhonesCopy.opening, buttons: [],
                help: PhonesCopy.naming(PhonesCopy.Help.opening(branch(port: record?.port ?? 0)), for: phone.kind), link: via
            )
        case .failed(let reason):
            // Its server stopped before the app opened: nothing to try again, so not live.
            guard reason != PhonesCopy.serverStopped else { return notLive() }
            let failure = PhonesCopy.Failure(reason)
            // The full sentence, and the tool's own line, in the tooltip.
            let help = [PhonesCopy.naming(reason, for: phone.kind), record?.detail].compactMap { $0 }.joined(separator: "\n")
            let detail = PhonesCopy.naming(failure.line, for: phone.kind)
            // Nothing Try Again can help: Run stays, as on a phone that is not live, since another project's app may
            // well be on the phone.
            guard failure.canRetry else {
                var row = notLive()
                row.mark = .dot(.problem, pulsing: false)
                row.detail = detail
                row.help = help
                return row
            }
            return Card.Row(
                id: phone.id, mark: .dot(.problem, pulsing: false), title: phone.name, detail: detail,
                // Only while its server still runs: on a server that has gone it could only fail again.
                buttons: record.flatMap { r in
                    servers.contains(where: { $0.port == r.port })
                        ? [Card.Button(title: "Try Again", action: .tryAgain(phoneID: phone.id, port: r.port))] : nil
                } ?? [],
                help: help, link: via
            )
        case .releaseCopy:
            // What to do is the tooltip's to say: build the debug build from the project, as you would ask Claude to.
            // Run stays, as on a phone that is not live: once a debug build is on it, or to run another project.
            var row = notLive()
            row.mark = .dot(.problem, pulsing: false)
            row.detail = PhonesCopy.releaseLine
            row.help = PhonesCopy.Help.releaseCopy
            return row
        case .off:
            return notLive()
        }
    }

    /// A live or stale phone's one button: Restart App on the project it is on, prominent while the phone is stale.
    func restartButton(_ phone: Phone, port: Int, code: String, flagged: Bool) -> PhonesCardModel.Button {
        PhonesCardModel.Button(
            title: PhonesCopy.restart, action: .show(phoneID: phone.id, port: port), prominent: flagged,
            help: PhonesCopy.Help.restart(on: phone.name, code: code)
        )
    }
}

extension PhonesCardModel {
    /// The card is Home's alone, and leaves out the page's line for a session with no server (and its Ask Claude to
    /// Start It): it never helped there, so it needs no record of what was asked.
    ///
    /// - Parameters:
    ///   - connects: the last Connect per phone id.
    ///   - dismissed: build keys dismissed on the card.
    ///   - sentTo: the last server each phone was sent to.
    init(
        snapshot: Snapshot, connects: [String: ConnectRecord], dismissed: Set<String>,
        now: Date, rules: PhonesRules, sentTo: [String: SentRecord] = [:], windowNames: [String: String] = [:],
        hidden: Set<String> = []
    ) {
        let reading = PhonesReading(
            snapshot: snapshot, connects: connects, dismissed: dismissed, now: now, rules: rules, sentTo: sentTo,
            windowNames: windowNames
        )
        // A hidden device is left out of the rows and the empty state; builds and servers still find it.
        let visible = snapshot.phones.filter { !hidden.contains($0.id) }
        let reachable = visible.filter { $0.link != .off }

        // The build: a failed one first, then a running one, then one that just finished; builds of one kind take
        // turns (`PhonesReading.headline`).
        var buildRow: Row?
        if let current = reading.headline {
            let parts = reading.build(current.session, current.build, rowID: "build")
            build = parts.line
            buildRow = parts.row
        }

        var rows = reachable.map { reading.phoneRow($0) }
        if let buildRow { rows.append(buildRow) }
        self.rows = rows
        // A device the Mac knows but can't reach is left out, and never named: asleep on the desk and in another
        // building look the same, so the next action is the general one.
        let empty = reachable.isEmpty ? PhonesCopy.empty(missing: snapshot.missingTools) : nil
        emptyTitle = empty?.title
        emptyMessage = empty?.message

        // The servers line, only when there is room under the rows, and only for servers there are: a session with
        // none is the page's to show.
        let roomForServers = rows.count + (reachable.isEmpty ? 1 : 0) < Self.maxRows
        if roomForServers, !reading.servers.isEmpty {
            // By name alone: a port says nothing on a card, and the pointer gives it. A server something is building
            // for leads, saying so, with working's pulsing dot.
            let building = reading.servers.filter { !reading.building(on: $0).isEmpty }
            // Started in its app's ios or android folder, with no phone live on it: said where, as on the page, rather
            // than ready to run.
            let misplaced = reading.servers.filter { server in
                reading.building(on: server).isEmpty && server.misplacedIn != nil
                    && PhonesPageModel.livePhones(on: server, in: snapshot).isEmpty
            }
            let ready = reading.servers.filter { reading.building(on: $0).isEmpty && !misplaced.contains($0) }
            let parts = building.map { "\(PhonesCopy.building(reading.building(on: $0))) for \(reading.branch(of: $0))" }
                + misplaced.compactMap { server in
                    server.misplacedIn.map { "\(reading.branch(of: server)) \(PhonesCopy.inNativeFolder($0.folder, of: $0.app))" }
                }
                + (ready.isEmpty ? [] : ["Ready to run: " + ready.map(reading.branch(of:)).joined(separator: " · ")])
            // Ready ones only, then each misplaced one's warning: none is listed as ready above its own.
            let runnable = reading.servers.filter { !misplaced.contains($0) }
            let warnings = misplaced.compactMap { server in
                server.misplacedIn.map { PhonesCopy.Help.inNativeFolder($0.folder, port: server.port, of: $0.app) }
            }
            self.servers = ServerLine(
                text: parts.joined(separator: " · "),
                tone: !building.isEmpty ? .working : !misplaced.isEmpty ? .problem : .live,
                help: ((runnable.isEmpty ? [] : [PhonesCopy.Help.ready(runnable.map { "\(reading.branch(of: $0)) on \($0.port)" })])
                    + warnings).joined(separator: "\n")
            )
        } else {
            self.servers = nil
        }
    }
}

/// Everything the page draws (its tab's page, about 652×184 and up to 872×281): every phone, every build, every app server
/// with its branch and its session. The columns scroll; nothing is cut for room.
struct PhonesPageModel: Sendable, Equatable {
    /// The phones live on `server`, for the page and the widget alike. A phone the server restarted under is on it but
    /// not live: its row asks for a restart of the app.
    static func livePhones(on server: AppServer, in snapshot: Snapshot) -> [Phone] {
        snapshot.phones.filter { $0.link != .off && $0.livePort == server.port && !$0.needsReload }
    }

    /// One dev server: the name its phones' rows call it by, its port and its branch, whether a phone is live on it
    /// (its tone; which one is the phone's row's to say), and the builds running for it, which it shows in its own row rather than on a line of their own.
    struct Server: Sendable, Equatable, Identifiable {
        var port: Int
        var title: String
        var detail: String
        var tone: PhonesCardModel.Tone
        /// Running builds for it, each "iOS for Månss iPhone · 0:19"; the first one's ring is the row's mark.
        var builds: [PhonesCardModel.BuildLine] = []
        /// What each of those builds is for, "Building for Månss iPhone".
        var building: [String] = []
        /// How long its first build has run, "1:32", at the end of its name's line.
        var elapsed: String?
        /// What the pointer says over it, when there is more to say than its lines.
        var help: String?
        var id: Int { port }
    }

    /// One build of one session: the line, and the row a failed build or an unreachable phone adds.
    struct Build: Sendable, Equatable, Identifiable {
        var line: PhonesCardModel.BuildLine
        var row: PhonesCardModel.Row?
        /// "<session>/<platform>": a session can have an iOS and an Android build at once.
        var id: String { "\(line.sessionID)/\(line.platform.rawValue)" }
    }

    /// The devices the Mac reaches now, each with where it stands and what it can run. One the Mac knows but can't
    /// reach is left out: asleep on the desk and in another building look the same, and neither can be acted on.
    var connected: [PhonesCardModel.Row]
    var builds: [Build]
    var servers: [Server]
    /// Shown while no device is connected: the next action, and what a device needs to be listed.
    var emptyTitle: String?
    var emptyMessage: String?
    /// What the Claude Code plugin would add, shown while no session file is there.
    var pluginNote: String?
    /// "2 devices", or `nil` with none.
    var phoneCount: String?
    /// "1 dev server", or `nil` with none.
    var serverCount: String?
    /// Nothing at all to list yet: the second column explains the module instead (`PhonesCopy.Guide`).
    var isFirstRun: Bool

    /// `hidden`: the ids of devices left out of the lists, the count and the empty state. `olderPluginFix`: what the
    /// note for a session with an older plugin asks for.
    init(
        snapshot: Snapshot, connects: [String: ConnectRecord], dismissed: Set<String>,
        now: Date, rules: PhonesRules, sentTo: [String: SentRecord] = [:], windowNames: [String: String] = [:],
        hidden: Set<String> = [], olderPluginFix: PhonesCopy.OlderPluginFix = .restart
    ) {
        let reading = PhonesReading(
            snapshot: snapshot, connects: connects, dismissed: dismissed, now: now, rules: rules, sentTo: sentTo,
            windowNames: windowNames
        )
        // In the order the tools list them.
        let visible = snapshot.phones.filter { !hidden.contains($0.id) && $0.link != .off }
        connected = visible.map { reading.phoneRow($0) }
        // A running build shows once, in the row of the server it builds for. A build with no server, one that
        // ended, one whose progress was lost or one with a warning to show keeps a line of its own.
        let all = reading.builds.map { pair in
            let s = pair.session, b = pair.build
            let parts = reading.build(s, b, rowID: "build-\(s.sessionID)-\(b.platform.rawValue)")
            let port = PhonesLogic.servingPort(for: s, servers: reading.servers) ?? b.port
            let inRow = b.status == .running && !b.isLost && parts.row == nil
                && reading.servers.contains { $0.port == port }
            return (build: Build(line: parts.line, row: parts.row), port: inRow ? port : nil,
                    running: b.status == .running ? port : nil)
        }
        builds = all.filter { $0.port == nil }.map(\.build)
        servers = reading.servers.map { server in
            // A phone the server restarted under is on it, but not live: its row asks for a restart of the app.
            let live = Self.livePhones(on: server, in: snapshot).map(\.name)
            // The same name its phones' rows use, and nothing of its branch beyond that.
            let title = reading.branch(of: server)
            // With no session to name it, the app in its folder.
            let project = reading.session(server.ownerSessionID) == nil ? server.projectName : nil
            // Which phone is live on it is the phone's row's to say ("Live from …"); its dot alone says that one is.
            let mine = all.filter { $0.port == server.port }.map(\.build.line)
            // A build says only whom it is for, and how long it has run beside the server's name: no phase, no
            // estimate. While it builds, the port joins the first build's line, "Building for Pixel 8, port 8083".
            var building = mine.map { $0.target.map { "Building for \($0)" } ?? "Building \($0.platform.label)" }
            if !building.isEmpty { building[0] += ", port \(server.port)" }
            // Started in its app's ios or android folder, where its code may not build: said where it is.
            let misplaced = server.misplacedIn.map { PhonesCopy.inNativeFolder($0.folder, of: $0.app) }
            let detail = ((building.isEmpty ? ["port \(server.port)"] : []) + [misplaced ?? project].compactMap(\.self))
                .joined(separator: " · ")
            // Working while any build for it runs, a lost one or one with a warning line too, which keep a line of
            // their own: the card says "Building …" for those, so the row must not say off or live.
            let isBuilding = all.contains { $0.running == server.port }
            // A phone live on it says its code built after all: live, not a problem.
            let tone: PhonesCardModel.Tone = isBuilding ? .working : !live.isEmpty ? .live : misplaced != nil ? .problem : .off
            return Server(port: server.port, title: title, detail: detail, tone: tone, builds: mine, building: building,
                          elapsed: mine.first?.elapsed,
                          help: server.misplacedIn.map { PhonesCopy.Help.inNativeFolder($0.folder, port: server.port, of: $0.app) })
        }
        let empty = visible.isEmpty ? PhonesCopy.empty(missing: snapshot.missingTools) : nil
        emptyTitle = empty?.title
        emptyMessage = empty?.message
        pluginNote = PhonesCopy.outOfStep(snapshot.otherPluginVersions, fix: olderPluginFix)
            ?? (snapshot.sessions.isEmpty ? PhonesCopy.pluginNote : nil)
        let phones = visible.count, servers = reading.servers.count
        phoneCount = phones == 0 ? nil : "\(phones) \(phones == 1 ? "device" : "devices")"
        serverCount = servers == 0 ? nil : "\(servers) dev \(servers == 1 ? "server" : "servers")"
        // A session out of step with Niche is something to act on, so the column says so rather than explain the module.
        isFirstRun = visible.isEmpty && reading.servers.isEmpty && builds.isEmpty && reading.appSessions.isEmpty
            && snapshot.otherPluginVersions.isEmpty
    }
}

// MARK: - Beside the notch

extension PhonesLogic {
    /// A build that was running in `old` is done in `new`: the moment a finish is felt, once.
    static func aBuildFinished(from old: [SessionFile], to new: [SessionFile]) -> Bool {
        let running = Set(old.flatMap { s in s.allBuilds.filter { $0.status == .running }.map { "\(s.sessionID)/\($0.platform)/\($0.startedAt)" } })
        return new.contains { s in
            s.allBuilds.contains { $0.status == .done && running.contains("\(s.sessionID)/\($0.platform)/\($0.startedAt)") }
        }
    }
}

enum PhonesActivity {
    static let id = "phones.build"

    /// A failed build asks for attention for ten minutes; a running one shows its progress; a finished one says so
    /// for half a minute. Two or more failed (else two or more running) take turns every `PhonesTurns.length`, under
    /// the same `id` so the wing morphs from one to the next. Dismissed builds and sessions that are not app folders
    /// show nothing.
    /// - Parameter liveOn: the phone a finished build is live on now, by name; `nil` while it is not (or not known).
    static func make(
        sessions: [SessionFile], dismissed: Set<String>, now: Date,
        liveOn: (SessionFile, SessionFile.Build) -> String? = { _, _ in nil }
    ) -> LiveActivity? {
        let builds = shown(sessions: sessions, dismissed: dismissed)
        let failed = failing(builds, now: now)
        if let current = PhonesTurns.current(failed, now: now)?.build {
            // The latest end and the latest expiry of those taking turns, so a turn never changes where the wing
            // ranks against other modules, nor ends it early.
            let ended = failed.map { $0.build.endedDate ?? $0.build.startedDate }.max() ?? now
            return LiveActivity(
                id: id, module: .phones, priority: .attention,
                leading: .symbol("exclamationmark.triangle.fill", tint: .warning),
                trailing: current.platform.glyph(tint: .warning),
                leadingText: "Build failed",
                expiresAt: ended.addingTimeInterval(PhonesTimers.failedActivity), updatedAt: ended,
                accessibilityLabel: "\(current.platform.label) build failed"
            )
        }
        let running = builds.filter { $0.build.status == .running }
        if let current = PhonesTurns.current(running, now: now)?.build {
            let elapsed = max(0, now.timeIntervalSince(current.startedDate))
            let estimate = (current.estimateMs ?? 0) / 1000
            let progress = PhonesTimers.progress(
                elapsed: elapsed, estimate: estimate, isGuess: current.estimateIsGuess, reported: current.progress
            )
            let latest = running.map(\.build.startedDate).max() ?? current.startedDate
            return LiveActivity(
                id: id, module: .phones, priority: .progress,
                // The platform as a mark at the wing's edge and the time beside it: a word would crowd the time out.
                leading: .progress(progress), trailing: current.platform.glyph(tint: .secondary),
                trailingText: PhonesCopy.clock(elapsed),
                updatedAt: latest,
                accessibilityLabel: "\(current.platform.label) build, \(Int((progress * 100).rounded())) percent"
            )
        }
        let done = builds.filter { $0.build.status == .done }.compactMap { pair in pair.build.endedDate.map { (pair, $0) } }
            .max { $0.1 < $1.1 }
        if let (pair, ended) = done, now.timeIntervalSince(ended) < PhonesTimers.doneActivity {
            let build = pair.build
            // Says where it ended: live on the phone, by its name; else installed (on its way, or not live); else
            // built only. The words carry it; the platform's mark stays at the wing's edge.
            let phone = build.outcome == .built ? nil : liveOn(pair.session, build)
            let words = build.outcome == .built ? "Built" : phone.map { "Live on \($0)" } ?? "Installed"
            return LiveActivity(
                id: id, module: .phones, priority: .passive,
                leading: .symbol("checkmark.circle.fill", tint: .success),
                trailing: build.platform.glyph(tint: .success),
                leadingText: words,
                expiresAt: ended.addingTimeInterval(PhonesTimers.doneActivity), updatedAt: ended,
                accessibilityLabel: "\(build.platform.label) build: \(words)",
                // The end of a build is waited for: it reaches the person over a fullscreen app too, for its half minute.
                showsOverFullscreen: true
            )
        }
        return nil
    }

    /// Seconds until the wing next changes by the clock alone: the next whole second of a running build's time,
    /// else the next turn while two or more failed builds take turns. `nil` when nothing in it moves with time.
    static func untilNextChange(sessions: [SessionFile], dismissed: Set<String>, now: Date) -> TimeInterval? {
        let builds = shown(sessions: sessions, dismissed: dismissed)
        let failed = failing(builds, now: now)
        if failed.isEmpty {
            let running = builds.filter { $0.build.status == .running }
            guard let current = PhonesTurns.current(running, now: now)?.build else { return nil }
            // A build's seconds count from its own start, a turn's from the clock's: with turns, whichever comes first.
            let elapsed = max(0, now.timeIntervalSince(current.startedDate))
            let second = 1 - elapsed.truncatingRemainder(dividingBy: 1)
            return running.count > 1 ? min(second, PhonesTurns.untilNext(after: now)) : second
        }
        return failed.count > 1 ? PhonesTurns.untilNext(after: now) : nil
    }

    /// How many builds take turns in the wing now: the failed ones still asking for attention, else the running
    /// ones.
    static func turns(sessions: [SessionFile], dismissed: Set<String>, now: Date) -> Int {
        let builds = shown(sessions: sessions, dismissed: dismissed)
        let failed = failing(builds, now: now)
        return failed.isEmpty ? builds.filter { $0.build.status == .running }.count : failed.count
    }

    private static func shown(sessions: [SessionFile], dismissed: Set<String>) -> [SessionBuild] {
        sessions.filter(\.isAppFolder).flatMap { $0.shownBuilds(dismissed: dismissed) }
    }

    /// Failed builds within their own ten minutes.
    private static func failing(_ builds: [SessionBuild], now: Date) -> [SessionBuild] {
        builds.filter { pair in
            pair.build.status == .failed && !pair.build.isStopped
                && now.timeIntervalSince(pair.build.endedDate ?? pair.build.startedDate) < PhonesTimers.failedActivity
        }
    }
}
