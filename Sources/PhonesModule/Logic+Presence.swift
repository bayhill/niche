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
    /// The connections it held while live, by `appConnections`' names: followed while one of them stays open. On
    /// Android one that reconnects is taken in, and it is `nil` until the app has been seen with a live app's count
    /// of them (an unlisted Android app: adb's two, `unlistedAndroidConnections`): only then does losing them mean
    /// anything (an app that never opens Fast Refresh's would always look out of date). On an iPhone or iPad it is
    /// what the app held when first seen or when it last loaded, and only shrinks (`follow`).
    var held: Set<String>?
    /// Since when none it held is open and it has fewer than a live app's, while read.
    var shortSince: Date?
    /// Since when it has held a live app's count of connections, while read.
    var fullSince: Date?
    /// The last round that could read its connections: kept by what it held, it is kept through rounds that can't
    /// for `PhonesLogic.keptUnreadFor` at most.
    var connectionsReadAt: Date?
    /// The server's branch when the app last loaded its code from it: what it runs while `needsReload` holds.
    var branch: String?
    /// An iPhone or iPad app's page ids (`MetroTarget.pages`) while it was live, kept as they were once it stopped
    /// being: a page id not among them since is a reload.
    var pages: Set<String>?
    /// An iPhone or iPad app waiting for a sign that it loaded: since when each connection it holds has been open.
    var waitingSince: [String: Date]?
    /// The round each connection it holds now was first seen in: one first seen after a build for its platform is
    /// the load's.
    var opened: [String: Date]?
    /// An iPhone or iPad app: when a load was last seen (a build, a reload, Niche's restart), until its count of
    /// connections once loaded is learned.
    var loadedAt: Date?
    /// The start by Niche (`freshStarts`) last taken in: each one clears it once, not every round of `freshWindow`.
    var freshAt: Date?
    /// When it was last seen leaving (`isAway` set).
    var leftAt: Date?
    /// An iPhone or iPad app: how many connections it held `outlastsDownloads` after a load, while live. A relaunch the
    /// readings missed shows by at least this many (and never fewer than `liveConnections`).
    var liveCount: Int?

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
    ///
    /// `liveCount` is a live app's count there: `PhonesLogic.liveConnections`, or for an Android app the server does
    /// not list, `PhonesLogic.unlistedAndroidConnections`. That smaller count is what the app comes back with after a
    /// restart under it too, so it never says opened anew: only holding for `liveAgainAfter` does.
    mutating func read(
        _ connections: Set<String>, restartedUnder: Bool, now: Date, liveCount: Int = PhonesLogic.liveConnections
    ) {
        let full = connections.count >= liveCount
        let saysOpenedAnew = restartedUnder && liveCount >= PhonesLogic.liveConnections
        if full { fullSince = fullSince ?? now } else { fullSince = nil }
        if needsReload {
            guard full, saysOpenedAnew || now.timeIntervalSince(fullSince ?? now) >= PhonesLogic.liveAgainAfter else { return }
            needsReload = false
            shortSince = nil
            held = connections
            return
        }
        let survives = !(held ?? []).isDisjoint(with: connections)
        if survives || (full && (!restartedUnder || saysOpenedAnew)) {
            shortSince = nil
            if held != nil || full { held = connections }
            return
        }
        // Never seen holding a live app's count, so nothing to follow: a restart under it is out of date, as without
        // connections.
        guard held != nil else {
            if restartedUnder { markOutOfDate(full: full, now: now) }
            return
        }
        let since = shortSince ?? now
        shortSince = since
        if restartedUnder || now.timeIntervalSince(since) >= PhonesLogic.outOfDateAfter { markOutOfDate(full: full, now: now) }
    }

    /// One round's reading of a live iPhone or iPad app's connections. What it holds of its last load is followed
    /// while one of them stays open, and only ever shrinks: a connection that opens later is a download or a reconnect,
    /// never proof of a load (an app back after a lock or a server restart reconnects all but Fast Refresh's, and its
    /// short HTTP connections can make up a live app's count). None of them open for `outOfDateAfter` is out of date.
    mutating func follow(_ connections: Set<String>, now: Date) {
        guard let held, !held.isEmpty else {
            // Seen with none at first: what it holds when it first has some is where following starts.
            if !connections.isEmpty { self.held = connections }
            return
        }
        let still = held.intersection(connections)
        if !still.isEmpty {
            self.held = still
            shortSince = nil
            return
        }
        let since = shortSince ?? now
        shortSince = since
        if now.timeIntervalSince(since) >= PhonesLogic.outOfDateAfter { markOutOfDate(full: false, now: now) }
    }

    /// Out of date from now: the wait to be live again counts from here, not from a count held before.
    /// Seen gone: away, and since when, if it wasn't already.
    mutating func leave(at now: Date) {
        if !isAway { leftAt = now }
        isAway = true
    }

    mutating func markOutOfDate(full: Bool, now: Date) {
        needsReload = true
        shortSince = nil
        fullSince = full ? now : nil
    }

    /// What is worth reading back after a restart of Niche: only what was seen within `PhonesLogic.presenceKeep`,
    /// with the times its connections were counted from let go: they count from the first reading after it.
    static func kept(_ map: [String: [Int: Presence]], now: Date) -> [String: [Int: Presence]] {
        map.compactMapValues { ports in
            let kept = ports.filter { now.timeIntervalSince($0.value.seen) <= PhonesLogic.presenceKeep }
                .mapValues { p in
                    var p = p
                    p.shortSince = nil; p.fullSince = nil; p.waitingSince = nil; p.opened = nil
                    return p
                }
            return kept.isEmpty ? nil : kept
        }
    }

    /// Alike but for when each was last seen, its timers, and which connections it holds while one of `b`'s is still
    /// among them: a round that changed nothing a restart of Niche needs at once. Held connections that have all
    /// changed since `b` (the copy on disk) do need it, or the app read back is followed by connections it no longer
    /// has, and taken for out of date.
    static func sameButSightings(_ a: [String: [Int: Presence]], _ b: [String: [Int: Presence]]) -> Bool {
        func blank(_ p: Presence) -> Presence {
            var p = p
            p.seen = .distantPast
            p.held = nil
            p.shortSince = nil
            p.fullSince = nil
            p.connectionsReadAt = nil
            p.waitingSince = nil
            p.opened = nil
            p.loadedAt = nil
            return p
        }
        guard Set(a.keys) == Set(b.keys) else { return false }
        for (phoneID, ports) in a {
            guard let other = b[phoneID], Set(ports.keys) == Set(other.keys) else { return false }
            for (port, p) in ports {
                guard let q = other[port], blank(p) == blank(q) else { return false }
                switch (p.held, q.held) {
                case (nil, nil): continue
                case let (now?, then?) where now == then || !now.isDisjoint(with: then): continue
                default: return false
                }
            }
        }
        return true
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
    /// After a start by Niche, how long the new app's connections are taken as its own as they open: two slow rounds.
    static let adoptAfterStart: TimeInterval = 30
    /// How long an app kept by the connections it held stays kept while they can't be read (`lsof` timing out in a
    /// long build): a closed app is not taken for live for longer than this.
    static let keptUnreadFor: TimeInterval = 60
    /// An iPhone or iPad app waiting for a sign that it loaded: this many of its connections each open this long are a
    /// live app's, for a load the readings missed (a relaunch by hand). A load's downloads close within 40 s.
    static let outlastsDownloads: TimeInterval = 50
    /// A build for a phone's platform on its server stays a sign of its load this long: the load's connections open
    /// a few seconds after the build, and the rounds it sets off come within it.
    static let loadWindow: TimeInterval = 15
    /// What a server sends over one connection for it to be a load's download (Phoenix's code is 24 MB; a live
    /// app's other connections carry well under 1 MB).
    static let downloadBytes = 1_000_000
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
    ///   - builds: port → platform ("ios", "android") → when its server last finished building an app bundle for it
    ///     (Metro's `/events`). Within `loadWindow`, a phone of that platform holding a connection first seen since
    ///     then has loaded: live, at once.
    nonisolated static func presence(
        _ previous: [String: [Int: Presence]], phones: [Phone], answered: [Int: [MetroTarget]], listeners: [Int: Int32],
        known: [String: String], freshStarts: [String: Date], now: Date, branches: [Int: String] = [:],
        connections: [String: [Int: Set<String>]] = [:], connectionsRead: Bool = true, builds: [Int: [String: Date]] = [:],
        downloads: [Int: Set<String>] = [:]
    ) -> [String: [Int: Presence]] {
        var next = previous
        // One build is one load: when two phones of its platform could each claim it (one reloaded as the other
        // reconnected, stale), neither may, and the slower signs decide. A phone of it listed there whose connections
        // can't be counted could be the one that loaded, so it counts as a claim too, as does an app the server lists
        // that is no phone's in reach (a Simulator, an emulator, a device that isn't paired).
        var claims: [Int: [String: Int]] = [:]
        for (port, platforms) in builds {
            for target in answered[port] ?? [] where !phones.contains(where: { isLive($0, targets: [target], known: known) }) {
                let platform = TextPattern.matches(#" - [0-9.]+ - API [0-9]+$"#, target.name) ? "android" : "ios"
                if platforms[platform] != nil { claims[port, default: [:]][platform, default: 0] += 1 }
            }
        }
        for phone in phones where phone.link != .off {
            for (port, platforms) in builds where platforms[platform(of: phone)] != nil {
                let unknown = connections[phone.id]?[port] == nil && isLive(phone, targets: answered[port] ?? [], known: known)
                if unknown || claimsBuild(phone, port: port, previous: previous, connections: connections, builds: builds, now: now) {
                    claims[port, default: [:]][platform(of: phone), default: 0] += 1
                }
            }
        }
        for phone in phones where phone.link == .off {
            // Out of reach: a list without it says it left; a list with an app like it says nothing, as that may be
            // another phone's.
            for (port, targets) in answered where !isLive(phone, targets: targets, known: known) {
                next[phone.id]?[port]?.leave(at: now)
            }
        }
        for phone in phones where phone.link != .off {
            var mine = previous[phone.id] ?? [:]
            for port in Set(mine.keys).union(answered.keys) {
                guard let targets = answered[port], let pid = listeners[port] else {
                    // Nothing listens there any more: away. A server that only missed this answer says nothing.
                    if listeners[port] == nil { mine[port]?.leave(at: now) }
                    continue
                }
                // Listed, or kept: no longer listed (a locked Android phone's debugger connection drops for minutes,
                // and a reload doesn't bring it back), yet still holding a connection it held while live here, so
                // changes still reach it. An Android phone's connections are its own (adb's, while it is the one in
                // reach): unlisted, its debugger's is gone, so two left are the messages' and Fast Refresh's, and it is
                // live there, listed or not.
                let listed = isLive(phone, targets: targets, known: known)
                let mineNow = connections[phone.id]?[port] ?? []
                // An Android app's connections named another way this round (adb's ends while it is the one device
                // adb has, its own ends else): the same connections, so what it held is what it holds now.
                if let held = mine[port]?.held, let was = nameForm(held), let now = nameForm(mineNow), was != now {
                    mine[port]?.held = mineNow
                    mine[port]?.opened = nil
                }
                // A round that can't read them says nothing, for a while: past `keptUnreadFor` it no longer keeps
                // the app, nor marks it away, so a round that reads them again can.
                let unreadTooLong = !connectionsRead && mine[port].map { seen in
                    now.timeIntervalSince(seen.connectionsReadAt ?? seen.seen) > keptUnreadFor
                } == true
                let holds = mine[port].map { seen in
                    !seen.isAway && !seen.needsReload
                        && (connectionsRead ? !(seen.held ?? []).isDisjoint(with: mineNow) : seen.held != nil && !unreadTooLong)
                } == true
                let opened = !listed && phone.kind == .android && mineNow.count >= unlistedAndroidConnections
                let kept = !listed && (holds || opened)
                guard listed || kept else {
                    if !unreadTooLong || mine[port]?.held == nil { mine[port]?.leave(at: now) }
                    continue
                }
                // An iPhone or iPad whose connections are counted this round: a sign of a load, not a count of
                // connections, makes it live again (`follow`).
                let apple = phone.kind != .android ? connections[phone.id]?[port] : nil
                // An Android phone whose connections are adb's, on a server whose downloads were read: which of them
                // carried a load's code (`downloads`). Its count of connections can't tell live from stale (a stale
                // app back after a server restart held a live one's three for half a minute, a locked live one holds
                // two), so where this can be read, a download is the sign of a load.
                let bytes: Set<String>? = phone.kind == .android
                    ? connections[phone.id]?[port].flatMap { held in held.allSatisfy { $0.hasPrefix("adb ") } ? downloads[port] : nil }
                    : nil
                let fresh = freshStarts[phone.id].flatMap { now.timeIntervalSince($0) <= freshWindow ? $0 : nil }
                let pagesNow = pages(of: phone, in: targets, known: known, phones: phones)
                guard var seen = mine[port] else {
                    var first = Presence(pid: pid, at: now, branch: branches[port])
                    if opened { first.held = mineNow }
                    if connectionsRead { first.connectionsReadAt = now }
                    if let counted = connections[phone.id]?[port] {
                        first.opened = Dictionary(uniqueKeysWithValues: counted.map { ($0, now) })
                    }
                    if phone.kind != .android {
                        // Never seen before (or not for `presenceKeep`): nothing tells what it loaded, and an app
                        // left stale overnight comes back like a live one. Live only on a sign of a load now (Niche
                        // started it, or a build came with a connection of its); else out of date until one shows,
                        // or until it holds a loaded app's count past the downloads.
                        if let apple, !apple.isEmpty { first.held = apple }
                        first.pages = pagesNow
                        let built = claimsBuild(phone, port: port, previous: previous, connections: connections, builds: builds, now: now)
                            && claims[port]?[platform(of: phone)] == 1
                        if fresh != nil || built {
                            first.loadedAt = fresh ?? now
                            first.freshAt = fresh
                        } else {
                            first.markOutOfDate(full: false, now: now)
                            if let apple { first.waitingSince = Dictionary(uniqueKeysWithValues: apple.map { ($0, now) }) }
                        }
                    } else if let held = connections[phone.id]?[port] {
                        // Never seen before: live only on a sign of a load, as for an iPhone. Where downloads can't be
                        // read (two devices on adb), a live app's count held past `liveAgainAfter` is the guess.
                        let built = claimsBuild(phone, port: port, previous: previous, connections: connections, builds: builds, now: now)
                            && claims[port]?[platform(of: phone)] == 1
                        let liveCount = opened ? unlistedAndroidConnections : liveConnections
                        if let bytes {
                            first.held = held
                            if fresh == nil, !built, held.isDisjoint(with: bytes) { first.markOutOfDate(full: false, now: now) }
                        } else {
                            first.read(held, restartedUnder: false, now: now, liveCount: liveCount)
                            if fresh == nil, !built { first.markOutOfDate(full: held.count >= liveCount, now: now) }
                        }
                    }
                    mine[port] = first
                    continue
                }
                let restartedUnder = seen.pid != pid && now.timeIntervalSince(seen.seen) <= reattachWindow
                // What an unlisted Android app holds is followed from here; not across a restart under it, where what
                // it comes back with says nothing of a load.
                if opened, !restartedUnder, bytes == nil, seen.held == nil || seen.isAway { seen.held = mineNow }
                let isNewStay = seen.isAway || seen.pid != pid
                // A build for its platform on this server, with a connection of its first seen since: its load.
                let counted = connections[phone.id]?[port]
                let openedBefore = seen.opened ?? [:]
                if let counted { seen.opened = Dictionary(uniqueKeysWithValues: counted.map { ($0, openedBefore[$0] ?? now) }) }
                let loaded = claimsBuild(phone, port: port, previous: previous, connections: connections, builds: builds, now: now)
                    && claims[port]?[platform(of: phone)] == 1
                // A start by Niche clears it once; and again for the app that comes back right after it, as the old
                // one is often seen gone in between (not for one back under a new server process: that is a restart).
                let backFromStart = isNewStay && seen.pid == pid && fresh.map { start in
                    seen.leftAt.map { (start...start.addingTimeInterval(adoptAfterStart)).contains($0) } == true
                } == true
                if let fresh, fresh != seen.freshAt || backFromStart {
                    seen.freshAt = fresh
                    seen.needsReload = false
                    seen.shortSince = nil
                    // The app was started anew (an install, Restart App), most often between two readings, so it is
                    // never seen away: its stay begins no earlier than that start.
                    seen.since = max(seen.since, fresh)
                    if let apple {
                        // What the new app holds: the old app's are all gone.
                        if !apple.isEmpty { seen.held = apple }
                        if !pagesNow.isEmpty { seen.pages = pagesNow }
                        seen.waitingSince = nil
                        seen.loadedAt = fresh
                    } else if let opened = connections[phone.id]?[port], opened.count >= liveConnections {
                        // What the new app holds, once it holds a live app's count: the old app's are all gone.
                        seen.held = opened
                    }
                } else if loaded, let counted {
                    seen.needsReload = false
                    seen.shortSince = nil
                    seen.fullSince = nil
                    seen.held = counted
                    if apple != nil {
                        seen.pages = (seen.pages ?? []).union(pagesNow)
                        seen.waitingSince = nil
                        seen.loadedAt = now
                    }
                } else if let apple {
                    if seen.needsReload || isNewStay {
                        // Back after it was away (a lock, the app in the background) or under a new server process,
                        // or out of date: its Fast Refresh connection never comes back by itself, whatever it
                        // reconnects. Live again only on a sign of a load: a page id it never had while live (a
                        // reload), or a live app's count of connections each open longer than a load's downloads (a
                        // relaunch the readings missed).
                        let reloaded = seen.pages.map { !$0.isEmpty && !pagesNow.isSubset(of: $0) } ?? false
                        let waiting = Dictionary(uniqueKeysWithValues: apple.map { ($0, seen.waitingSince?[$0] ?? now) })
                        let settled = waiting.values.filter { now.timeIntervalSince($0) >= outlastsDownloads }.count
                            >= max(liveConnections, seen.liveCount ?? 0)
                        if reloaded || settled {
                            seen.needsReload = false
                            seen.shortSince = nil
                            seen.held = apple
                            seen.pages = pagesNow
                            seen.waitingSince = nil
                            // Only a reload is a sign to learn from: a count that settled is itself a guess.
                            seen.loadedAt = reloaded ? now : nil
                        } else {
                            if !seen.needsReload { seen.markOutOfDate(full: false, now: now) }
                            seen.waitingSince = waiting
                        }
                    } else {
                        // Just started by Niche: what the new app opens in its first moments is its own, though the
                        // round that took the start in may have seen only the old app's. Only then: a lock or a
                        // restart later in `freshWindow` brings back connections that say nothing of a load.
                        if let start = seen.freshAt, now.timeIntervalSince(start) <= freshWindow, let opened = seen.opened {
                            let new = apple.filter { (start...start.addingTimeInterval(adoptAfterStart)).contains(opened[$0] ?? now) }
                            if !new.isEmpty { seen.held = (seen.held ?? []).union(new) }
                        }
                        seen.follow(apple, now: now)
                        if seen.needsReload { seen.waitingSince = Dictionary(uniqueKeysWithValues: apple.map { ($0, now) }) }
                        else { seen.pages = (seen.pages ?? []).union(pagesNow) }
                        // Once a load's downloads are done, what it holds is what this app holds while live.
                        if !seen.needsReload, let loadedAt = seen.loadedAt, now.timeIntervalSince(loadedAt) >= outlastsDownloads {
                            if !apple.isEmpty { seen.liveCount = apple.count }
                            seen.loadedAt = nil
                        }
                    }
                } else if phone.kind != .android, counted == nil {
                    // An iPhone or iPad whose connections can't be counted this round: only a page id it never had
                    // says it loaded. Back from away or under a new server process, whether its Fast Refresh came back
                    // can't be told, and an iPhone's doesn't: out of date.
                    if let was = seen.pages, !was.isEmpty, !pagesNow.isSubset(of: was) {
                        seen.needsReload = false
                        seen.shortSince = nil
                        seen.pages = pagesNow
                    } else if isNewStay || restartedUnder {
                        if !seen.needsReload { seen.markOutOfDate(full: false, now: now) }
                    } else if !seen.needsReload {
                        seen.pages = (seen.pages ?? []).union(pagesNow)
                    }
                } else if let bytes, let counted {
                    // An Android app whose downloads can be read: a connection it didn't hold before that carried a
                    // load's code is its load (a reload, a relaunch, a start by Niche), and only that makes it live
                    // again. Back from away or under a new server process without one, it reconnected stale. Live, it
                    // stays live while one connection it held stays open (Fast Refresh's outlasts a lock).
                    if !counted.intersection(bytes).subtracting(seen.held ?? []).isEmpty {
                        seen.needsReload = false
                        seen.shortSince = nil
                        seen.fullSince = nil
                        seen.held = counted
                    } else if seen.needsReload {
                        // Still waiting for a load.
                    } else if isNewStay || restartedUnder {
                        seen.held = counted
                        seen.markOutOfDate(full: false, now: now)
                    } else {
                        seen.follow(counted, now: now)
                    }
                } else if let held = connections[phone.id]?[port] {
                    let liveCount = !listed && phone.kind == .android ? unlistedAndroidConnections : liveConnections
                    seen.read(held, restartedUnder: restartedUnder, now: now, liveCount: liveCount)
                } else if restartedUnder {
                    seen.markOutOfDate(full: false, now: now)
                }
                // While it runs stale code, the branch it loaded that code from stays; otherwise it follows the server
                // (Fast Refresh carries a branch switched under a running server to the app).
                if !seen.needsReload { seen.branch = branches[port] ?? seen.branch }
                if isNewStay { seen.since = now }
                if connectionsRead { seen.connectionsReadAt = now }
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

    /// The page ids of `phone`'s app among `targets`: of the apps learned as its own when there are any, else of one
    /// only it of the phones read could be, out of reach or not (another phone's reload, or a list that still names a
    /// phone gone, must not count as its own).
    nonisolated static func pages(
        of phone: Phone, in targets: [MetroTarget], known: [String: String], phones: [Phone] = []
    ) -> Set<String> {
        let owned = targets.filter { known[$0.id] == phone.id }
        let mine = !owned.isEmpty ? owned : targets.filter { target in
            known[target.id] == nil && isLive(phone, targets: [target], known: known)
                && !phones.contains { $0.id != phone.id && isLive($0, targets: [target], known: known) }
        }
        return mine.reduce(into: []) { $0.formUnion($1.pages) }
    }

    /// Whether a build for `phone`'s platform on `port`, within `loadWindow`, came with a connection of its first
    /// seen since: its load, if no other phone of that platform could claim the same build.
    nonisolated static func claimsBuild(
        _ phone: Phone, port: Int, previous: [String: [Int: Presence]], connections: [String: [Int: Set<String>]],
        builds: [Int: [String: Date]], now: Date
    ) -> Bool {
        guard let built = builds[port]?[platform(of: phone)], now.timeIntervalSince(built) <= loadWindow,
              let counted = connections[phone.id]?[port] else { return false }
        let before = previous[phone.id]?[port]?.opened ?? [:]
        return counted.contains { (before[$0] ?? now) >= built }
    }

    /// How an Android app's connections are named: "adb" (adb's ends) or "ss" (the phone's own), when all are named
    /// one way.
    nonisolated static func nameForm(_ names: Set<String>) -> String? {
        guard let first = names.first?.split(separator: " ").first.map(String.init), first == "adb" || first == "ss",
              names.allSatisfy({ $0.hasPrefix(first + " ") }) else { return nil }
        return first
    }

    /// The platform Metro builds an app for on this phone.
    nonisolated static func platform(of phone: Phone) -> String { phone.kind == .android ? "android" : "ios" }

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
