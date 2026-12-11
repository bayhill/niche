import Foundation

// Plain values shared by the readers (devicectl, adb, lsof, Metro), the matcher and the card. No logic here.

/// What kind of phone or tablet.
public enum PhoneKind: String, Sendable, Equatable, Codable, CaseIterable {
    case iPhone
    case iPad
    case android = "Android"
}

/// How the Mac reaches a phone.
public enum PhoneLink: String, Sendable, Equatable, Codable, CaseIterable {
    /// A USB cable.
    case cable
    /// The same Wi‑Fi as the Mac.
    case wifi
    /// Known to the Mac but not reachable now.
    case off
}

/// One real phone or tablet the Mac knows. Simulators and emulators are never listed.
public struct Phone: Sendable, Equatable, Identifiable {
    /// The name the Mac shows ("Åsa's iPhone"), or an Android model with underscores as spaces ("SM S911B").
    public var name: String
    public var kind: PhoneKind
    /// An iPhone or iPad's UDID, for devicectl; an Android device's adb serial. Always known: phones are listed only
    /// from devicectl and adb, which both give one (the plugin's `udid: string | null` is never null in practice).
    public var id: String
    public var link: PhoneLink
    /// The port of the app server its app is live on, when it is.
    public var livePort: Int?
    /// An Android device adb lists as unauthorized: attached, and asking on its own screen whether to allow this Mac
    /// to debug it. Nothing can be sent to it until that is allowed.
    public var needsApproval: Bool
    /// The server on `livePort` restarted while the app stayed open: it is attached again, but saved changes no
    /// longer reach it until it reloads.
    public var needsReload: Bool
    /// A hint, never shown as a state: its app left `livePort`'s list and came back without Niche restarting it, so
    /// Fast Refresh may be gone. Only makes Restart App stand out.
    public var cameBack: Bool
    /// While `needsReload` holds: the branch the app loaded its code from, which may not be the server's now.
    public var loadedBranch: String?
    /// When the app arrived on `livePort` (its stay there began), where the readings saw it.
    public var liveSince: Date?
    /// An iPhone's or iPad's model code ("iPhone15,4"), for its picture; `nil` for Android.
    public var modelCode: String?
    /// An Android device that says it is a tablet, for its picture. An iPad is one by its kind.
    public var isAndroidTablet = false

    /// Live on `port` with an app that arrived there at `date` or later: the app a build installed, not the copy
    /// that was open before it. An arrival never seen does not count.
    public func isLive(on port: Int, since date: Date) -> Bool {
        livePort == port && !needsReload && (liveSince.map { $0 >= date } ?? false)
    }

    public init(
        name: String, kind: PhoneKind, id: String, link: PhoneLink, livePort: Int? = nil, needsApproval: Bool = false,
        needsReload: Bool = false, cameBack: Bool = false
    ) {
        self.name = name; self.kind = kind; self.id = id; self.link = link; self.livePort = livePort
        self.needsApproval = needsApproval; self.needsReload = needsReload; self.cameBack = cameBack
    }
}

/// One app server (Metro) listening on 8081–8099.
public struct AppServer: Sendable, Equatable, Identifiable {
    public var port: Int
    /// The listening process.
    public var pid: Int32
    /// The folder it runs in, when it could be read.
    public var folder: String?
    /// That folder's git branch.
    public var branch: String?
    /// The session the server belongs to (`SessionFile.sessionID`), or `nil` when no session owns it.
    public var ownerSessionID: String?
    /// The React Native app in its folder (package.json `name`), read without the plugin; `nil` when the folder holds
    /// no app.
    public var projectName: String?
    /// The app whose `ios` or `android` folder it runs in, with no app in that folder itself. Metro finds the app above
    /// it, but imports set from the folder Metro starts in (an alias such as `~/`) may not resolve from there, and the
    /// app's code then can't be built.
    public var appAbove: String?

    public var id: Int { port }

    public init(
        port: Int, pid: Int32, folder: String? = nil, branch: String? = nil, ownerSessionID: String? = nil,
        projectName: String? = nil, appAbove: String? = nil
    ) {
        self.port = port; self.pid = pid; self.folder = folder; self.branch = branch; self.ownerSessionID = ownerSessionID
        self.projectName = projectName; self.appAbove = appAbove
    }
}

/// The app a server runs, for finding it on a phone: from its session's file, or, with no plugin, from the
/// server's folder (package.json).
public struct AppProject: Sendable, Equatable {
    /// package.json `name`, matched against the phone's app ids.
    public var name: String?
    /// The ids a build from the session stored; none without a session.
    public var apps: SessionFile.Apps

    public init(name: String?, apps: SessionFile.Apps = SessionFile.Apps()) { self.name = name; self.apps = apps }

    public init(session: SessionFile) { self.init(name: session.projectName, apps: session.apps) }

    /// The session's app (`PhonesLogic.project(of:sessions:)`), its name taken from the folder when the session has
    /// none; else the folder's own app; `nil` when neither knows one.
    public static func of(_ server: AppServer, sessions: [SessionFile]) -> AppProject? {
        if let session = PhonesLogic.project(of: server, sessions: sessions) {
            return AppProject(name: session.projectName ?? server.projectName, apps: session.apps)
        }
        return server.projectName.map { AppProject(name: $0) }
    }
}

/// Where a phone stands against one app server, as its row shows it.
public enum PhoneState: Sendable, Equatable {
    /// Its app is connected to this server.
    case live
    /// Its app is attached to a server that restarted under it: saved changes no longer reach it until it reloads.
    case stale
    /// Its app is connected to another server.
    case other
    /// A Connect was sent and the app has not shown up yet (up to 30 s).
    case connecting
    /// A Connect failed; the reason is the card's own words.
    case failed(reason: String)
    /// The app on it is a release copy, which never connects to an app server.
    case releaseCopy
    /// Its app is not connected to any server.
    case off
}

/// The last Connect sent to one phone: its app restarted and pointed at an app server.
public struct ConnectRecord: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case connecting
        case failed
    }

    /// `Phone.id`.
    public var phoneID: String
    public var status: Status
    public var port: Int
    /// When the launch command returned (the wait starts then); while `isLaunching`, when the button was pressed.
    public var at: Date
    /// What went wrong, in the card's words.
    public var error: String?
    /// The tool's own error line, for whoever fixes it.
    public var detail: String?
    /// The app on the phone is a release copy.
    public var isRelease: Bool
    /// The app ids already on that server before the Connect, so a new one can be learned as this phone's.
    public var idsBefore: [String]
    /// The launch command is still running: the row says connecting however long it takes.
    public var isLaunching: Bool

    public init(
        phoneID: String, status: Status, port: Int, at: Date, error: String? = nil, detail: String? = nil,
        isRelease: Bool = false, idsBefore: [String] = [], isLaunching: Bool = false
    ) {
        self.phoneID = phoneID; self.status = status; self.port = port; self.at = at; self.error = error
        self.detail = detail; self.isRelease = isRelease; self.idsBefore = idsBefore; self.isLaunching = isLaunching
    }
}

/// A tool the phones are found with.
public enum PhoneTool: String, Sendable, Equatable, Hashable, CaseIterable {
    /// Xcode's `devicectl`, which lists iPhones and iPads.
    case xcode
    /// Android's `adb`, which lists Android devices.
    case adb
}

/// One reading of everything the card shows.
public struct Snapshot: Sendable, Equatable {
    public var phones: [Phone]
    public var servers: [AppServer]
    /// Live session files (fresh, process alive), app folders or not; the card shows the app folders.
    public var sessions: [SessionFile]
    /// The Mac's Bonjour name ("danas-macbook-air.local"), which an iOS Connect points the app at.
    public var macName: String?
    /// The tools this Mac lacks, so the empty list can say what to install rather than only "plug in a phone".
    public var missingTools: Set<PhoneTool>
    public var checkedAt: Date
    /// The contract version of each live session (fresh, process alive) whose file this Niche cannot read: its plugin
    /// is older or newer than this Niche, so the page says what to do rather than leave the session out unexplained.
    public var otherPluginVersions: [Int]

    public init(
        phones: [Phone] = [], servers: [AppServer] = [], sessions: [SessionFile] = [], macName: String? = nil,
        missingTools: Set<PhoneTool> = [], checkedAt: Date, otherPluginVersions: [Int] = []
    ) {
        self.phones = phones; self.servers = servers; self.sessions = sessions; self.macName = macName
        self.missingTools = missingTools; self.checkedAt = checkedAt; self.otherPluginVersions = otherPluginVersions
    }

    public static func empty(at date: Date) -> Snapshot { Snapshot(checkedAt: date) }
}
