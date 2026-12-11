import Foundation

// The pure logic the card runs on: parsing what the tools print, and deciding who is live where.
// A port of build-watch's register.tsx (its `hooks/register.tsx`); each function names the
// TypeScript one it ports. Everything here is `nonisolated`, `Sendable` and free of side effects.

/// One iPhone or iPad from `xcrun devicectl list devices` (its text table, not JSON).
public struct AppleDevice: Sendable, Equatable {
    public var name: String
    public var udid: String
    public var kind: PhoneKind
    /// devicectl's state column: "available (paired)", "connected", "unavailable", …
    public var state: String
    /// The model code at the end of devicectl's model column ("iPhone15,4"), for the device's picture.
    public var model: String?
    /// The name it answers to on the local network ("Manss-iPhone.local"), from devicectl's JSON, for telling its
    /// connections over Wi‑Fi from another phone's.
    public var hostname: String?
    public init(name: String, udid: String, kind: PhoneKind, state: String, model: String? = nil, hostname: String? = nil) {
        self.name = name; self.udid = udid; self.kind = kind; self.state = state; self.model = model; self.hostname = hostname
    }
}

/// One device from `adb devices -l`.
public struct AndroidDevice: Sendable, Equatable {
    public var serial: String
    /// `model:` with underscores as spaces ("SM A556B"); the serial when adb gives none.
    public var model: String
    /// adb's state: device, unauthorized, offline.
    public var state: String
    public var isUSB: Bool
    public init(serial: String, model: String, state: String, isUSB: Bool) {
        self.serial = serial; self.model = model; self.state = state; self.isUSB = isUSB
    }
}

/// One app connected to an app server, from Metro's `/json/list`.
public struct MetroTarget: Sendable, Equatable {
    /// `deviceName`: "iPhone" for a real iPhone, "<MODEL> - <release> - API <n>" for Android.
    public var name: String
    /// `reactNative.logicalDeviceId`, stable per phone and app.
    public var id: String
    /// The ids of the app's pages ("<id>-<n>"). An iPhone app's second page takes a new number on each reload, and a
    /// relaunched app's start again; an app that only reconnects keeps its own.
    public var pages: Set<String>
    public init(name: String, id: String, pages: Set<String> = []) { self.name = name; self.id = id; self.pages = pages }
}

/// A listening process on 8081–8099.
public struct Listener: Sendable, Equatable {
    public var port: Int
    public var pid: Int32
    public init(port: Int, pid: Int32) { self.port = port; self.pid = pid }
}

public enum PhonesLogic {
    // MARK: Reading the tools

    /// `parseAppleDevices`: devicectl's text table → real devices (no simulators).
    public nonisolated static func appleDevices(devicectlTable: String) -> [AppleDevice] { readAppleDevices(devicectlTable) }

    /// `parseAdbDevices`: `adb devices -l` → devices, unauthorized and offline included.
    public nonisolated static func androidDevices(adbList: String) -> [AndroidDevice] { readAndroidDevices(adbList) }

    /// `usbKinds`: `ioreg -p IOUSB -l -w0` → which kinds are plugged in by cable.
    public nonisolated static func usbKinds(ioreg: String) -> Set<PhoneKind> { readUSBKinds(ioreg) }

    /// `serverPorts`: `lsof -nP -iTCP -sTCP:LISTEN` → listeners on 8081–8099, one per port.
    public nonisolated static func listeners(lsof: String) -> [Listener] { readListeners(lsof) }

    /// `liveTargets`: Metro's `/json/list` body → the apps connected to it.
    public nonisolated static func targets(metroJSON: Data) -> [MetroTarget] { readTargets(metroJSON) }

    /// `androidPackage`: `adb shell pm list packages` → the project's package, by its package.json name.
    public nonisolated static func androidPackage(pmList: String, projectName: String) -> String? {
        readAndroidPackage(pmList, projectName: projectName)
    }

    /// `appBundleId`: `devicectl device info apps --json-output` → the project's bundle id.
    public nonisolated static func appleBundleID(appsJSON: Data, projectName: String) -> String? {
        readAppleBundleID(appsJSON, projectName: projectName)
    }

    /// `isReleaseCopy`: `adb shell dumpsys package <pkg>` → no DEBUGGABLE flag.
    public nonisolated static func isReleaseCopy(dumpsys: String) -> Bool { readIsReleaseCopy(dumpsys) }

    // MARK: Deciding

    /// `isDeviceLive`: whether a phone's app is among a server's targets. `known` maps learned target ids to phone ids;
    /// an id known to belong to another phone never matches this one.
    public nonisolated static func isLive(_ phone: Phone, targets: [MetroTarget], known: [String: String]) -> Bool {
        decideIsLive(phone, targets: targets, known: known)
    }

    /// `learnIds`: after a Connect, the one new target id on its port belongs to that phone. Returns the updated map.
    public nonisolated static func learnIDs(
        known: [String: String], pending: [ConnectRecord], targetsByPort: [Int: [MetroTarget]], phones: [Phone]
    ) -> [String: String] {
        decideLearnIDs(known: known, pending: pending, targetsByPort: targetsByPort, phones: phones)
    }

    /// `isPluggedIn` and the link: cable when its kind is on USB (and it is the only one of its kind, or reachable),
    /// Wi‑Fi when devicectl/adb reach it otherwise, off when not reachable.
    public nonisolated static func phones(apple: [AppleDevice], android: [AndroidDevice], usb: Set<PhoneKind>) -> [Phone] {
        decidePhones(apple: apple, android: android, usb: usb)
    }

    /// `claudeAncestor` + folder match: which session owns a server. `parents` maps pid → parent pid. Order: the
    /// server's ancestor chain reaches a session's `pid`; else the session whose `cwd` is the server's folder or the
    /// longest parent of it.
    public nonisolated static func owner(
        server: Listener, folder: String?, parents: [Int32: Int32], sessions: [SessionFile]
    ) -> String? {
        decideOwner(server: server, folder: folder, parents: parents, sessions: sessions)
    }

    /// `shortBranch`: "HB-1205-tidy-the-sett…" → "HB-1205"; others cut to 24 characters with an ellipsis.
    public nonisolated static func shortBranch(_ branch: String?) -> String { decideShortBranch(branch) }

    /// `connectState`: what a phone's row says against the session's server, given its last Connect.
    public nonisolated static func state(of phone: Phone, myPort: Int?, connect: ConnectRecord?, now: Date) -> PhoneState {
        decideState(of: phone, myPort: myPort, connect: connect, now: now)
    }
}
