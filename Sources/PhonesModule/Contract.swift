import Foundation
import NotchCore

// The file contract between Niche and the build-watch Claude Code plugin. Frozen at version 1: change it only
// together with the plugin. Reading is lenient (unknown fields are ignored, missing optional ones take their
// defaults); writing is literal (every key is written, `null` included).
//
// Still version 1 with five additions, each optional so either side may be older: a session file's `builds` (an
// iOS and an Android build at once, at most one per platform; `build` stays for older readers), a build's
// `onSimulator` (it went to a Simulator or an emulator, not a phone; missing reads as false), a request's
// `platform` (which of those builds an `ask-fix` or `dismiss-build` means; `null` is the most recent one), a
// request's `version`, and the request kind `ask-start` (a plugin that does not know a kind ignores the request).
// Niche no longer sends `ask-start`, nor `debug-back` (Put the Debug Build Back); the plugin still answers both, for
// older Niche builds. A build's `revisedEstimateMs` is also optional: what the plugin has settled of the build since
// it started (once built, its time so far and the project's usual time from there; past a warm estimate, the
// project's own cold time), while `estimateMs` stays the one it started with; missing or `null`, there is none.
//
// The version is checked on both sides. Niche skips a session file whose `version` is not 1, and logs each such
// version once; the plugin ignores a request whose `version` is not 1. A missing `version` reads as 1 on both sides,
// so a file from before the check still counts. A change that an older reader would misread raises the version.
//
// Every file lives under `<appSupport>/build-watch/` (`~/Library/Application Support/Niche/build-watch/` in the app),
// one folder per user, never in a shared folder such as /tmp:
//
//   sessions/<sessionId>.json            written by the plugin, one per Claude Code session (`SessionFile`)
//   requests/<sessionId>/<ms>-<rand>.json written by Niche, read and deleted by that session's plugin (`BuildWatchRequest`)
//   niche.json                           Niche's heartbeat (`NicheHeartbeat`)
//
// Neither side starts an app server. An older Niche could ask the session's Claude to start one (`ask-start`), in
// words the plugin writes itself.
//
// Folders are 0700 and the files Niche writes 0600. The plugin writes only while `<appSupport>` exists.
//
// Niche tidies up after both sides: a session file over a day old, a temporary file (`*.tmp`) over a day old in
// `sessions/` or a request folder, and a request folder whose session file is gone.
//
// Milliseconds since 1970 are `Double` where the plugin writes them, so a fractional value from JavaScript cannot
// void a whole file, and `Int64` where Niche writes them.

// MARK: - Paths

/// Where the contract's files live: `<appSupport>/build-watch/`. Pure: creates nothing.
public struct BuildWatchPaths: Sendable, Equatable {
    /// `~/Library/Application Support/Niche/build-watch` in the app. The plugin writes only while
    /// `~/Library/Application Support/Niche` exists.
    public let root: URL
    /// Niche's own data for this module (`<appSupport>/phones`), which the plugin never reads.
    public let moduleData: URL

    public init(directories: AppDirectories) {
        root = directories.appSupport.appending(path: "build-watch", directoryHint: .isDirectory)
        moduleData = directories.appSupport.appending(path: "phones", directoryHint: .isDirectory)
    }

    /// One `<sessionId>.json` per Claude Code session, written by the plugin.
    public var sessions: URL { root.appending(path: "sessions", directoryHint: .isDirectory) }

    public func session(_ sessionID: String) -> URL {
        sessions.appending(path: "\(sessionID).json", directoryHint: .notDirectory)
    }

    /// `requests/<sessionId>/`: requests Niche writes for one session's plugin, which reads and deletes them.
    /// The folder is created 0700 and each file 0600.
    public func requests(for sessionID: String) -> URL {
        root.appending(path: "requests/\(sessionID)", directoryHint: .isDirectory)
    }

    /// `<time>-<rand>.json` inside `requests(for:)`.
    public func request(for sessionID: String, at milliseconds: Int64, nonce: String) -> URL {
        requests(for: sessionID).appending(path: "\(milliseconds)-\(nonce).json", directoryHint: .notDirectory)
    }

    /// `niche.json`: Niche's heartbeat, written every 5 s while the module runs.
    public var heartbeat: URL { root.appending(path: "niche.json", directoryHint: .notDirectory) }

    /// The app ids learned for each phone (`[udid or serial: [id]]`), kept between launches.
    public var learnedDeviceIDs: URL { moduleData.appending(path: "device-ids.json", directoryHint: .notDirectory) }
    /// What the readings remember of each phone on each server (`Presence`), so a restart of Niche keeps it.
    public var presence: URL { moduleData.appending(path: "presence.json", directoryHint: .notDirectory) }

}

// MARK: - Session file

/// `sessions/<sessionId>.json`, written by the plugin atomically on every change and every 10 s.
///
/// Niche ignores a file whose `pid` is gone, whose `updatedAt` is over 60 s old or whose `sessionId` is not its file
/// name, shows only sessions whose `isAppFolder` is true, and deletes files over a day old.
///
/// A session can run an iOS build and an Android build at once. `builds` lists them, at most one per platform; when
/// the key is there it is the whole truth and `build` is ignored. `build` stays, the most recently started build or
/// `null`, for readers from before `builds`; a file without `builds` (an older plugin) reads as `[build]`. Read
/// `allBuilds`, never `build` or `builds` directly.
public struct SessionFile: Codable, Sendable, Equatable {
    /// The only version this Niche reads; a file with another is skipped (`BuildWatchJSON.version(of:)`).
    public static let currentVersion = 1

    public var version: Int
    public var sessionID: String
    /// The session's folder, absolute.
    public var cwd: String
    public var branch: String?
    /// `name` in the folder's package.json, for finding the app on a phone with no stored id.
    public var projectName: String?
    /// The folder has a package.json with react-native and a native folder. Missing reads as false.
    public var isAppFolder: Bool
    /// The session's Claude process; `nil` when the plugin could not tell.
    public var pid: Int32?
    /// Milliseconds since 1970.
    public var updatedAt: Double
    /// The most recently started build, for readers from before `builds`. Ignored when `builds` is there.
    public var build: Build?
    /// Every build the session has, at most one per platform; `nil` when the key is missing (an older plugin).
    public var builds: [Build]?
    /// Missing reads as all `nil`.
    public var apps: Apps

    public init(
        version: Int = SessionFile.currentVersion, sessionID: String, cwd: String, branch: String? = nil,
        projectName: String? = nil, isAppFolder: Bool = false, pid: Int32? = nil, updatedAt: Double,
        build: Build? = nil, builds: [Build]? = nil, apps: Apps = Apps()
    ) {
        self.version = version; self.sessionID = sessionID; self.cwd = cwd; self.branch = branch
        self.projectName = projectName; self.isAppFolder = isAppFolder; self.pid = pid; self.updatedAt = updatedAt
        self.build = build; self.builds = builds; self.apps = apps
    }

    enum CodingKeys: String, CodingKey {
        case version, sessionID = "sessionId", cwd, branch, projectName, isAppFolder, pid, updatedAt, build, builds, apps
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        sessionID = try c.decode(String.self, forKey: .sessionID)
        cwd = try c.decode(String.self, forKey: .cwd)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        projectName = try c.decodeIfPresent(String.self, forKey: .projectName)
        isAppFolder = try c.decodeIfPresent(Bool.self, forKey: .isAppFolder) ?? false
        pid = try c.decodeIfPresent(Int32.self, forKey: .pid)
        updatedAt = try c.decode(Double.self, forKey: .updatedAt)
        build = try c.decodeIfPresent(Build.self, forKey: .build)
        builds = try c.decodeIfPresent([Build].self, forKey: .builds)
        apps = try c.decodeIfPresent(Apps.self, forKey: .apps) ?? Apps()
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(sessionID, forKey: .sessionID)
        try c.encode(cwd, forKey: .cwd)
        try c.encode(branch, forKey: .branch)
        try c.encode(projectName, forKey: .projectName)
        try c.encode(isAppFolder, forKey: .isAppFolder)
        try c.encode(pid, forKey: .pid)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(build, forKey: .build)
        try c.encode(builds, forKey: .builds)
        try c.encode(apps, forKey: .apps)
    }

    public var updatedDate: Date { Date(milliseconds: updatedAt) }

    /// The session's builds: `builds` when the file has the key, else `build` as a one-element list. One per platform
    /// (the latest when a file lists two), oldest first.
    public var allBuilds: [Build] {
        var latest: [Build.Platform: Build] = [:]
        let listed = builds ?? build.map { [$0] } ?? []
        for b in listed where (latest[b.platform]?.startedAt ?? -.infinity) <= b.startedAt {
            latest[b.platform] = b
        }
        return latest.values.sorted { ($0.startedAt, $0.platform.rawValue) < ($1.startedAt, $1.platform.rawValue) }
    }

    /// A build the session started, as the plugin reads it from the build's output.
    public struct Build: Codable, Sendable, Equatable {
        public enum Platform: String, Codable, Sendable { case iOS, android = "Android" }
        public enum Status: String, Codable, Sendable { case running, done, failed }
        /// What a finished build left: an app file only, the app on the phone, or the app open on it. A value this
        /// Niche does not know reads as `installed`.
        public enum Outcome: String, Codable, Sendable {
            case built, installed, opened
            public init(from decoder: any Decoder) throws {
                self = Outcome(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .installed
            }
        }

        public var platform: Platform
        /// The device the build names (`--device "…"`), a UDID, or empty.
        public var target: String?
        /// The build named a Simulator or an Android emulator: not a phone, so never matched to one. Missing reads as
        /// false.
        public var onSimulator: Bool
        /// "Compiling", "Installing", "Opening the app" …
        public var phase: String?
        public var status: Status
        public var startedAt: Double
        public var endedAt: Double?
        /// How long builds like this one have taken, in milliseconds.
        public var estimateMs: Double?
        /// The estimate is a guess: the folder has not built this sort of build before. Missing reads as false.
        public var estimateIsGuess: Bool
        /// A better estimate the plugin learnt while the build ran, in milliseconds; `estimateMs` stays the first.
        public var revisedEstimateMs: Double?
        /// How far a running build is, 0 to 0.95, from the plugin's reading of its output: never back, and never past
        /// 0.95 before it ends. `nil` until the plugin has read some of the output, and for a build whose output it
        /// can't read, such as one in the foreground.
        public var progress: Double?
        /// The build's own error line, for whoever fixes it. Niche words the failure from `errorKind`.
        public var error: String?
        public var errorKind: BuildErrorKind?
        /// The app-server port the build named; a port outside 8081–8099 reads as `nil`.
        public var port: Int?
        /// A reload of the plugin lost the build's output: its progress cannot be read. Missing reads as false.
        public var isLost: Bool
        /// A finished build's outcome; `nil` from a plugin that does not say, and for a build not done.
        public var outcome: Outcome?

        public init(
            platform: Platform, target: String? = nil, phase: String? = nil, status: Status, startedAt: Double,
            endedAt: Double? = nil, estimateMs: Double? = nil, progress: Double? = nil, error: String? = nil,
            errorKind: BuildErrorKind? = nil, port: Int? = nil, isLost: Bool = false, estimateIsGuess: Bool = false,
            outcome: Outcome? = nil, onSimulator: Bool = false, revisedEstimateMs: Double? = nil
        ) {
            self.platform = platform; self.target = target; self.phase = phase; self.status = status
            self.startedAt = startedAt; self.endedAt = endedAt; self.estimateMs = estimateMs; self.progress = progress
            self.error = error; self.errorKind = errorKind; self.port = port; self.isLost = isLost
            self.estimateIsGuess = estimateIsGuess; self.outcome = outcome; self.onSimulator = onSimulator
            self.revisedEstimateMs = revisedEstimateMs
        }

        enum CodingKeys: String, CodingKey {
            case platform, target, phase, status, startedAt, endedAt, estimateMs, estimateIsGuess, progress, error,
                errorKind, port, isLost, outcome, onSimulator, revisedEstimateMs
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            platform = try c.decode(Platform.self, forKey: .platform)
            target = try c.decodeIfPresent(String.self, forKey: .target)
            phase = try c.decodeIfPresent(String.self, forKey: .phase)
            status = try c.decode(Status.self, forKey: .status)
            startedAt = try c.decode(Double.self, forKey: .startedAt)
            endedAt = try c.decodeIfPresent(Double.self, forKey: .endedAt)
            estimateMs = try c.decodeIfPresent(Double.self, forKey: .estimateMs)
            progress = try c.decodeIfPresent(Double.self, forKey: .progress)
            error = try c.decodeIfPresent(String.self, forKey: .error)
            errorKind = try c.decodeIfPresent(BuildErrorKind.self, forKey: .errorKind)
            // Only an app server's port: anything else is dropped, so it never reaches adb or a launch.
            port = PhonesLogic.serverPort(try c.decodeIfPresent(Int.self, forKey: .port))
            isLost = try c.decodeIfPresent(Bool.self, forKey: .isLost) ?? false
            estimateIsGuess = try c.decodeIfPresent(Bool.self, forKey: .estimateIsGuess) ?? false
            outcome = try c.decodeIfPresent(Outcome.self, forKey: .outcome)
            onSimulator = try c.decodeIfPresent(Bool.self, forKey: .onSimulator) ?? false
            revisedEstimateMs = try c.decodeIfPresent(Double.self, forKey: .revisedEstimateMs)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(platform, forKey: .platform)
            try c.encode(target, forKey: .target)
            try c.encode(phase, forKey: .phase)
            try c.encode(status, forKey: .status)
            try c.encode(startedAt, forKey: .startedAt)
            try c.encode(endedAt, forKey: .endedAt)
            try c.encode(estimateMs, forKey: .estimateMs)
            try c.encode(progress, forKey: .progress)
            try c.encode(error, forKey: .error)
            try c.encode(errorKind, forKey: .errorKind)
            try c.encode(port, forKey: .port)
            try c.encode(isLost, forKey: .isLost)
            try c.encode(estimateIsGuess, forKey: .estimateIsGuess)
            try c.encode(outcome, forKey: .outcome)
            try c.encode(onSimulator, forKey: .onSimulator)
            try c.encode(revisedEstimateMs, forKey: .revisedEstimateMs)
        }

        public var startedDate: Date { Date(milliseconds: startedAt) }
        /// Stopped by the person or a kill, not by an error: nothing to fix. The plugin sends it as a failed build.
        public var isStopped: Bool { status == .failed && errorKind == .stopped }
        public var endedDate: Date? { endedAt.map(Date.init(milliseconds:)) }
    }

    /// The app ids a build from this session stored.
    public struct Apps: Codable, Sendable, Equatable {
        /// The iOS bundle id ("harbourApp").
        public var ios: String?
        /// The Android package ("com.example.harbourapp").
        public var android: String?
        /// The port the Android build was compiled against, which `adb reverse` must also forward. A port outside
        /// 8081–8099 reads as `nil`.
        public var androidPort: Int?

        public init(ios: String? = nil, android: String? = nil, androidPort: Int? = nil) {
            self.ios = ios; self.android = android; self.androidPort = androidPort
        }

        enum CodingKeys: String, CodingKey { case ios, android, androidPort }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ios = try c.decodeIfPresent(String.self, forKey: .ios)
            android = try c.decodeIfPresent(String.self, forKey: .android)
            androidPort = PhonesLogic.serverPort(try c.decodeIfPresent(Int.self, forKey: .androidPort))
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(ios, forKey: .ios)
            try c.encode(android, forKey: .android)
            try c.encode(androidPort, forKey: .androidPort)
        }
    }
}

/// Why a build failed, as a short code; Niche words it in its own copy. A code this version does not know reads as
/// `unknown`, so a newer plugin cannot void a session file.
public enum BuildErrorKind: String, Codable, Sendable, CaseIterable {
    case locked
    case diskFull = "disk-full"
    case phoneFull = "phone-full"
    case oldCopy = "old-copy"
    case signing
    case noDevice = "no-device"
    /// Ended by a signal (Ctrl-C, a kill): `Build.isStopped`.
    case stopped
    case unknown

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BuildErrorKind(rawValue: raw) ?? .unknown
    }
}

// MARK: - Requests

/// `requests/<sessionId>/<time>-<rand>.json`, written by Niche (tmp + rename), read and deleted by that session's
/// plugin, polled every 2 s. The plugin checks that `version` is 1 (or missing), `serial` matches `^[\w.:-]+$` and
/// `at` is within 30 s, and builds all prompt text from its own state: a request never carries any.
public struct BuildWatchRequest: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// "Ask Claude to Fix It": the session's failed build (`platform`'s).
        case askFix = "ask-fix"
        /// From an older Niche's "Put the Debug Build Back", which this one no longer offers: the phone has a release
        /// copy; its Claude is asked, in the plugin's own words, to install the branch's debug build.
        case debugBack = "debug-back"
        /// Dismiss the session's finished or failed build (`platform`'s).
        case dismissBuild = "dismiss-build"
        /// From an older Niche's "Ask Claude to Start It", which this one no longer offers: the session has no app
        /// server; its Claude is asked, in the plugin's own fixed words, to start one for its folder.
        case askStart = "ask-start"
    }

    /// The contract's version; a request without one reads as 1.
    public var version: Int
    public var kind: Kind
    /// The phone's UDID or adb serial, when the request is about one.
    public var serial: String?
    /// The app server the request is about.
    public var port: Int?
    /// Which of the session's builds an `ask-fix` or `dismiss-build` means; `nil` means the most recent one. Niche
    /// names it whenever a person acts on one build.
    public var platform: SessionFile.Build.Platform?
    /// Milliseconds since 1970, when Niche wrote it.
    public var at: Int64

    public init(
        version: Int = BuildWatchRequest.currentVersion, kind: Kind, serial: String? = nil, port: Int? = nil,
        platform: SessionFile.Build.Platform? = nil, at: Int64
    ) {
        self.version = version; self.kind = kind; self.serial = serial; self.port = port; self.platform = platform
        self.at = at
    }

    enum CodingKeys: String, CodingKey { case version, kind, serial, port, platform, at }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        kind = try c.decode(Kind.self, forKey: .kind)
        serial = try c.decodeIfPresent(String.self, forKey: .serial)
        port = try c.decodeIfPresent(Int.self, forKey: .port)
        platform = try c.decodeIfPresent(SessionFile.Build.Platform.self, forKey: .platform)
        at = try c.decode(Int64.self, forKey: .at)
    }

    /// Every key, with an explicit `null` for what is missing.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(kind, forKey: .kind)
        try c.encode(serial, forKey: .serial)
        try c.encode(port, forKey: .port)
        try c.encode(platform, forKey: .platform)
        try c.encode(at, forKey: .at)
    }
}

// MARK: - Heartbeat

/// `niche.json`: written by Niche every 5 s while the phones module runs. The plugin hides its band, and stops
/// toasting, only while this is under 15 s old and `pid` is alive.
public struct NicheHeartbeat: Codable, Sendable, Equatable {
    public var pid: Int32
    /// Milliseconds since 1970.
    public var updatedAt: Int64

    public init(pid: Int32, updatedAt: Int64) { self.pid = pid; self.updatedAt = updatedAt }
}

// MARK: - Encoding and decoding

/// JSON for the contract's files. Pure; reads and writes nothing on disk.
public enum BuildWatchJSON {
    /// A file's `version`, read before the rest, so a file from another version is told apart from a broken one: 1
    /// when the key is missing, `nil` when the data is no JSON object or the version no integer.
    public nonisolated static func version(of data: Data) -> Int? {
        struct Peek: Decodable { var version: Int? }
        return (try? JSONDecoder().decode(Peek.self, from: data)).map { $0.version ?? 1 }
    }

    /// When a session file of any version says it was last written (`updatedAt`, ms) and by which process (`pid`), read
    /// without its shape, so a session whose plugin this Niche cannot read can still be told live or not.
    public nonisolated static func liveness(of data: Data) -> (updatedAt: Date, pid: Int32?)? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let updated = json["updatedAt"] as? Double
        else { return nil }
        return (Date(milliseconds: updated), (json["pid"] as? NSNumber).map { $0.int32Value })
    }

    public nonisolated static func decodeSession(_ data: Data) throws -> SessionFile {
        try JSONDecoder().decode(SessionFile.self, from: data)
    }

    public nonisolated static func decodeRequest(_ data: Data) throws -> BuildWatchRequest {
        try JSONDecoder().decode(BuildWatchRequest.self, from: data)
    }

    public nonisolated static func decodeHeartbeat(_ data: Data) throws -> NicheHeartbeat {
        try JSONDecoder().decode(NicheHeartbeat.self, from: data)
    }

    /// Compact, keys sorted, slashes unescaped.
    public nonisolated static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    // Writing a request or the heartbeat to disk (tmp + rename, folder 0700, file 0600) is `PrivateFiles`, next to the
    // module that owns the files.
}

extension Date {
    /// A date from milliseconds since 1970, as JavaScript's `Date.now()` gives them.
    init(milliseconds: Double) { self.init(timeIntervalSince1970: milliseconds / 1000) }

    /// Milliseconds since 1970, rounded down.
    var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded(.down)) }
}
