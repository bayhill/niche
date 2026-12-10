import Foundation

// What the readings remember of each phone on each app server from one round to the next, for what one reading
// cannot see: whether the app's Fast Refresh connection is still there. After the server restarts, the cable is
// pulled, or a phone on Wi‑Fi sleeps, the app attaches again and lists, but its Fast Refresh socket never reconnects,
// so saved changes stop reaching it. Its connections (`appConnections`) say so: while one it held when live is still
// open, changes reach it. Where they can't be read, a server process that changed under the open app still does.
//
// Only a server's fresh answer says whether a phone is on it: a server that missed this round's answer (bundling,
// say) says nothing, and its remembered list is not a sighting.

/// One phone on one app server, as the readings have seen it. Kept on disk, so a restart of Niche still knows the
/// server process the app attached to.
struct Presence: Sendable, Equatable, Codable {
    /// The server process that last listed it.
    var pid: Int32
    /// When its current stay began: the reading that listed it after it was away, or on a new process.
    var since: Date
    /// The last reading that listed it, or kept it by a connection it held there.
    var seen: Date
    /// The server's last fresh answer left it out, or nothing listens on the port any more.
    var isAway = false
    /// Fast Refresh no longer reaches it: its Fast Refresh connection is gone, or, where connections can't be
    /// counted, the server process changed while the app stayed open.
    var needsReload = false
    /// The connections it held while live, by `appConnections`' names: followed while one of them stays open, so
    /// one that reconnects is taken in. `nil` until it has been seen with a live app's count of them (an unlisted
    /// Android app: adb's two, `unlistedAndroidConnections`): only then does losing them mean anything (an app that never opens Fast Refresh's would always look out of date).
    var held: Set<String>?
    /// Since when none it held is open and it has fewer than a live app's, while read.
    var shortSince: Date?
    /// Since when it has held a live app's count of connections, while read.
    var fullSince: Date?
    /// The server's branch when the app last loaded its code from it: what it runs while `needsReload` holds.
    var branch: String?

    init(pid: Int32, at date: Date, branch: String? = nil) { self.pid = pid; since = date; seen = date; self.branch = branch }

    /// One round's reading of the app's connections here.
    ///
    /// Live: while one it held is still open, it stays live and follows what it holds now (a locked Android phone
    /// drops the two that reconnect and keeps Fast Refresh's). None open and fewer than a live app's for
    /// `outOfDateAfter` is out of date; on a server restarted under it, at once. None open but a live app's count
    /// means it was opened anew, and that is what it holds now.
    ///
    /// Out of date: a live app's count held for `liveAgainAfter` (a load's downloads add some for half a minute), or
    /// at once right after a restart under it (opened anew), before it is live and what it holds is followed again.
    mutating func read(_ connections: Set<String>, restartedUnder: Bool, now: Date) {
        let full = connections.count >= PhonesLogic.liveConnections
        if full { fullSince = fullSince ?? now } else { fullSince = nil }
        if needsReload {
            guard full, restartedUnder || now.timeIntervalSince(fullSince ?? now) >= PhonesLogic.liveAgainAfter else { return }
            needsReload = false
            shortSince = nil
            held = connections
            return
        }
        let survives = !(held ?? []).isDisjoint(with: connections)
        if survives || full {
            shortSince = nil
            if held != nil || full { held = connections }
            return
        }
        // Never seen holding a live app's count, so nothing to follow: a restart under it is out of date, as without
        // connections.
        guard held != nil else {
            if restartedUnder { needsReload = true }
            return
        }
        let since = shortSince ?? now
        shortSince = since
        if restartedUnder || now.timeIntervalSince(since) >= PhonesLogic.outOfDateAfter { needsReload = true }
    }

    /// What is worth reading back after a restart of Niche: only what was seen within `PhonesLogic.presenceKeep`,
    /// with the times its connections were counted from let go: they count from the first reading after it.
    static func kept(_ map: [String: [Int: Presence]], now: Date) -> [String: [Int: Presence]] {
        map.compactMapValues { ports in
            let kept = ports.filter { now.timeIntervalSince($0.value.seen) <= PhonesLogic.presenceKeep }
                .mapValues { var p = $0; p.shortSince = nil; p.fullSince = nil; return p }
            return kept.isEmpty ? nil : kept
        }
    }

    /// Alike but for when each was last seen and the connections it is followed by, which change with every load:
    /// a round that changed nothing a restart of Niche needs at once.
    static func sameButSightings(_ a: [String: [Int: Presence]], _ b: [String: [Int: Presence]]) -> Bool {
        func unseen(_ map: [String: [Int: Presence]]) -> [String: [Int: Presence]] {
            map.mapValues { $0.mapValues { p in
                var p = p
                p.seen = .distantPast
                p.held = p.held.map { _ in [] }
                p.shortSince = nil
                p.fullSince = nil
                return p
            } }
        }
        return unseen(a) == unseen(b)
    }
}

extension Phone {
    /// Clears what Niche has just put right on it: `needsReload`.
    mutating func settle() {
        needsReload = false
    }
}

extension PhonesLogic {
    /// An app back on a restarted server within this long of its last sighting stayed open through the restart. After
    /// longer it may have been opened anew, which nothing here can tell, so the restart is not held against it. Only
    /// where connections can't be counted.
    static let reattachWindow: TimeInterval = 300
    /// A live app holds this many connections to its server: the debugger's, the messages', and Fast Refresh's.
    static let liveConnections = 3
    /// An Android app its server no longer lists has lost its debugger's connection: this many left are the
    /// messages' and Fast Refresh's, so it is live. Found with a real phone after a long lock and a reload.
    static let unlistedAndroidConnections = 2
    /// Fewer than `liveConnections` this long means Fast Refresh is gone, rather than a reload opening it anew.
    static let outOfDateAfter: TimeInterval = 15
    /// Back to `liveConnections` this long before an out-of-date app counts as live again: a load's downloads hold
    /// extra connections for half a minute.
    static let liveAgainAfter: TimeInterval = 45
    /// For this long after Niche restarts the app on a phone, or a build installs to it, the app arriving anywhere is
    /// a fresh start: the launch, and the wait for the app, both fit in it.
    static let freshWindow: TimeInterval = 120
    /// A phone on a server unseen this long is forgotten there.
    static let presenceKeep: TimeInterval = 6 * 3600

    /// The next round's memory of each phone on each server.
    /// - Parameters:
    ///   - previous: phone id → port → what the last rounds saw.
    ///   - phones: the phones read this round. One out of reach can only be seen leaving (a list with no app of its
    ///     kind); one not read keeps what was known.
    ///   - answered: the servers that answered `/json/list` this round, and their apps.
    ///   - listeners: who listens on each port this round (the last good reading when lsof failed).
    ///   - known: learned app id → phone id, as `isLive` takes it.
    ///   - freshStarts: phone id → when Niche last restarted its app or a build last installed to it.
    ///   - branches: each port's server's branch now, where known.
    ///   - connections: phone id → port → the connections its app holds there (`appConnections`), where they could
    ///     be read this round.
    ///   - connectionsRead: whether the table of connections could be read this round. A round that could not says
    ///     nothing of them: an app kept by what it held stays kept.
    nonisolated static func presence(
        _ previous: [String: [Int: Presence]], phones: [Phone], answered: [Int: [MetroTarget]], listeners: [Int: Int32],
        known: [String: String], freshStarts: [String: Date], now: Date, branches: [Int: String] = [:],
        connections: [String: [Int: Set<String>]] = [:], connectionsRead: Bool = true
    ) -> [String: [Int: Presence]] {
        var next = previous
        for phone in phones where phone.link == .off {
            // Out of reach: a list without it says it left; a list with an app like it says nothing, as that may be
            // another phone's.
            for (port, targets) in answered where !isLive(phone, targets: targets, known: known) {
                next[phone.id]?[port]?.isAway = true
            }
        }
        for phone in phones where phone.link != .off {
            var mine = previous[phone.id] ?? [:]
            for port in Set(mine.keys).union(answered.keys) {
                guard let targets = answered[port], let pid = listeners[port] else {
                    // Nothing listens there any more: away. A server that only missed this answer says nothing.
                    if listeners[port] == nil { mine[port]?.isAway = true }
                    continue
                }
                // Listed, or kept: no longer listed (a locked Android phone's debugger connection drops for minutes,
                // and a reload doesn't bring it back), yet still holding a connection it held while live here, so
                // changes still reach it. An Android phone's connections are its own (adb's, while it is the one in
                // reach): unlisted, its debugger's is gone, so two left are the messages' and Fast Refresh's, and it is
                // live there, listed or not.
                let listed = isLive(phone, targets: targets, known: known)
                let mineNow = connections[phone.id]?[port] ?? []
                let holds = mine[port].map { seen in
                    !seen.isAway && !seen.needsReload
                        && (connectionsRead ? !(seen.held ?? []).isDisjoint(with: mineNow) : seen.held != nil)
                } == true
                let opened = !listed && phone.kind == .android && mineNow.count >= unlistedAndroidConnections
                let kept = !listed && (holds || opened)
                guard listed || kept else {
                    mine[port]?.isAway = true
                    continue
                }
                guard var seen = mine[port] else {
                    var first = Presence(pid: pid, at: now, branch: branches[port])
                    if opened { first.held = mineNow }
                    if let held = connections[phone.id]?[port] { first.read(held, restartedUnder: false, now: now) }
                    mine[port] = first
                    continue
                }
                if opened, seen.held == nil || seen.isAway { seen.held = mineNow }
                let fresh = freshStarts[phone.id].flatMap { now.timeIntervalSince($0) <= freshWindow ? $0 : nil }
                let isNewStay = seen.isAway || seen.pid != pid
                let restartedUnder = seen.pid != pid && now.timeIntervalSince(seen.seen) <= reattachWindow
                if let fresh {
                    seen.needsReload = false
                    seen.shortSince = nil
                    // The app was started anew (an install, Restart App), most often between two readings, so it is
                    // never seen away: its stay begins no earlier than that start.
                    seen.since = max(seen.since, fresh)
                    // What the new app holds, once it holds a live app's count: the old app's are all gone.
                    if let opened = connections[phone.id]?[port], opened.count >= liveConnections { seen.held = opened }
                } else if let held = connections[phone.id]?[port] {
                    seen.read(held, restartedUnder: restartedUnder, now: now)
                } else if restartedUnder {
                    seen.needsReload = true
                }
                // While it runs stale code, the branch it loaded that code from stays; otherwise it follows the server
                // (Fast Refresh carries a branch switched under a running server to the app).
                if !seen.needsReload { seen.branch = branches[port] ?? seen.branch }
                if isNewStay { seen.since = now }
                seen.pid = pid
                seen.isAway = false
                seen.seen = now
                mine[port] = seen
            }
            next[phone.id] = mine
        }
        for (id, ports) in next {
            let kept = ports.filter { now.timeIntervalSince($0.value.seen) <= presenceKeep }
            next[id] = kept.isEmpty ? nil : kept
        }
        return next
    }

    /// Of the ports a phone is live on, the one it most recently arrived on: an app listed by two servers has moved to
    /// the newer one, and the older one has not dropped it yet. A port it was never seen arriving on counts as
    /// oldest; on a tie, the lowest port.
    nonisolated static func freshestPort(_ ports: [Int], presence: [Int: Presence]) -> Int? {
        ports.max { a, b in
            let sa = presence[a]?.since ?? .distantPast, sb = presence[b]?.since ?? .distantPast
            return sa != sb ? sa < sb : a > b
        }
    }

    /// An iPhone or iPad names itself to a server only by its kind, so with two of a kind in reach an app of that kind
    /// could be either's: only a port where an app id learned for this phone lists counts as live. Android phones
    /// name their model, and one alone of its kind needs no telling apart.
    nonisolated static func onlyTellable(
        _ ports: [Int], phone: Phone, phones: [Phone], targetsByPort: [Int: [MetroTarget]], known: [String: String]
    ) -> [Int] {
        guard phone.kind != .android, phones.filter({ $0.kind == phone.kind && $0.link != .off }).count > 1 else { return ports }
        return ports.filter { port in (targetsByPort[port] ?? []).contains { known[$0.id] == phone.id } }
    }

    /// Clears what Niche itself has just put right: every server of `phoneID` after Niche restarted the app on it.
    nonisolated static func settled(
        _ presence: [String: [Int: Presence]], phoneID: String
    ) -> [String: [Int: Presence]] {
        guard let ports = presence[phoneID] else { return presence }
        var next = presence
        for key in ports.keys {
            next[phoneID]?[key]?.needsReload = false
            next[phoneID]?[key]?.shortSince = nil
        }
        return next
    }
}
