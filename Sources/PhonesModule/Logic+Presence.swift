import Foundation

// What the readings remember of each phone on each app server from one round to the next, for what one reading
// cannot see: the server restarting under an app that stayed open. The app then attaches to the new process again,
// and lists there, but its Fast Refresh socket never reconnects, so saved changes stop reaching it.
//
// A phone that left a server's list and came back without Niche restarting it may have lost Fast Refresh the same
// way, or may not: that is only a hint, which makes Restart App stand out and changes nothing the row says.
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
    /// The last reading that listed it.
    var seen: Date
    /// The server's last fresh answer left it out, or nothing listens on the port any more.
    var isAway = false
    /// Certain: the server process changed while the app stayed open, so Fast Refresh no longer reaches it.
    var needsReload = false
    /// A hint: it left the list and came back without Niche restarting it (or after a restart too long ago to call
    /// certain). Fast Refresh may be gone.
    var cameBack = false
    /// The server's branch when the app last loaded its code from it: what it runs while `needsReload` holds.
    var branch: String?

    init(pid: Int32, at date: Date, branch: String? = nil) { self.pid = pid; since = date; seen = date; self.branch = branch }

    /// What is worth reading back after a restart of Niche: only what was seen within `PhonesLogic.presenceKeep`.
    static func kept(_ map: [String: [Int: Presence]], now: Date) -> [String: [Int: Presence]] {
        map.compactMapValues { ports in
            let kept = ports.filter { now.timeIntervalSince($0.value.seen) <= PhonesLogic.presenceKeep }
            return kept.isEmpty ? nil : kept
        }
    }

    /// Alike but for when each was last seen: a round that changed nothing else.
    static func sameButSightings(_ a: [String: [Int: Presence]], _ b: [String: [Int: Presence]]) -> Bool {
        func unseen(_ map: [String: [Int: Presence]]) -> [String: [Int: Presence]] {
            map.mapValues { $0.mapValues { var p = $0; p.seen = .distantPast; return p } }
        }
        return unseen(a) == unseen(b)
    }
}

extension Phone {
    /// Clears what Niche has just put right on it: `needsReload` and `cameBack`.
    mutating func settle() {
        needsReload = false
        cameBack = false
    }
}

extension PhonesLogic {
    /// An app back on a restarted server within this long of its last sighting stayed open through the restart. After
    /// longer it may have been opened anew, which nothing here can tell, so the restart is not held against it.
    static let reattachWindow: TimeInterval = 300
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
    nonisolated static func presence(
        _ previous: [String: [Int: Presence]], phones: [Phone], answered: [Int: [MetroTarget]], listeners: [Int: Int32],
        known: [String: String], freshStarts: [String: Date], now: Date, branches: [Int: String] = [:]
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
                guard isLive(phone, targets: targets, known: known) else {
                    mine[port]?.isAway = true
                    continue
                }
                guard var seen = mine[port] else {
                    mine[port] = Presence(pid: pid, at: now, branch: branches[port])
                    continue
                }
                let fresh = freshStarts[phone.id].flatMap { now.timeIntervalSince($0) <= freshWindow ? $0 : nil }
                let isNewStay = seen.isAway || seen.pid != pid
                if let fresh {
                    seen.needsReload = false
                    seen.cameBack = false
                    // The app was started anew (an install, Restart App), most often between two readings, so it is
                    // never seen away: its stay begins no earlier than that start.
                    seen.since = max(seen.since, fresh)
                } else if seen.pid != pid, now.timeIntervalSince(seen.seen) <= reattachWindow {
                    seen.needsReload = true
                } else if isNewStay {
                    // Back on the very process it was stale on stays stale: a reload by hand looks the same as a phone
                    // locked a while, and a warning no longer true is better than a missed one.
                    seen.cameBack = true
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
            next[phoneID]?[key]?.cameBack = false
        }
        return next
    }
}
