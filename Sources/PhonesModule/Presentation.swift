import Foundation
import NotchCore

// What the card and the wing show, worked out from one reading. Pure: the view only draws `PhonesCardModel`.

/// A Start one sent for a session: the port it went to, and when.
struct StartRecord: Sendable, Equatable {
    /// `nil` when no port could be picked.
    var port: Int?
    var at: Date
    /// Where the server's output goes, kept for the card's help text when it does not start.
    var log: String?
    /// Why it could not be started, in the card's words, when that was known at once.
    var error: String?
    /// Something listens on `port` but has not answered yet (Metro bundles before its first answer).
    var isListening = false
}

/// The server a Connect sent a phone to, and when it got there.
struct SentRecord: Sendable, Equatable {
    var port: Int
    var at: Date
}

/// A Reload on All Devices sent to one app server, and how it went.
struct ReloadRecord: Sendable, Equatable {
    enum Outcome: Sendable, Equatable {
        case sending
        /// The server answered: it has told its apps to reload (whether each did cannot be told).
        case sent
        /// The server did not answer.
        case failed
    }

    /// When it was pressed; once answered, when the answer came.
    var at: Date
    var outcome: Outcome
}

/// The module's timers, in seconds.
enum PhonesTimers {
    /// How long a sent reload says so on its button, or a reload not taken says so on its line.
    static let reloadNote: TimeInterval = 4
    /// A Connect that has not reached its server by then has failed (`PhonesLogic.state` keeps the same wait).
    static let connect: TimeInterval = 30
    /// A failed Connect says so this long, then the row goes back to where the phone stands.
    static let failedConnect: TimeInterval = 120
    /// A server started from the card that does not answer by then did not start.
    static let start: TimeInterval = 60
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

    /// The card's line while it can reach no phone: the next action, or, when the Mac knows phones it can't reach
    /// now (which the card leaves out), that they are there. The action first, so a long name is what gets cut.
    static func noneReachable(known phones: [Phone], missing: Set<PhoneTool> = []) -> String {
        switch phones.count {
        case 0: empty(missing: missing).title
        case 1: "Unlock or plug in \(phones[0].name)"
        default: "No device in reach · unlock one, or plug it in"
        }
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
        static func switchMenu(on phone: String) -> String {
            "Restarts the app on \(phone) with another Claude Code window's code."
        }
        static func restart(on phone: String) -> String {
            "Quits and reopens the app on \(phone), for when a reload isn't enough. Unlock it first."
        }
        static func live(_ code: String, phone: String, via: String) -> String {
            "The app on \(phone) runs the code from \(code) and shows changes as they are saved. Connected by \(via)."
        }
        /// Live, but not from the project it was last built from or sent to: the orange dot.
        static func liveElsewhere(_ code: String, phone: String, via: String) -> String {
            "The app on \(phone) shows changes from \(code), not from the project it was last built from or sent to. Connected by \(via)."
        }
        static func notLive(phone: String, via: String) -> String {
            "\(phone) is connected to the Mac by \(via), but its app follows no project now. Run opens it on one."
        }
        static let noServer = "A phone runs code from a React Native project's dev server (Metro). Start one in the project, and it shows here to run."
        static let unreachable = "The Mac knows this device but can't reach it. Unlock it, then plug it in or join the Mac's Wi‑Fi. An iPhone or iPad may ask to trust this Mac."
        static let approval = "Android asks once for each Mac whether to allow USB debugging. With no prompt on its screen, unplug it and plug it in again."
        static let releaseCopy = "A release build has live changes turned off. A debug build, installed from the project, shows them."
        static func ready(_ servers: [String]) -> String {
            "Projects with a dev server running, by Claude Code window and port: \(servers.joined(separator: ", ")). Any phone can run any of them."
        }
        static func start(_ code: String) -> String {
            "Starts Metro, React Native's dev server, in the project of \(code), so a phone can run its code."
        }
        /// Stale: the server restarted under the app.
        static func stale(_ code: String, phone: String, via: String) -> String {
            "The dev server for \(code) restarted while the app on \(phone) stayed open, so saved changes no longer reach it. Reload, or restart the app, to see them again. Connected by \(via)."
        }
    }

    /// A phone whose server restarted under its app: what it runs, and the way back to live changes.
    static func stale(_ code: String) -> String { "Running \(code) · reload to see changes" }
    /// A phone row's button that reloads its project on every device.
    static let reload = "Reload"
    /// The project's button that reloads every device on its dev server.
    static let reloadAll = "Reload on All Devices"
    /// The same button for a moment after the dev server took it.
    static let reloadSent = "Reload Sent"
    /// A project's line for a moment after its dev server did not answer a reload.
    static let reloadNotSent = "The reload didn't reach the dev server"
    /// What a reload does, apart from a restart: under it in the More menu, and its help on the tab.
    static let reloadSubtitle = "Keeps the app open. For when saved changes stop showing."
    /// Quits and relaunches the app on one phone, on the project it is on.
    static let restart = "Restart App"
    /// What a restart does, apart from a reload: under it in the More menu.
    static let restartSubtitle = "Quits and reopens it on this phone. Unlock it first."
    /// The menu of the other projects a live phone can restart with.
    static let switchTo = "Switch To"
    /// The header over the other projects, in the More menu and in Switch To.
    static let restartWith = "Restart With Another Project"
    /// The widget's menu for a live phone's Reload on All Devices, Restart App and the other projects.
    static let more = "More"

    /// The words written for "the phone" said of the device they are about: a tablet is no phone. Said as "tablet",
    /// so the same words serve an Android tablet once one can be told apart. Phones, and devices not known, stay
    /// "the phone".
    static func naming(_ text: String, for kind: PhoneKind?) -> String {
        guard kind == .iPad else { return text }
        return text
            .replacingOccurrences(of: "The phone", with: "The tablet")
            .replacingOccurrences(of: "the phone", with: "the tablet")
            .replacingOccurrences(of: "this phone", with: "this tablet")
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
        case .unknown: "The build stopped with an error."
        }
    }

    /// A build's target that the Mac cannot reach.
    static func cantReach(_ target: String) -> String {
        "\(target) can't be reached from the Mac. Unlock it and join the Mac's Wi‑Fi."
    }

    static let noMacName = "The Mac's network name isn't known yet. Wait a moment, then try again."
    static let noAdb = "Android's adb wasn't found. Install the Android platform tools, then try again."
    static let unknownApp = "Which app is this project's isn't known yet. Build it to the phone once."
    /// A Connect to a server whose folder holds no React Native app and no session: which app it serves can't be told.
    static let unknownServer = "This dev server's folder has no React Native app, so which app to open isn't known."
    static let releaseCopy = "Has a release build of the app, which can't show live changes."
    /// A phone the Mac knows but can't reach now (the page lists it; the card leaves it out).
    static let unreachable = "Out of reach · unlock it, or plug it in"
    /// An Android phone that has not yet allowed this Mac to debug it.
    static let approval = "Tap Allow on the phone's USB debugging prompt"
    /// A phone in reach whose app follows no project, with one to run beside it.
    static let notLive = "Not showing live changes"
    /// A phone in reach with no project to run.
    static let nothingToRun = "No dev server running yet"
    /// The page's servers column with nothing in it: the next action.
    static let noServer = "No dev server running. Start Metro in a React Native project, or ask Claude Code to run the app."
    /// Shown while no Claude Code session reports through the plugin: what the plugin adds.
    static let pluginNote = "With the build-watch plugin for Claude Code, each build shows its progress here and a dev server can be started from this page."

    /// Why Start one could not start a server, after "didn't start · ".
    enum StartError {
        static let folder = "its folder can't be opened"
        static let ports = "the ports in use couldn't be read"
        static let noPort = "no free port from 8081 to 8099"
        static let noNpx = "npx wasn't found"
        static let failed = "the command failed"
        /// Nothing listens after the minute: the reason is in the server's output.
        static let seeLog = "see its log"
    }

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
    /// Ask the session that owns `port` to put the debug build back on the phone.
    case debugBack(phoneID: String, port: Int)
    /// Ask the session to fix its failed build on `platform` (`nil`: its most recent one).
    case askFix(sessionID: String, platform: SessionFile.Build.Platform?)
    /// Dismiss the session's build on `platform` (`nil`: its most recent one).
    case dismissBuild(sessionID: String, platform: SessionFile.Build.Platform?)
    case startServer(sessionID: String)
    /// Reload every app on the server on `port` (`POST /reload`).
    case reload(port: Int)
}

/// Everything the card draws, in the order and amount it fits (about 430×184).
struct PhonesCardModel: Sendable, Equatable {
    enum Tone: Sendable, Equatable { case live, other, working, problem, off }

    struct Button: Sendable, Equatable, Identifiable {
        var title: String
        var action: CardAction
        var prominent = false
        /// What the pointer says over it: what pressing it does, in a sentence.
        var help: String?
        /// An SF Symbol before the title, for a confirmation.
        var symbol: String?
        var id: CardAction { action }
    }

    /// The build in the header: a ring while it runs, a mark when it ended.
    struct BuildLine: Sendable, Equatable {
        enum State: Sendable, Equatable { case running(progress: Double?), failed, done }
        var sessionID: String
        var platform: SessionFile.Build.Platform
        var state: State
        var text: String
        var canDismiss: Bool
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
        /// Restarts the app on the phone, on the server it is live on: "Restart App" on the page, in `more` on a card.
        /// A dropped Fast Refresh connection never comes back by itself, and the server cannot tell.
        var restart: Button?
        /// How the Mac reaches the phone ("cable", "Wi‑Fi"), beside its name on the page; `nil` for one out of reach.
        var link: String?
        /// The other projects the phone can run (each choice's title), as one menu however many there are: under
        /// "Switch To" for a live phone, under "Run" for a phone on none with two or more to choose from.
        var choices: [Button] = []
        /// The menu's title while there are `choices`.
        var menuTitle: String?
        /// A section header over the menu's choices: "Restart With Another Project" over Switch To, none over Run.
        var menuHeader: String?
        var menuHelp: String?
        /// The card's More menu, for a live or stale phone: what the page shows as buttons and Switch To, in one icon.
        var more: More?
    }

    /// A live or stale phone's actions on a card: Reload on All Devices and Restart App, each with what sets it apart
    /// from the other as its `help`, then the other projects it can restart with, a section only when there are any.
    struct More: Sendable, Equatable {
        var reload: Button
        var restart: Button
        var others: [Button]

        init(phoneID: String, port: Int, others: [Button]) {
            reload = Button(title: PhonesCopy.reloadAll, action: .reload(port: port), help: PhonesCopy.reloadSubtitle)
            restart = Button(title: PhonesCopy.restart, action: .show(phoneID: phoneID, port: port), help: PhonesCopy.restartSubtitle)
            self.others = others
        }
    }

    struct ServerLine: Sendable, Equatable {
        var text: String
        var tone: Tone
        var button: Button?
        /// More than the line shows (a log's path), for the pointer and VoiceOver.
        var help: String?
    }

    var build: BuildLine?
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
    let starts: [String: StartRecord]
    let now: Date
    let rules: PhonesRules
    let sentTo: [String: SentRecord]
    /// Each Claude Code window's name by session id, as the Claude sessions card shows it.
    let windowNames: [String: String]
    /// The last Reload on All Devices per port.
    let reloads: [Int: ReloadRecord]
    /// The sessions shown: app folders only.
    let appSessions: [SessionFile]
    /// By port.
    let servers: [AppServer]
    /// The builds worth showing, every build of every session, the most pressing first: failed, running, then
    /// finished in the last two minutes; the latest of each. Dismissed builds are left out.
    let builds: [SessionBuild]

    init(
        snapshot: Snapshot, connects: [String: ConnectRecord], starts: [String: StartRecord], dismissed: Set<String>,
        now: Date, rules: PhonesRules, sentTo: [String: SentRecord], windowNames: [String: String] = [:],
        reloads: [Int: ReloadRecord] = [:]
    ) {
        self.snapshot = snapshot; self.connects = connects; self.starts = starts; self.now = now; self.rules = rules
        self.sentTo = sentTo; self.windowNames = windowNames; self.reloads = reloads
        appSessions = snapshot.sessions.filter(\.isAppFolder)
        servers = snapshot.servers.sorted { $0.port < $1.port }
        let shown = appSessions.flatMap { $0.shownBuilds(dismissed: dismissed) }.filter { pair in
            let b = pair.build
            return b.status != .done || now.timeIntervalSince(b.endedDate ?? b.startedDate) <= PhonesTimers.doneRow
        }
        func rank(_ b: SessionFile.Build) -> Int {
            switch b.status { case .failed: 0; case .running: 1; case .done: 2 }
        }
        builds = shown.sorted { a, b in
            rank(a.build) != rank(b.build) ? rank(a.build) < rank(b.build) : a.build.startedAt > b.build.startedAt
        }
    }

    /// The build the card's header shows: two or more failed take turns, else the one failed; with none failed,
    /// two or more running take turns; else the most pressing one. In step with the wing (`PhonesTurns`).
    var headline: SessionBuild? {
        let failed = builds.filter { $0.build.status == .failed }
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

    func branch(port: Int) -> String {
        servers.first { $0.port == port }.map(branch(of:)) ?? "port \(port)"
    }

    /// The project's Reload on All Devices, while any app is on its server: prominent while a phone on it needs a
    /// reload, or came back to it on its own (a hint the row never shows); "Reload Sent" for a moment once the server
    /// took it.
    func reloadButton(for server: AppServer) -> PhonesCardModel.Button? {
        let onIt = snapshot.phones.filter { $0.link != .off && $0.livePort == server.port }
        guard server.apps > 0 || !onIt.isEmpty else { return nil }
        let action = CardAction.reload(port: server.port)
        if let record = reloads[server.port], record.outcome == .sent, now.timeIntervalSince(record.at) < PhonesTimers.reloadNote {
            return PhonesCardModel.Button(title: PhonesCopy.reloadSent, action: action, symbol: "checkmark")
        }
        return PhonesCardModel.Button(
            title: PhonesCopy.reloadAll, action: action, prominent: onIt.contains { $0.needsReload || $0.cameBack },
            help: PhonesCopy.reloadSubtitle
        )
    }

    /// Whether the server on `port` just did not answer a reload.
    func reloadFailed(port: Int) -> Bool {
        guard let record = reloads[port], record.outcome == .failed else { return false }
        return now.timeIntervalSince(record.at) < PhonesTimers.reloadNote
    }

    /// A session file speaks for the server on `port`: only then can a request (the debug build back) reach a session.
    func hasSession(port: Int) -> Bool {
        servers.first { $0.port == port }.flatMap { PhonesLogic.project(of: $0, sessions: snapshot.sessions) } != nil
    }

    /// The header line for one session's build, and a row when it failed or its phone can't be reached.
    /// - Parameter rowID: the row's id (one build on the card, one per build on the page).
    func build(_ s: SessionFile, _ b: SessionFile.Build, rowID: String) -> (line: PhonesCardModel.BuildLine, row: PhonesCardModel.Row?) {
        typealias Card = PhonesCardModel
        let elapsed = (b.endedDate ?? now).timeIntervalSince(b.startedDate)
        let target = rules.buildTarget(b.platform, b.target, snapshot.phones)
        let named = (b.target?.isEmpty == false ? b.target : nil) ?? target?.name
        let cantReach = (b.target?.isEmpty == false) && (target == nil || target?.link == .off)
        switch b.status {
        case .running where b.isLost:
            return (Card.BuildLine(
                sessionID: s.sessionID, platform: b.platform, state: .running(progress: nil),
                text: "\(b.platform.label) · building · \(PhonesCopy.clock(elapsed))", canDismiss: true
            ), nil)
        case .running:
            let estimate = (b.estimateMs ?? 0) / 1000
            let progress = estimate > 0 ? min(0.95, elapsed / estimate) : nil
            // Past the estimate, only the time it has taken.
            let timing = estimate <= 0 || elapsed > estimate ? PhonesCopy.clock(elapsed)
                : "\(PhonesCopy.clock(elapsed)) of \(PhonesCopy.clock(estimate))"
            let phase = b.phase.map { " · \($0)" } ?? ""
            let line = Card.BuildLine(
                sessionID: s.sessionID, platform: b.platform, state: .running(progress: progress),
                text: "\(b.platform.label)\(phase) · \(timing)", canDismiss: elapsed > estimate
            )
            guard cantReach, let name = b.target else { return (line, nil) }
            return (line, Card.Row(
                id: rowID, mark: .symbol("exclamationmark.triangle.fill", .problem), title: "Building for \(name)",
                detail: PhonesCopy.cantReach(name), buttons: [], dismiss: nil
            ))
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
            let isLive = target?.livePort != nil && target?.livePort == myPort
            let settling = now.timeIntervalSince(b.endedDate ?? now) < PhonesTimers.reconnectGrace
            let note = target == nil || isLive ? "" : settling ? " · waiting for the app" : " · not live yet"
            return (Card.BuildLine(
                sessionID: s.sessionID, platform: b.platform, state: .done,
                text: "Installed on \(named ?? b.platform.label) in \(PhonesCopy.clock(elapsed))\(note)", canDismiss: true
            ), nil)
        }
    }

    /// The server a phone's row is held against: where it was last put, by a Connect or by a build from a session,
    /// whichever came later and still runs. Live anywhere else is the other branch; with neither, live is live.
    func homePort(_ phone: Phone) -> Int? {
        var put = appSessions.flatMap { s in s.allBuilds.map { (s, $0) } }.compactMap { s, b -> (Date, Int)? in
            guard rules.buildTarget(b.platform, b.target, snapshot.phones)?.id == phone.id,
                  let port = PhonesLogic.servingPort(for: s, servers: servers) ?? b.port else { return nil }
            return (b.startedDate, port)
        }
        if let sent = sentTo[phone.id] { put.append((sent.at, sent.port)) }
        return put.filter { at in servers.contains { $0.port == at.1 } }.max { $0.0 < $1.0 }?.1
    }

    /// One phone's row: the project it runs live, an opening under way or failed, a release build, or nothing; and
    /// a Run button for the one other project, or a menu for two or more. A phone the Mac can't reach, or one that
    /// has not allowed it yet, has no buttons.
    func phoneRow(_ phone: Phone) -> PhonesCardModel.Row {
        typealias Card = PhonesCardModel
        guard phone.link != .off else {
            return Card.Row(
                id: phone.id, mark: .dot(.off, pulsing: false), title: phone.name, detail: PhonesCopy.unreachable, buttons: [],
                help: PhonesCopy.Help.unreachable
            )
        }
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
        let choices = others.map { Card.Button(title: branch(of: $0), action: .show(phoneID: phone.id, port: $0.port)) }
        switch state {
        case .live, .other:
            let port = phone.livePort ?? record?.port ?? 0
            let code = branch(port: port)
            // Came back on its own: the row stays as it is, and only Reload stands out beside it.
            let hint = phone.cameBack && port != 0
                ? [Card.Button(title: PhonesCopy.reload, action: .reload(port: port), prominent: true, help: PhonesCopy.reloadSubtitle)]
                : []
            return Card.Row(
                id: phone.id, mark: .dot(state == .live ? .live : .other, pulsing: false), title: phone.name,
                detail: "Live from \(code)", buttons: hint,
                help: state == .live ? PhonesCopy.Help.live(code, phone: phone.name, via: via)
                    : PhonesCopy.Help.liveElsewhere(code, phone: phone.name, via: via),
                restart: port == 0 ? nil : Card.Button(
                    title: PhonesCopy.restart, action: .show(phoneID: phone.id, port: port), help: PhonesCopy.Help.restart(on: phone.name)
                ),
                link: via, choices: choices, menuTitle: choices.isEmpty ? nil : PhonesCopy.switchTo,
                menuHeader: PhonesCopy.restartWith, menuHelp: PhonesCopy.Help.switchMenu(on: phone.name),
                more: port == 0 ? nil : Card.More(phoneID: phone.id, port: port, others: choices)
            )
        case .stale:
            // Attached again, but Fast Refresh is gone: Reload (every device on the project) or Restart App (this one).
            let port = phone.livePort ?? 0
            let code = branch(port: port)
            return Card.Row(
                id: phone.id, mark: .dot(.problem, pulsing: false), title: phone.name, detail: PhonesCopy.stale(code),
                buttons: [Card.Button(title: PhonesCopy.reload, action: .reload(port: port), prominent: true, help: PhonesCopy.reloadSubtitle)],
                help: PhonesCopy.Help.stale(code, phone: phone.name, via: via),
                restart: Card.Button(title: PhonesCopy.restart, action: .show(phoneID: phone.id, port: port), help: PhonesCopy.Help.restart(on: phone.name)),
                link: via, choices: choices, menuTitle: choices.isEmpty ? nil : PhonesCopy.switchTo,
                menuHeader: PhonesCopy.restartWith, menuHelp: PhonesCopy.Help.switchMenu(on: phone.name),
                more: Card.More(phoneID: phone.id, port: port, others: choices)
            )
        case .connecting:
            return Card.Row(
                id: phone.id, mark: .dot(.working, pulsing: true), title: phone.name,
                detail: "Opening the app with \(branch(port: record?.port ?? 0))…", buttons: [], link: via
            )
        case .failed(let reason):
            return Card.Row(
                id: phone.id, mark: .dot(.problem, pulsing: false), title: phone.name,
                detail: PhonesCopy.naming(reason, for: phone.kind),
                buttons: record.map { [Card.Button(title: "Try Again", action: .tryAgain(phoneID: phone.id, port: $0.port))] } ?? [],
                link: via
            )
        case .releaseCopy:
            // Only a session's plugin can put the debug build back: without one, the row says so and offers nothing.
            let back = record.flatMap { r in
                hasSession(port: r.port) ? [Card.Button(title: "Put the Debug Build Back", action: .debugBack(phoneID: phone.id, port: r.port))] : nil
            }
            return Card.Row(
                id: phone.id, mark: .dot(.problem, pulsing: false), title: phone.name, detail: PhonesCopy.releaseCopy,
                buttons: back ?? [], help: PhonesCopy.Help.releaseCopy, link: via
            )
        case .off:
            guard !servers.isEmpty else {
                return Card.Row(
                    id: phone.id, mark: .dot(.off, pulsing: false), title: phone.name, detail: PhonesCopy.nothingToRun,
                    buttons: [], help: PhonesCopy.Help.noServer, link: via
                )
            }
            // One Run button for the one project, a Run menu for more.
            let run = others.count == 1 ? choices.map {
                Card.Button(title: "Run \($0.title)", action: $0.action, help: PhonesCopy.Help.run($0.title, on: phone.name))
            } : []
            let menu = others.count > 1
            return Card.Row(
                id: phone.id, mark: .dot(.off, pulsing: false), title: phone.name, detail: PhonesCopy.notLive, buttons: run,
                help: PhonesCopy.Help.notLive(phone: phone.name, via: via), link: via, choices: menu ? choices : [],
                menuTitle: menu ? "Run" : nil, menuHelp: PhonesCopy.Help.runMenu(on: phone.name)
            )
        }
    }

    /// The app-folder sessions that no server serves: a folder a server already runs in, or one under it, shares
    /// that server.
    var unserved: [SessionFile] { appSessions.filter { s in !servers.contains { PhonesLogic.serves($0, s) } } }

    /// The line for a session with no server: Start one, starting, or why it didn't start.
    func startLine(_ s: SessionFile) -> PhonesCardModel.ServerLine {
        typealias Card = PhonesCardModel
        let name = windowNames[s.sessionID].flatMap { $0.isEmpty ? nil : $0 } ?? rules.shortBranch(s.branch)
        let tryAgain = Card.Button(title: "Try Again", action: .startServer(sessionID: s.sessionID))
        if let start = starts[s.sessionID], let error = start.error {
            return Card.ServerLine(text: "The dev server for \(name) didn't start · \(error)", tone: .problem, button: tryAgain)
        } else if let start = starts[s.sessionID], start.isListening || now.timeIntervalSince(start.at) < PhonesTimers.start {
            return Card.ServerLine(
                text: "Starting a dev server for \(name) · \(PhonesCopy.clock(now.timeIntervalSince(start.at)))", tone: .working
            )
        } else if let start = starts[s.sessionID] {
            return Card.ServerLine(
                text: "The dev server for \(name) didn't start · \(PhonesCopy.StartError.seeLog)", tone: .problem,
                button: tryAgain, help: start.log.map { "Its output: \($0)" }
            )
        }
        return Card.ServerLine(
            text: "No dev server for \(name)", tone: .other,
            button: Card.Button(title: "Start One", action: .startServer(sessionID: s.sessionID), help: PhonesCopy.Help.start(name))
        )
    }
}

extension PhonesCardModel {
    /// - Parameters:
    ///   - connects: the last Connect per phone id.
    ///   - starts: the last Start one per session id.
    ///   - dismissed: build keys dismissed on the card.
    ///   - sentTo: the last server each phone was sent to.
    init(
        snapshot: Snapshot, connects: [String: ConnectRecord], starts: [String: StartRecord], dismissed: Set<String>,
        now: Date, rules: PhonesRules, sentTo: [String: SentRecord] = [:], windowNames: [String: String] = [:],
        reloads: [Int: ReloadRecord] = [:]
    ) {
        let reading = PhonesReading(
            snapshot: snapshot, connects: connects, starts: starts, dismissed: dismissed, now: now, rules: rules, sentTo: sentTo,
            windowNames: windowNames, reloads: reloads
        )
        let reachable = snapshot.phones.filter { $0.link != .off }

        // The build: a failed one first, then a running one, then one that just finished; builds of one kind take
        // turns (`PhonesReading.headline`).
        var buildRow: Row?
        if let current = reading.headline {
            let parts = reading.build(current.session, current.build, rowID: "build")
            build = parts.line
            buildRow = parts.row
        }

        let phoneRoom = Self.maxRows - (buildRow == nil ? 0 : 1)
        var rows = reachable.prefix(phoneRoom).map { reading.phoneRow($0) }
        if let buildRow { rows.append(buildRow) }
        self.rows = rows
        emptyTitle = reachable.isEmpty ? PhonesCopy.noneReachable(known: snapshot.phones, missing: snapshot.missingTools) : nil
        emptyMessage = snapshot.phones.isEmpty ? PhonesCopy.empty(missing: snapshot.missingTools).message : nil

        // The servers line, only when there is room under the rows.
        let roomForServers = rows.count + (reachable.isEmpty ? 1 : 0) < Self.maxRows
        if !roomForServers {
            self.servers = nil
        } else if let s = reading.unserved.first {
            self.servers = reading.startLine(s)
        } else if !reading.servers.isEmpty {
            // By name alone: a port says nothing on a card, and the pointer gives it.
            let list = reading.servers.map(reading.branch(of:)).joined(separator: " · ")
            // With one project the line is that project's, and carries its Reload on All Devices; with more, each
            // has its own line on the tab.
            let lone = reading.servers.count == 1 ? reading.servers.first : nil
            let failed = lone.map { reading.reloadFailed(port: $0.port) } ?? false
            self.servers = ServerLine(
                text: failed ? PhonesCopy.reloadNotSent : "Ready to run: \(list)", tone: failed ? .problem : .live,
                button: lone.flatMap(reading.reloadButton(for:)),
                help: PhonesCopy.Help.ready(reading.servers.map { "\(reading.branch(of: $0)) on \($0.port)" })
            )
        } else {
            self.servers = nil
        }
    }
}

/// Everything the page draws (`PanelLayout.pageSize`, about 652×184): every phone, every build, every app server
/// with its branch and its session, and Start one for each session without one. The columns scroll; nothing is cut
/// for room.
struct PhonesPageModel: Sendable, Equatable {
    /// One dev server: the name its phones' rows call it by, who is live on it, its branch and its port.
    struct Server: Sendable, Equatable, Identifiable {
        var port: Int
        var title: String
        var detail: String
        var tone: PhonesCardModel.Tone
        /// Reload on All Devices, while any app is on it.
        var reload: PhonesCardModel.Button?
        var id: Int { port }
    }

    /// One build of one session: the line, and the row a failed build or an unreachable phone adds.
    struct Build: Sendable, Equatable, Identifiable {
        var line: PhonesCardModel.BuildLine
        var row: PhonesCardModel.Row?
        /// "<session>/<platform>": a session can have an iOS and an Android build at once.
        var id: String { "\(line.sessionID)/\(line.platform.rawValue)" }
    }

    var phones: [PhonesCardModel.Row]
    var builds: [Build]
    var servers: [Server]
    /// Sessions with no app server: Start one, starting, or why not.
    var starts: [PhonesCardModel.ServerLine]
    /// Shown when no phone is known at all, with what a phone gets once it is there.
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

    init(
        snapshot: Snapshot, connects: [String: ConnectRecord], starts: [String: StartRecord], dismissed: Set<String>,
        now: Date, rules: PhonesRules, sentTo: [String: SentRecord] = [:], windowNames: [String: String] = [:],
        reloads: [Int: ReloadRecord] = [:]
    ) {
        let reading = PhonesReading(
            snapshot: snapshot, connects: connects, starts: starts, dismissed: dismissed, now: now, rules: rules, sentTo: sentTo,
            windowNames: windowNames, reloads: reloads
        )
        // Reachable phones first, each group in the order the tools list them.
        let ordered = snapshot.phones.filter { $0.link != .off } + snapshot.phones.filter { $0.link == .off }
        phones = ordered.map { reading.phoneRow($0) }
        builds = reading.builds.map { pair in
            let s = pair.session, b = pair.build
            let parts = reading.build(s, b, rowID: "build-\(s.sessionID)-\(b.platform.rawValue)")
            return Build(line: parts.line, row: parts.row)
        }
        servers = reading.servers.map { server in
            // A phone the server restarted under is on it, but not live: its row asks for a reload.
            let live = snapshot.phones.filter { $0.link != .off && $0.livePort == server.port && !$0.needsReload }.map(\.name)
            // The same name its phones' rows use; the branch after it only when that says more.
            let title = reading.branch(of: server)
            let branch = server.branch.flatMap { $0 == title ? nil : $0 }
            // With no session to name it, the app in its folder.
            let project = reading.session(server.ownerSessionID) == nil ? server.projectName : nil
            let liveText = live.isEmpty ? "On no phone yet" : "Live on " + live.joined(separator: ", ")
            let failed = reading.reloadFailed(port: server.port)
            return Server(
                port: server.port, title: title,
                detail: failed ? PhonesCopy.reloadNotSent
                    : ([liveText, branch, project].compactMap(\.self) + ["port \(server.port)"]).joined(separator: " · "),
                tone: failed ? .problem : live.isEmpty ? .off : .live, reload: reading.reloadButton(for: server)
            )
        }
        self.starts = reading.unserved.map(reading.startLine)
        let empty = snapshot.phones.isEmpty ? PhonesCopy.empty(missing: snapshot.missingTools) : nil
        emptyTitle = empty?.title
        emptyMessage = empty?.message
        pluginNote = snapshot.sessions.isEmpty ? PhonesCopy.pluginNote : nil
        let phones = snapshot.phones.count, servers = reading.servers.count
        phoneCount = phones == 0 ? nil : "\(phones) \(phones == 1 ? "device" : "devices")"
        serverCount = servers == 0 ? nil : "\(servers) dev \(servers == 1 ? "server" : "servers")"
        isFirstRun = snapshot.phones.isEmpty && reading.servers.isEmpty && builds.isEmpty && self.starts.isEmpty
    }
}

// MARK: - Beside the notch

enum PhonesActivity {
    static let id = "phones.build"

    /// A failed build asks for attention for ten minutes; a running one shows its progress; a finished one says so
    /// for half a minute. Two or more failed (else two or more running) take turns every `PhonesTurns.length`, under
    /// the same `id` so the wing morphs from one to the next. Dismissed builds and sessions that are not app folders
    /// show nothing.
    static func make(sessions: [SessionFile], dismissed: Set<String>, now: Date) -> LiveActivity? {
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
            let progress = estimate > 0 ? min(0.95, elapsed / estimate) : 0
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
        let done = builds.map(\.build).filter { $0.status == .done }.compactMap { b in b.endedDate.map { (b, $0) } }
            .max { $0.1 < $1.1 }
        if let (build, ended) = done, now.timeIntervalSince(ended) < PhonesTimers.doneActivity {
            return LiveActivity(
                id: id, module: .phones, priority: .passive,
                leading: .symbol("checkmark.circle.fill", tint: .success),
                trailing: build.platform.glyph(tint: .success),
                expiresAt: ended.addingTimeInterval(PhonesTimers.doneActivity), updatedAt: ended,
                accessibilityLabel: "\(build.platform.label) build installed"
            )
        }
        return nil
    }

    /// How many builds take turns in the wing now: the failed ones still asking for attention, else the running
    /// ones. The module ticks on each turn only while this is two or more.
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
            pair.build.status == .failed
                && now.timeIntervalSince(pair.build.endedDate ?? pair.build.startedDate) < PhonesTimers.failedActivity
        }
    }
}
