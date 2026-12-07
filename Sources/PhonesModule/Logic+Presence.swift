import Foundation

// What the readings remember of each phone on each app server from one round to the next, for what one reading
// cannot see: the server restarting under an app that stayed open. The app then attaches to the new process again,
// and lists there, but its Fast Refresh socket never reconnects, so saved changes stop reaching it.
//
// A phone that left a server's list and came back without Niche restarting it may have lost Fast Refresh the same
// way, or may not: that is only a hint, which makes Reload stand out and changes nothing the row says.
//
// Only a server's fresh answer says whether a phone is on it: a server that missed this round's answer (bundling,
// say) says nothing, and its remembered list is not a sighting.

/// One phone on one app server, as the readings have seen it.
struct Presence: Sendable, Equatable {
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

    init(pid: Int32, at date: Date) { self.pid = pid; since = date; seen = date }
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
    /// For this long after Niche restarts the app on a phone, reloads its server, or a build installs to it, the app
    /// arriving anywhere is a fresh start: the launch, and the wait for the app, both fit in it.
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
    ///   - reloads: port → when Niche's last reload of that server was taken.
    nonisolated static func presence(
        _ previous: [String: [Int: Presence]], phones: [Phone], answered: [Int: [MetroTarget]], listeners: [Int: Int32],
        known: [String: String], freshStarts: [String: Date], reloads: [Int: Date], now: Date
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
                    mine[port] = Presence(pid: pid, at: now)
                    continue
                }
                let fresh = [freshStarts[phone.id], reloads[port]].compactMap(\.self).max()
                let isFresh = fresh.map { now.timeIntervalSince($0) <= freshWindow } ?? false
                let isNewStay = seen.isAway || seen.pid != pid
                if isFresh {
                    seen.needsReload = false
                    seen.cameBack = false
                } else if seen.pid != pid, now.timeIntervalSince(seen.seen) <= reattachWindow {
                    seen.needsReload = true
                } else if isNewStay {
                    seen.cameBack = true
                }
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

    /// Clears what Niche itself has just put right: every phone on `port` after its server took a reload, or every
    /// server of `phoneID` after Niche restarted the app on it.
    nonisolated static func settled(_ presence: [String: [Int: Presence]], port: Int? = nil, phoneID: String? = nil) -> [String: [Int: Presence]] {
        var next = presence
        for (id, ports) in presence where phoneID == nil || id == phoneID {
            for key in ports.keys where port == nil || key == port {
                next[id]?[key]?.needsReload = false
                next[id]?[key]?.cameBack = false
            }
        }
        return next
    }
}
