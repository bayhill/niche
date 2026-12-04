import Foundation

// Deciding who is live where, whose a server is, and what a phone's row says. Ports of register.tsx's
// `isDeviceLive`, `learnIds`, the device list in `checkDevices`, `claudeAncestor` + `markerOwner` (in place of
// `isMineServer`), `shortBranch` and `connectState`.

/// `servers/<port>.owner` (`BuildWatchPaths.ownerMarker(port:)`): the process that started a server, and the Claude
/// process it started it for.
public struct OwnerMarker: Sendable, Equatable {
    public var starterPID: Int32
    public var claudePID: Int32
    public init(starterPID: Int32, claudePID: Int32) { self.starterPID = starterPID; self.claudePID = claudePID }
}

extension PhonesLogic {
    /// After a Connect restarts the app, how long it has to reach the app server before the row says it failed.
    public static let connectWait: TimeInterval = 30
    /// The app ids kept per phone: an app reinstalled gets a new id, and the old ones mean nothing.
    public static let keptIDsPerPhone = 5

    /// What a row says when a Connect's wait ran out.
    public static let connectTimedOut = "The app didn't reach the dev server in time."
    /// What a row says when a Connect failed with no reason recorded.
    public static let connectFailed = "The app wouldn't start on the phone. Open it by hand, then try again."

    // MARK: Live

    /// `isDeviceLive`. A real iPhone or iPad names itself to the app server only as "iPhone" or "iPad"; an Android
    /// phone as "<MODEL> - <release> - API <n>". The ids learned for each phone tell two alike apart.
    nonisolated static func decideIsLive(_ phone: Phone, targets: [MetroTarget], known: [String: String]) -> Bool {
        targets.contains { target in
            if let owner = known[target.id] { return owner == phone.id }
            if phone.kind == .android {
                let model = target.name.replacingOccurrences(of: #" - [0-9.]+ - API [0-9]+$"#, with: "", options: .regularExpression)
                return squash(model) == squash(phone.name)
            }
            return target.name == phone.name || target.name == phone.kind.rawValue
        }
    }

    /// The plugin's `squash`: lowercased, without spaces, underscores or hyphens.
    static func squash(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "_" && $0 != "-" }
            .map(Character.init))
    }

    // MARK: Learning ids

    /// The (phone id, target id) pairs `learnIds` claims, in order, given the ids already owned. An id is claimed
    /// when only one phone of its kind is paired with the Mac at all, or when it turned up on the port a phone was
    /// just connected to and was not there before. Only `.connecting` records count: dropping a Connect after its
    /// wait (`connectWait`) is the caller's job, as `learnIDs` has no clock.
    nonisolated static func claims(
        owned: Set<String>, pending: [ConnectRecord], targetsByPort: [Int: [MetroTarget]], phones: [Phone]
    ) -> [(phoneID: String, targetID: String)] {
        var owned = owned
        var found: [(phoneID: String, targetID: String)] = []
        func claim(_ phoneID: String, _ id: String) {
            guard !owned.contains(id) else { return }
            owned.insert(id)
            found.append((phoneID, id))
        }
        let all = targetsByPort.keys.sorted().flatMap { targetsByPort[$0] ?? [] }
        for kind in [PhoneKind.iPhone, .iPad] {
            let ofKind = phones.filter { $0.kind == kind }
            guard ofKind.count == 1, let lone = ofKind.first else { continue }
            for target in all where target.name == kind.rawValue { claim(lone.id, target.id) }
        }
        for record in pending where record.status == .connecting {
            // Only an iPhone or iPad names itself by its kind: an Android phone's ids are never learned this way.
            guard let kind = phones.first(where: { $0.id == record.phoneID })?.kind else { continue }
            for target in targetsByPort[record.port] ?? [] where target.name == kind.rawValue && !record.idsBefore.contains(target.id) {
                claim(record.phoneID, target.id)
            }
        }
        return found
    }

    nonisolated static func decideLearnIDs(
        known: [String: String], pending: [ConnectRecord], targetsByPort: [Int: [MetroTarget]], phones: [Phone]
    ) -> [String: String] {
        var next = known
        for (phoneID, id) in claims(owned: Set(known.keys), pending: pending, targetsByPort: targetsByPort, phones: phones) {
            next[id] = phoneID
        }
        return next
    }

    /// `learnIds` on the plugin's own shape, phone id → its ids, oldest first: the shape `device-ids.json` keeps.
    /// Unlike the flat map, this keeps only the last `keptIDsPerPhone` per phone, as the plugin does.
    public nonisolated static func learnIDs(
        byPhone known: [String: [String]], pending: [ConnectRecord], targetsByPort: [Int: [MetroTarget]], phones: [Phone]
    ) -> [String: [String]] {
        var next = known
        let owned = Set(known.values.flatMap { $0 })
        for (phoneID, id) in claims(owned: owned, pending: pending, targetsByPort: targetsByPort, phones: phones) {
            next[phoneID] = Array(((next[phoneID] ?? []) + [id]).suffix(keptIDsPerPhone))
        }
        return next
    }

    /// Phone id → its ids, turned into target id → phone id for `isLive` and `learnIDs`. An id two phones list (a
    /// hand-edited file) goes to the phone whose id sorts first, so the answer does not depend on dictionary order.
    public nonisolated static func targetOwners(_ byPhone: [String: [String]]) -> [String: String] {
        var owners: [String: String] = [:]
        for phoneID in byPhone.keys.sorted() {
            for id in byPhone[phoneID] ?? [] where owners[id] == nil { owners[id] = phoneID }
        }
        return owners
    }

    // MARK: Phones

    /// The device list `checkDevices` builds, without `livePort` (the module sets it): Apple devices first, then
    /// Android. An iPhone or iPad is on the cable when its kind is plugged in by USB and devicectl reaches it, or it
    /// is the only one of its kind paired with the Mac; else every paired iPhone would look plugged in. An Android
    /// device adb can talk to (ready or awaiting the USB-debugging prompt) is on the cable or Wi‑Fi by its serial;
    /// offline is off.
    nonisolated static func decidePhones(apple: [AppleDevice], android: [AndroidDevice], usb: Set<PhoneKind>) -> [Phone] {
        var list: [Phone] = []
        for device in apple {
            let reachable = isReachable(device)
            let isPlugged = usb.contains(device.kind) && (reachable || apple.filter { $0.kind == device.kind }.count == 1)
            let link: PhoneLink = isPlugged ? .cable : reachable ? .wifi : .off
            list.append(Phone(name: device.name, kind: device.kind, id: device.udid, link: link))
        }
        for device in android {
            let isAttached = device.state == "device" || device.state == "unauthorized"
            let link: PhoneLink = !isAttached ? .off : device.isUSB ? .cable : .wifi
            list.append(Phone(
                name: device.model, kind: .android, id: device.serial, link: link, needsApproval: device.state == "unauthorized"
            ))
        }
        return list
    }

    /// `targetOf`: the phone a build went to, by its name or UDID/serial, else the only reachable one of its platform.
    public nonisolated static func buildTarget(platform: SessionFile.Build.Platform, target: String?, phones: [Phone]) -> Phone? {
        let ofPlatform = phones.filter { platform == .iOS ? $0.kind != .android : $0.kind == .android }
        if let target, !target.isEmpty { return ofPlatform.first { $0.name == target || $0.id == target } }
        let reachable = ofPlatform.filter { $0.link != .off }
        return reachable.count == 1 ? reachable.first : nil
    }

    // MARK: Whose a server is

    /// The owner marker's text, `"<starterPid> <claudePid>"`.
    public nonisolated static func ownerMarker(_ text: String?) -> OwnerMarker? {
        guard let m = TextPattern.first(#"^([0-9]+)\s+([0-9]+)"#, in: text ?? ""),
              let starter = m[1].flatMap({ Int32($0) }), let claude = m[2].flatMap({ Int32($0) })
        else { return nil }
        return OwnerMarker(starterPID: starter, claudePID: claude)
    }

    /// The process and its ancestors, up to (not including) launchd, stopping at a loop or an unknown parent.
    nonisolated static func ancestry(of pid: Int32, parents: [Int32: Int32]) -> [Int32] {
        var chain: [Int32] = []
        var seen: Set<Int32> = []
        var at: Int32? = pid
        while let current = at, current > 1, !seen.contains(current) {
            seen.insert(current)
            chain.append(current)
            at = parents[current]
        }
        return chain
    }

    /// `markerOwner`'s check: the marker's Claude pid counts only for a server that descends from the marker's
    /// starter, so an old note says nothing about a later server on the same port.
    public nonisolated static func markerClaudePID(_ marker: OwnerMarker?, server: Listener, parents: [Int32: Int32]) -> Int32? {
        guard let marker, marker.claudePID > 1, ancestry(of: server.pid, parents: parents).contains(marker.starterPID) else { return nil }
        return marker.claudePID
    }

    /// `owner(server:…markerClaudePID:…)` from the marker file's text, checked as `markerOwner` checks it.
    public nonisolated static func owner(
        server: Listener, folder: String?, parents: [Int32: Int32], marker: String?, sessions: [SessionFile]
    ) -> String? {
        let claude = markerClaudePID(ownerMarker(marker), server: server, parents: parents)
        return owner(server: server, folder: folder, parents: parents, markerClaudePID: claude, sessions: sessions)
    }

    /// The parent chain, then the marker, then the folder. Where several sessions tie (two windows on one folder, a reused pid), the lowest session id wins:
    /// not the most recently updated, which would trade a server between two windows every time either writes its file.
    /// Every session passed counts; which ones to pass (app folders only, say) is the caller's choice.
    nonisolated static func decideOwner(
        server: Listener, folder: String?, parents: [Int32: Int32], markerClaudePID: Int32?, sessions: [SessionFile]
    ) -> String? {
        let ordered = sessions.sorted { $0.sessionID < $1.sessionID }
        // Started under a session's Claude process.
        for pid in ancestry(of: server.pid, parents: parents) {
            if let session = ordered.first(where: { $0.pid == pid }) { return session.sessionID }
        }
        // Started for a session (Start it), and left running outside it.
        if let claude = markerClaudePID, claude > 1, let session = ordered.first(where: { $0.pid == claude }) {
            return session.sessionID
        }
        // Started anywhere else: the session whose folder holds the server's, the closest one.
        guard let folder = folder.map(trimmedPath), !folder.isEmpty else { return nil }
        let holders = ordered.filter {
            let cwd = trimmedPath($0.cwd)
            return !cwd.isEmpty && (cwd == folder || folder.hasPrefix(cwd == "/" ? "/" : cwd + "/"))
        }
        let longest = holders.map { trimmedPath($0.cwd).count }.max()
        return holders.first { trimmedPath($0.cwd).count == longest }?.sessionID
    }

    /// Whether `server` already serves `session`: it is the session's, or it runs in the session's folder or a folder
    /// above it (two windows in one folder share one server). Such a session is never offered Start one.
    public nonisolated static func serves(_ server: AppServer, _ session: SessionFile) -> Bool {
        if server.ownerSessionID == session.sessionID { return true }
        guard let folder = server.folder else { return false }
        return isPath(session.cwd, within: folder)
    }

    /// The port of the server that serves `session`: its own first, else the lowest that serves it, else `nil`.
    public nonisolated static func servingPort(for session: SessionFile, servers: [AppServer]) -> Int? {
        let sorted = servers.sorted { $0.port < $1.port }
        return (sorted.first { $0.ownerSessionID == session.sessionID } ?? sorted.first { serves($0, session) })?.port
    }

    /// The session whose app a server runs, for finding that app on a phone: its owner, else the app session whose
    /// folder is the server's or holds it (the closest). `nil` when no session holds it: then which app the server
    /// runs is not known, and no other session's app is a stand-in.
    public nonisolated static func project(of server: AppServer, sessions: [SessionFile]) -> SessionFile? {
        let apps = sessions.filter(\.isAppFolder)
        if let owner = server.ownerSessionID, let session = apps.first(where: { $0.sessionID == owner }) { return session }
        guard let folder = server.folder else { return nil }
        return apps.filter { isPath(folder, within: $0.cwd) }
            .max { a, b in
                let la = trimmedPath(a.cwd).count, lb = trimmedPath(b.cwd).count
                return la != lb ? la < lb : a.sessionID > b.sessionID
            }
    }

    /// A path without trailing slashes ("/" stays "/").
    nonisolated static func trimmedPath(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    // MARK: Words

    /// `shortBranch`: a branch by its ticket when it has one, else the branch, cut short.
    nonisolated static func decideShortBranch(_ branch: String?) -> String {
        guard let branch, !branch.isEmpty else { return "this branch" }
        if let ticket = TextPattern.first(#"^([A-Z][A-Z0-9]+-[0-9]+)"#, in: branch)?[1] { return ticket }
        return branch.count > 24 ? "\(branch.prefix(23))…" : branch
    }

    // MARK: A row's state

    /// `connectState`: live on this server; else what the last Connect to this server says (a release copy, failed,
    /// or connecting while its launch runs and then until `connectWait` runs out); else live elsewhere; else off. A record for another phone is
    /// ignored. Live anywhere on a server that restarted under the app is stale, never live.
    nonisolated static func decideState(of phone: Phone, myPort: Int?, connect: ConnectRecord?, now: Date) -> PhoneState {
        if let live = phone.livePort, live == myPort { return phone.needsReload ? .stale : .live }
        if let connect, connect.phoneID == phone.id, let myPort, connect.port == myPort {
            switch connect.status {
            case .failed:
                return connect.isRelease ? .releaseCopy : .failed(reason: connect.error ?? connectFailed)
            case .connecting:
                if connect.isLaunching || now.timeIntervalSince(connect.at) < connectWait { return .connecting }
                return .failed(reason: connectTimedOut)
            }
        }
        return phone.livePort == nil ? .off : phone.needsReload ? .stale : .other
    }
}
