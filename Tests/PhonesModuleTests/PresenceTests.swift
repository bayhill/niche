import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

// What the readings remember of a phone on a server between rounds: a server that restarted under an open app.

private let iPhone = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "U1", link: .cable)
/// An Android phone under the same id, for what is Android's alone.
private let droid = Phone(name: "Pixel 8", kind: .android, id: "U1", link: .cable)
private let onIt = [MetroTarget(name: "iPhone", id: "abc")]
private let iPhoneLive = #"[{"deviceName":"iPhone","id":"abc-1","reactNative":{"logicalDeviceId":"abc"}}]"#
private let udid = "00008130-0019A4E23C58802E"

@Suite("Phones logic: presence between readings")
struct PresenceTests {
    let start = Date(timeIntervalSince1970: 1_764_763_200)

    /// One round: the phone (the iPhone unless said) listed (or not) by an answer from `pid` on 8081, with its app's
    /// `pages`; `pid` nil means nothing listens there.
    private func round(
        _ previous: [String: [Int: Presence]], phone: Phone = iPhone, pid: Int32?, listed: Bool = true, answered: Bool = true,
        at seconds: TimeInterval, fresh: [String: Date] = [:], connections: [Int]? = nil, pages: Set<String> = [],
        built: (platform: String, at: TimeInterval)? = nil, sawStart: Bool = true, readAt: TimeInterval? = nil
    ) -> [String: [Int: Presence]] {
        // A first round is of an app Niche saw start a minute before (else an iPhone's is out of date until a sign of
        // a load), unless the test says otherwise.
        var fresh = fresh
        if previous.isEmpty, sawStart, fresh.isEmpty { fresh = ["U1": start.addingTimeInterval(-60)] }
        let listeners = pid.map { [8081: $0] } ?? [:]
        let app = phone.kind == .android
            ? MetroTarget(name: "Pixel 8 - 14 - API 34", id: "px", pages: pages) : MetroTarget(name: "iPhone", id: "abc", pages: pages)
        let answers: [Int: [MetroTarget]] = pid != nil && answered ? [8081: listed ? [app] : []] : [:]
        return PhonesLogic.presence(
            previous, phones: [phone], answered: answers, listeners: listeners, known: [:], freshStarts: fresh,
            now: start.addingTimeInterval(seconds), connections: connections.map { ["U1": [8081: Set($0.map { "c\($0)" })]] } ?? [:],
            connectionsRead: connections != nil,
            builds: built.map { [8081: [$0.platform: start.addingTimeInterval($0.at)]] } ?? [:],
            readAt: readAt.map { start.addingTimeInterval($0) }
        )
    }

    private func needsReload(_ p: [String: [Int: Presence]]) -> Bool? { p["U1"]?[8081]?.needsReload }

    /// A round on a server whose branch is `branch`.
    private func round(_ previous: [String: [Int: Presence]], pid: Int32, branch: String, listed: Bool = true, at seconds: TimeInterval)
        -> [String: [Int: Presence]] {
        PhonesLogic.presence(
            previous, phones: [iPhone], answered: [8081: listed ? onIt : []], listeners: [8081: pid], known: [:],
            freshStarts: previous.isEmpty ? ["U1": start.addingTimeInterval(-60)] : [:], now: start.addingTimeInterval(seconds),
            branches: [8081: branch]
        )
    }

    /// Back from another branch: the app still runs the code of the branch it loaded, and that is kept until it reloads.
    @Test func aServerBackOnAnotherBranchKeepsTheBranchTheAppRuns() {
        var p = round([:], pid: 1, branch: "main", at: 0)
        p = round(p, pid: 1, branch: "main", at: 3)
        p = round(p, pid: 2, branch: "login-colours", at: 6)
        #expect(needsReload(p) == true && p["U1"]?[8081]?.branch == "main")
        p = round(p, pid: 2, branch: "login-colours", at: 9)
        #expect(p["U1"]?[8081]?.branch == "main", "still stale, still the old code")
    }

    /// A branch switched under a running server reaches the app by Fast Refresh: the branch follows.
    @Test func aBranchSwitchedUnderARunningServerFollows() {
        var p = round([:], pid: 1, branch: "main", at: 0)
        p = round(p, pid: 1, branch: "login-colours", at: 3)
        #expect(needsReload(p) == false && p["U1"]?[8081]?.branch == "login-colours")
    }

    /// Back on the very process it was stale on: a reload by hand, or a phone locked a while, which look the same. It
    /// stays stale until Niche or a build restarts the app.
    @Test func backOnTheStaleProcessStaysStale() {
        var p = round([:], pid: 1, branch: "main", at: 0)
        p = round(p, pid: 2, branch: "main", at: 3)
        #expect(needsReload(p) == true)
        p = round(p, pid: 2, branch: "main", listed: false, at: 6)
        p = round(p, pid: 2, branch: "main", at: 9)
        #expect(needsReload(p) == true)
    }

    /// An install restarts the app between two readings, so it is never seen away: its stay still begins at the fresh
    /// start, which is what "Live on <phone>" waits for.
    @Test func aFreshStartBeginsAStayEvenUnseen() {
        var p = round([:], pid: 1, at: 0)
        p = round(p, pid: 1, at: 3)
        #expect(p["U1"]?[8081]?.since == start)
        let installed = start.addingTimeInterval(90)
        p = round(p, pid: 1, at: 93, fresh: ["U1": installed])
        #expect(p["U1"]?[8081]?.since == installed && p["U1"]?[8081]?.isAway == false)
        // Once past the window, nothing moves it.
        p = round(p, pid: 1, at: 93 + PhonesLogic.freshWindow + 10, fresh: ["U1": installed])
        #expect(p["U1"]?[8081]?.since == installed)
    }

    /// Read back after a restart of Niche: what was last seen too long ago is forgotten, so it cannot call a phone
    /// back after a long gap.
    @Test func oldPresenceIsNotReadBack() {
        let p = round([:], pid: 1, branch: "main", at: 0)
        #expect(Presence.kept(p, now: start.addingTimeInterval(60)) == p)
        #expect(Presence.kept(p, now: start.addingTimeInterval(PhonesLogic.presenceKeep + 1)).isEmpty)
    }

    /// Kept on disk: what a restart of Niche reads back is what it wrote; only sightings moving on is no change.
    @Test func presenceIsKeptAsWritten() throws {
        let p = round(round([:], pid: 1, branch: "main", at: 0), pid: 2, branch: "dev", at: 3)
        let back = try JSONDecoder().decode([String: [Int: Presence]].self, from: BuildWatchJSON.encode(p))
        #expect(back == p)
        var later = p
        later["U1"]?[8081]?.seen = start.addingTimeInterval(60)
        #expect(Presence.sameButSightings(p, later))
        later["U1"]?[8081]?.needsReload = false
        #expect(!Presence.sameButSightings(p, later))
    }

    /// Two iPhones in reach both name themselves "iPhone": only an app id learned for one says it is that one.
    @Test func twoIPhonesAreLiveOnlyWhereTheirIDsAreKnown() {
        let other = Phone(name: "Bo's iPhone", kind: .iPhone, id: "U2", link: .wifi)
        let targets = [8081: [MetroTarget(name: "iPhone", id: "abc")]]
        #expect(PhonesLogic.onlyTellable([8081], phone: iPhone, phones: [iPhone], targetsByPort: targets, known: [:]) == [8081])
        #expect(PhonesLogic.onlyTellable([8081], phone: iPhone, phones: [iPhone, other], targetsByPort: targets, known: [:]).isEmpty)
        #expect(PhonesLogic.onlyTellable([8081], phone: iPhone, phones: [iPhone, other], targetsByPort: targets, known: ["abc": "U1"]) == [8081])
        var away = other
        away.link = .off
        #expect(PhonesLogic.onlyTellable([8081], phone: iPhone, phones: [iPhone, away], targetsByPort: targets, known: [:]) == [8081])
    }

    @Test func aServerThatRestartsUnderAnOpenAppNeedsAReload() {
        var p = round([:], pid: 100, at: 0)
        p = round(p, pid: 100, at: 3)
        #expect(needsReload(p) == false)
        // A new process on the port, and the app is on it at once.
        p = round(p, pid: 200, at: 6)
        #expect(needsReload(p) == true)
        // It stays so while the app stays.
        p = round(p, pid: 200, at: 9)
        #expect(needsReload(p) == true)
    }

    @Test func aRestartAcrossReadingsWithNothingListeningCountsToo() {
        var p = round([:], pid: 100, at: 0)
        p = round(p, pid: nil, at: 3)
        #expect(p["U1"]?[8081]?.isAway == true)
        // The new process answers before the app is back, then the app reattaches.
        p = round(p, pid: 200, listed: false, at: 6)
        p = round(p, pid: 200, at: 9)
        #expect(needsReload(p) == true)
    }

    @Test func aServerThatOnlyMissedAnAnswerSaysNothing() {
        var p = round([:], pid: 100, at: 0)
        // Bundling: listening, but no answer. Neither away nor back.
        p = round(p, pid: 100, answered: false, at: 3)
        #expect(p["U1"]?[8081]?.isAway == false)
        p = round(p, pid: 100, at: 6)
        #expect(needsReload(p) == false && p["U1"]?[8081]?.since == start)
    }

    /// Uncounted, an Android app back long after its server restarted is not held to that restart.
    @Test func anAppBackLongAfterTheRestartIsNotHeldToIt() {
        var p = round([:], phone: droid, pid: 100, at: 0)
        p = round(p, phone: droid, pid: nil, at: 3)
        p = round(p, phone: droid, pid: 200, at: PhonesLogic.reattachWindow + 10)
        #expect(needsReload(p) == false)
    }

    @Test func anAppNicheJustRestartedStartsAfresh() {
        var p = round([:], pid: 100, at: 0)
        p = round(p, pid: nil, at: 3)
        // Restart App pressed a minute before it came back.
        let restarted = round(p, pid: 200, at: 60, fresh: ["U1": start.addingTimeInterval(1)])
        #expect(needsReload(restarted) == false)
        // A restart of another phone is no excuse.
        #expect(needsReload(round(p, pid: 200, at: 60, fresh: ["U2": start.addingTimeInterval(1)])) == true)
        // A fresh start long before is no excuse either.
        #expect(needsReload(round(p, pid: 200, at: 60, fresh: ["U1": start.addingTimeInterval(-PhonesLogic.freshWindow)])) == true)
        // And a build that has just installed clears what was held.
        let held = round(round(p, pid: 200, at: 6), pid: 200, at: 9)
        #expect(needsReload(held) == true)
        #expect(needsReload(round(held, pid: 200, at: 12, fresh: ["U1": start.addingTimeInterval(11)])) == false)
    }

    @Test func whatNicheRestartsIsSettledAtOnce() {
        var stale = Presence(pid: 1, at: start)
        stale.needsReload = true
        let p = ["U1": [8081: stale, 8082: stale], "U2": [8081: stale]]
        let byPhone = PhonesLogic.settled(p, phoneID: "U1")
        #expect(byPhone["U1"]?.values.allSatisfy { !$0.needsReload } == true && byPhone["U2"]?[8081]?.needsReload == true)
    }

    @Test func aPhoneOutOfReachKeepsWhatWasKnownAndOldSightingsAreForgotten() {
        let p = round([:], pid: 100, at: 0)
        var away = iPhone
        away.link = .off
        let kept = PhonesLogic.presence(p, phones: [away], answered: [:], listeners: [:], known: [:], freshStarts: [:],
                                        now: start.addingTimeInterval(10))
        #expect(kept == p)
        let later = PhonesLogic.presence(p, phones: [], answered: [:], listeners: [:], known: [:], freshStarts: [:],
                                         now: start.addingTimeInterval(PhonesLogic.presenceKeep + 1))
        #expect(later.isEmpty)
    }

    /// Seen for the first time (Niche started after the app, or it was forgotten after `presenceKeep`), with no
    /// sign of a load: a stale app comes back like a live one, so it is out of date until a sign shows. No count of
    /// connections is one, however long it holds: the two that reconnect by themselves beside a request's.
    /// A build that ended while a round ran, with the app's new connection in that round's reading: the connection is
    /// first seen when it was read, after the build, so the next round takes the build as its load.
    @Test func aConnectionIsFirstSeenWhenItWasRead() {
        var p = round([:], pid: 100, at: 0, connections: [1, 2], sawStart: false)
        p = round(p, pid: 100, at: 3, connections: [1, 2])
        #expect(needsReload(p) == true)
        // The round began at 10; the build ended at 11; its reading, at 12, has the reloaded app's new connection.
        p = round(p, pid: 100, at: 10, connections: [1, 2, 4], readAt: 12)
        #expect(p["U1"]?[8081]?.opened?["c4"] == start.addingTimeInterval(12))
        #expect(needsReload(round(p, pid: 100, at: 15, connections: [1, 2, 4], built: ("ios", 11), readAt: 16)) == false)
    }

    /// Each reload adds a page id: only the newest `pagesKept` are kept, those listed now always.
    @Test func pageIdsKeptAreBounded() {
        let many = Set((1...100).map { "abc-\($0)" })
        let kept = PhonesLogic.keptPages(many, ["abc-101", "ui-3"])
        #expect(kept.count == PhonesLogic.pagesKept)
        #expect(kept.isSuperset(of: ["abc-101", "ui-3", "abc-100", "abc-39"]) && !kept.contains("abc-38"))
        #expect(PhonesLogic.keptPages(["abc-1"], ["abc-2"]) == ["abc-1", "abc-2"])
    }

    /// An Android app seen for the first time whose connections can't be counted: nothing can show a load but a start
    /// by Niche, so out of date, as an iPhone is.
    @Test func anAndroidAppSeenFirstUncountedIsOutOfDate() {
        let droid = Phone(name: "Pixel 8", kind: .android, id: "U1", link: .cable)
        #expect(needsReload(round([:], phone: droid, pid: 100, at: 0, sawStart: false)) == true)
        #expect(needsReload(round([:], phone: droid, pid: 100, at: 0)) == false)
    }

    @Test func anIPhoneSeenFirstWithoutALoadIsOutOfDate() {
        let stale = round([:], pid: 100, at: 0, connections: [1, 2], sawStart: false)
        #expect(needsReload(stale) == true)
        #expect(needsReload(round(stale, pid: 100, at: 120, connections: [1, 2])) == true)
        var three = round([:], pid: 100, at: 0, connections: [1, 2, 3], sawStart: false)
        #expect(needsReload(three) == true)
        three = round(three, pid: 100, at: 120, connections: [1, 2, 3])
        #expect(needsReload(three) == true)
        // A build it alone can claim is.
        #expect(needsReload(round(three, pid: 100, at: 126, connections: [1, 2, 3, 4], built: ("ios", 123))) == false)
        // Pages seen for the first time are no reload.
        let firstPages = round(round([:], pid: 100, at: 0, connections: [1, 2], sawStart: false), pid: 100, at: 3, connections: [1, 2], pages: ["abc-2"])
        #expect(needsReload(firstPages) == true)
        // Uncounted: only a reload's page id.
        let uncounted = round([:], pid: 100, at: 0, pages: ["abc-2"], sawStart: false)
        #expect(needsReload(uncounted) == true)
        #expect(needsReload(round(uncounted, pid: 100, at: 3, pages: ["abc-3"])) == false)
        // A build with a connection of its, seen first: loaded.
        #expect(needsReload(round([:], pid: 100, at: 5, connections: [1, 2, 3], built: ("ios", 4), sawStart: false)) == false)
    }

    /// Niche's Restart, or an install, clears the app once. A lock or a server restart later in `freshWindow` brings
    /// back connections that say nothing of a load: out of date, as at any other time.
    @Test func aStartByNicheCountsOnce() {
        let started = ["U1": start.addingTimeInterval(1)]
        var p = round([:], pid: 100, at: 0, connections: [1, 2], sawStart: false)
        p = round(p, pid: 100, at: 3, fresh: started, connections: [1, 2])
        // The new app's connections open after the round that took the start in: they are its own.
        p = round(p, pid: 100, at: 6, fresh: started, connections: [3, 4, 5])
        p = round(p, pid: 100, at: 25, fresh: started, connections: [3, 4, 5])
        #expect(needsReload(p) == false)
        // Locked a minute after: away, then back with the two that reconnect.
        p = round(p, pid: 100, listed: false, at: 60, fresh: started, connections: [])
        p = round(p, pid: 100, at: 70, fresh: started, connections: [6, 7])
        #expect(needsReload(p) == true)
        p = round(p, pid: 100, at: 100, fresh: started, connections: [6, 7])
        #expect(needsReload(p) == true)
        // The old app seen gone between the start and the new one's arrival, with no build to claim: still the start.
        var r = round([:], pid: 100, at: 0, connections: [1, 2, 3])
        let restart = ["U1": start.addingTimeInterval(10)]
        r = round(r, pid: 100, at: 12, fresh: restart, connections: [1, 2, 3])
        r = round(r, pid: 100, listed: false, at: 15, fresh: restart, connections: [])
        r = round(r, pid: 100, at: 18, fresh: restart, connections: [4, 5, 6])
        #expect(needsReload(r) == false)
        r = round(r, pid: 100, at: 40, fresh: restart, connections: [4, 5, 6])
        #expect(needsReload(r) == false)
        // Its server restarted under it within the window: no less out of date.
        var q = round([:], pid: 100, at: 0, fresh: started, connections: [1, 2, 3])
        q = round(q, pid: 200, at: 30, fresh: started, connections: [8, 9])
        q = round(q, pid: 200, at: 50, fresh: started, connections: [8, 9])
        #expect(needsReload(q) == true)
    }

    /// Uncounted, an iPhone app back from away (a lock, the background) may have lost Fast Refresh, as an iPhone's
    /// does: out of date until a page id it never had says it reloaded. Live while it never left.
    @Test func anIPhoneBackUncountedIsOutOfDateUntilItReloads() {
        var p = round([:], pid: 100, at: 0, pages: ["abc-2"])
        p = round(p, pid: 100, at: 3, pages: ["abc-2"])
        #expect(needsReload(p) == false)
        p = round(p, pid: 100, listed: false, at: 6)
        #expect(p["U1"]?[8081]?.isAway == true)
        let back = round(p, pid: 100, at: 9, pages: ["abc-2"])
        #expect(needsReload(back) == true && back["U1"]?[8081]?.since == start.addingTimeInterval(9))
        #expect(needsReload(round(back, pid: 100, at: 12, pages: ["abc-2"])) == true)
        #expect(needsReload(round(back, pid: 100, at: 12, pages: ["abc-3"])) == false)
        // Back under a server process long after the restart: no less out of date.
        let late = round(round(p, pid: nil, at: 7), pid: 200, at: PhonesLogic.reattachWindow + 10, pages: ["abc-2"])
        #expect(needsReload(late) == true)
    }

    // The connections below are named by number: the same number is the same connection, still open.

    /// None of the connections it held open, and fewer than a live app's for `outOfDateAfter`: out of date. Only once
    /// it has been seen with a live app's count.
    @Test func losingEveryConnectionItHeldIsOutOfDate() {
        // A dev server restarted under it in place (the same process seen, as a missed reading would): the two that
        // reconnect come back new.
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3])
        p = round(p, pid: 100, at: 3, connections: [4, 5])
        p = round(p, pid: 100, at: 3 + PhonesLogic.outOfDateAfter - 1, connections: [4, 5])
        #expect(needsReload(p) == false)
        p = round(p, pid: 100, at: 3 + PhonesLogic.outOfDateAfter, connections: [4, 5])
        #expect(needsReload(p) == true)
        // An app never seen with a live app's count (one that opens no Fast Refresh) is never held to it.
        var never = round([:], pid: 100, at: 0, connections: [1, 2])
        never = round(never, pid: 100, at: PhonesLogic.outOfDateAfter + 30, connections: [3, 4])
        #expect(needsReload(never) == false)
    }

    /// A locked Android phone on the cable: one, then both, of the two that reconnect drop for minutes and one comes
    /// back, while Fast Refresh's stays open. Live all through, as the test with a real phone found.
    @Test func keepingOneConnectionItHeldStaysLive() {
        var p = round([:], phone: droid, pid: 100, at: 0, connections: [8, 9, 96, 99, 100])
        p = round(p, phone: droid, pid: 100, at: 33, connections: [8, 9, 99])
        p = round(p, phone: droid, pid: 100, at: 55, connections: [9, 99])
        p = round(p, phone: droid, pid: 100, at: 300, connections: [99])
        p = round(p, phone: droid, pid: 100, at: 380, connections: [99, 541])
        p = round(p, phone: droid, pid: 100, at: 600, connections: [99, 541])
        #expect(needsReload(p) == false)
        // What it holds is followed: the one that came back counts too, once the one it kept goes.
        p = round(p, phone: droid, pid: 100, at: 610, connections: [541, 600])
        p = round(p, phone: droid, pid: 100, at: 610 + PhonesLogic.outOfDateAfter, connections: [541, 600])
        #expect(needsReload(p) == false)
    }

    /// No longer listed, yet holding a connection it held while live: kept there, not away. Once none is open, away.
    @Test func anUnlistedAppHoldingItsConnectionIsKept() {
        func away(_ p: [String: [Int: Presence]]) -> Bool? { p["U1"]?[8081]?.isAway }
        // A locked Android phone, as a real one was.
        var p = round([:], phone: droid, pid: 100, at: 0, connections: [8, 9, 99])
        p = round(p, phone: droid, pid: 100, listed: false, at: 240, connections: [99])
        #expect(away(p) == false && needsReload(p) == false)
        p = round(p, phone: droid, pid: 100, listed: false, at: 320, connections: [99, 541])
        #expect(away(p) == false)
        p = round(p, phone: droid, pid: 100, listed: false, at: 400, connections: [541])
        #expect(away(p) == false)
        p = round(p, phone: droid, pid: 100, listed: false, at: 500, connections: [])
        #expect(away(p) == true)
        // An iPhone takes in no connection it didn't hold at its load: once those are gone, it is away.
        var phone = round([:], pid: 100, at: 0, connections: [8, 9, 99])
        phone = round(phone, pid: 100, listed: false, at: 320, connections: [99, 541])
        #expect(away(phone) == false)
        phone = round(phone, pid: 100, listed: false, at: 400, connections: [541])
        #expect(away(phone) == true)
    }

    /// An Android phone the server stopped listing, and a reload didn't bring back: adb's connections are its own,
    /// and with the debugger's gone, two are the messages' and Fast Refresh's: live, listed or not. One is not, as
    /// nothing says which it is.
    @Test func anUnlistedAndroidAppWithALiveAppsConnectionsIsLive() {
        let pixel = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable)
        func round(_ previous: [String: [Int: Presence]], at seconds: TimeInterval, _ ids: [Int]) -> [String: [Int: Presence]] {
            PhonesLogic.presence(
                previous, phones: [pixel], answered: [8081: []], listeners: [8081: 100], known: [:],
                freshStarts: previous.isEmpty ? ["P1": start.addingTimeInterval(-60)] : [:],
                now: start.addingTimeInterval(seconds), connections: ["P1": [8081: Set(ids.map { "adb \($0)" })]]
            )
        }
        var p = round([:], at: 0, [627, 662])
        #expect(p["P1"]?[8081]?.isAway == false && p["P1"]?[8081]?.held?.count == 2 && p["P1"]?[8081]?.needsReload == false)
        p = round(p, at: 300, [662])
        #expect(p["P1"]?[8081]?.isAway == false)
        p = round(p, at: 400, [])
        #expect(p["P1"]?[8081]?.isAway == true)
        #expect(round([:], at: 0, [627])["P1"]?[8081] == nil)
    }

    /// An unlisted Android app whose server restarted under it: the two adb connections it comes back with are new,
    /// and say nothing of a load, so it is out of date at once, not taken for an app opened anew, and stays so however
    /// long they hold.
    @Test func anUnlistedAndroidAppIsOutOfDateAfterARestartUntilALoad() {
        let pixel = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable)
        func round(_ previous: [String: [Int: Presence]], pid: Int32?, at seconds: TimeInterval, _ ids: [Int]) -> [String: [Int: Presence]] {
            PhonesLogic.presence(
                previous, phones: [pixel], answered: pid == nil ? [:] : [8081: []], listeners: pid.map { [8081: $0] } ?? [:],
                known: [:], freshStarts: previous.isEmpty ? ["P1": start.addingTimeInterval(-60)] : [:],
                now: start.addingTimeInterval(seconds), connections: ["P1": [8081: Set(ids.map { "adb \($0)" })]]
            )
        }
        var p = round([:], pid: 100, at: 0, [627, 662])
        #expect(p["P1"]?[8081]?.needsReload == false && p["P1"]?[8081]?.isAway == false)
        p = round(p, pid: nil, at: 3, [])
        p = round(p, pid: 200, at: 6, [701, 702])
        #expect(p["P1"]?[8081]?.needsReload == true && p["P1"]?[8081]?.isAway == false)
        p = round(p, pid: 200, at: 120, [701, 702])
        #expect(p["P1"]?[8081]?.needsReload == true)
    }

    /// A phone on Wi‑Fi, locked: it left the list, and came back with only the two that reconnect, new: out of date.
    /// On the cable all three stay open, and it stays live.
    @Test func backFromSleepWithoutFastRefreshIsOutOfDate() {
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3])
        p = round(p, pid: 100, listed: false, at: 30, connections: [])
        #expect(p["U1"]?[8081]?.isAway == true)
        p = round(p, pid: 100, at: 300, connections: [4, 5])
        p = round(p, pid: 100, at: 300 + PhonesLogic.outOfDateAfter, connections: [4, 5])
        #expect(needsReload(p) == true)
        var cable = round([:], pid: 100, at: 0, connections: [1, 2, 3])
        cable = round(cable, pid: 100, at: 60, connections: [1, 2, 3])
        #expect(needsReload(cable) == false)
    }

    /// A server restarted under the app: out of date at once, whatever it reconnects with; a live app's count is no
    /// sign it was opened anew (a stale app back after a restart holds as many).
    @Test func aRestartUnderTheAppIsToldByItsConnections() {
        let p = round([:], phone: droid, pid: 100, at: 0, connections: [1, 2, 3])
        #expect(needsReload(round(p, phone: droid, pid: 200, at: 3, connections: [4, 5])) == true)
        #expect(needsReload(round(p, phone: droid, pid: 200, at: 3, connections: [4, 5, 6])) == true)
        // An iPhone app opened again after the restart reconnects as many: only a sign of a load says it loaded.
        let iPhoneApp = round([:], pid: 100, at: 0, connections: [1, 2, 3])
        #expect(needsReload(round(iPhoneApp, pid: 200, at: 3, connections: [4, 5, 6])) == true)
        // Never seen with a live app's count (Fast Refresh off, say): nothing to follow, so a restart under it is
        // out of date at once, as without connections.
        let short = round([:], pid: 100, at: 0, connections: [1, 2])
        #expect(needsReload(round(short, pid: 200, at: 3, connections: [4, 5])) == true)
    }

    /// Read back after a restart of Niche, the times its connections were counted from start again; and a round that
    /// only changed which connections it holds is no change worth writing at once.
    @Test func connectionTimesStartAgainAfterARestartAndAreNoChangeOfTheirOwn() {
        let live = round([:], phone: droid, pid: 100, at: 0, connections: [1, 2, 3])
        let short = round(live, phone: droid, pid: 100, at: 3, connections: [4, 5])
        #expect(short["U1"]?[8081]?.shortSince != nil)
        let back = Presence.kept(short, now: start.addingTimeInterval(60))
        #expect(back["U1"]?[8081]?.shortSince == nil && back["U1"]?[8081]?.held == short["U1"]?[8081]?.held)
        let moved = round(live, phone: droid, pid: 100, at: 3, connections: [1, 2, 3, 6])
        #expect(moved["U1"]?[8081]?.held != live["U1"]?[8081]?.held)
        #expect(Presence.sameButSightings(moved, live))
        // Every one it held changed since the copy on disk: worth writing at once.
        let anew = round(round(live, phone: droid, pid: 100, at: 3, connections: [3, 7]), phone: droid, pid: 100, at: 6, connections: [7, 8])
        #expect(anew["U1"]?[8081]?.held == ["c7", "c8"])
        #expect(!Presence.sameButSightings(anew, live))
        #expect(!Presence.sameButSightings(
            short, round(short, phone: droid, pid: 100, at: 3 + PhonesLogic.outOfDateAfter, connections: [4, 5])
        ))
        // The page ids an iPhone had while live are no timers.
        var waiting = round(round([:], pid: 100, at: 0, connections: [1, 2, 3], pages: ["abc-2"]), pid: nil, at: 3)
        waiting = round(waiting, pid: 200, at: 6, connections: [4, 5], pages: ["abc-2"])
        #expect(Presence.sameButSightings(waiting, round(waiting, pid: 200, at: 9, connections: [4, 5, 6], pages: ["abc-2"])))
    }

    /// Kept on a server that stopped listing it by a connection it held: a round that could not read the connections
    /// says nothing, so it stays kept, and the next round that reads them follows them again.
    @Test func aKeptAppOutlastsARoundThatCouldNotReadConnections() {
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3])
        p = round(p, pid: 100, listed: false, at: 3, connections: [3])
        #expect(p["U1"]?[8081]?.isAway == false)
        p = round(p, pid: 100, listed: false, at: 6)
        #expect(p["U1"]?[8081]?.isAway == false)
        p = round(p, pid: 100, listed: false, at: 9, connections: [3])
        #expect(p["U1"]?[8081]?.isAway == false)
        p = round(p, pid: 100, listed: false, at: 12, connections: [])
        #expect(p["U1"]?[8081]?.isAway == true)
    }

    /// Kept through rounds that can't read the connections for `keptUnreadFor` at most: then no longer kept, though
    /// not marked away, so the next round that reads them, one still open, keeps it again.
    @Test func aKeptAppIsKeptUnreadForAWhileOnly() {
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3])
        p = round(p, pid: 100, listed: false, at: 3, connections: [3])
        p = round(p, pid: 100, listed: false, at: 3 + PhonesLogic.keptUnreadFor)
        #expect(p["U1"]?[8081]?.seen == start.addingTimeInterval(3 + PhonesLogic.keptUnreadFor), "kept")
        p = round(p, pid: 100, listed: false, at: 3 + PhonesLogic.keptUnreadFor + 3)
        #expect(p["U1"]?[8081]?.seen == start.addingTimeInterval(3 + PhonesLogic.keptUnreadFor), "no longer kept")
        #expect(p["U1"]?[8081]?.isAway == false)
        p = round(p, pid: 100, listed: false, at: 3 + PhonesLogic.keptUnreadFor + 6, connections: [3])
        #expect(p["U1"]?[8081]?.seen == start.addingTimeInterval(3 + PhonesLogic.keptUnreadFor + 6), "kept again")
    }

    /// An Android app whose downloads can't be read: out of date until a sign of a load (a build it alone can claim),
    /// not a count of connections however long it holds, nor a live app's count right after a restart under it.
    @Test func anAndroidAppIsLiveAgainOnlyOnALoad() {
        var p = round([:], phone: droid, pid: 100, at: 0, connections: [1, 2, 3])
        p = round(p, phone: droid, pid: 200, at: 3, connections: [4, 5])
        #expect(needsReload(p) == true)
        p = round(p, phone: droid, pid: 200, at: 10, connections: [4, 5, 7])
        p = round(p, phone: droid, pid: 200, at: 40, connections: [4, 5])
        #expect(needsReload(p) == true)
        // A reload: the two stay, Fast Refresh's and the downloads' open.
        p = round(p, phone: droid, pid: 200, at: 50, connections: [4, 5, 8, 9, 10])
        p = round(p, phone: droid, pid: 200, at: 120, connections: [4, 5, 9])
        #expect(needsReload(p) == true)
        p = round(p, phone: droid, pid: 200, at: 126, connections: [4, 5, 9, 11], built: ("android", 123))
        #expect(needsReload(p) == false)
        // Out of date, then restarted under it again and back with a live app's count: still out of date.
        var again = round([:], phone: droid, pid: 100, at: 0, connections: [1, 2, 3])
        again = round(again, phone: droid, pid: 200, at: 3, connections: [4, 5])
        #expect(needsReload(again) == true)
        again = round(again, phone: droid, pid: 300, at: 6, connections: [11, 12, 13])
        #expect(needsReload(again) == true)
        // A round that could not read them says nothing.
        var gap = round([:], phone: droid, pid: 100, at: 0, connections: [1, 2, 3])
        gap = round(gap, phone: droid, pid: 100, at: 3, connections: [4, 5])
        gap = round(gap, phone: droid, pid: 100, at: 30)
        #expect(needsReload(gap) == false)
        gap = round(gap, phone: droid, pid: 100, at: 31, connections: [4, 5])
        #expect(needsReload(gap) == true)
    }

    // MARK: An iPhone: a sign of a load, not a count of connections
    //
    // From recordings of a real iPhone 15 on Wi‑Fi: an app reopened after a lock or a server restart reconnects the
    // debugger's two, never Fast Refresh's, and its downloads open a third and a fourth for up to 40 s.

    /// Away (locked, the server restarted meanwhile), then opened again: the two that reconnect and two downloads for
    /// 25 s, then the two. Out of date all through, and however long it was away.
    @Test func anIPhoneBackOnARestartedServerIsOutOfDateWhateverItReconnects() {
        let pages: Set<String> = ["abc-1", "abc-2"]
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3], pages: pages)
        p = round(p, pid: 100, listed: false, at: 30, connections: [])
        #expect(p["U1"]?[8081]?.isAway == true)
        p = round(p, pid: nil, at: 50)
        p = round(p, pid: 200, at: 60, connections: [4, 5, 6, 7], pages: pages)
        #expect(needsReload(p) == true)
        p = round(p, pid: 200, at: 85, connections: [4, 5, 6, 7], pages: pages)
        p = round(p, pid: 200, at: 100, connections: [4, 5], pages: pages)
        p = round(p, pid: 200, at: 400, connections: [4, 5], pages: pages)
        #expect(needsReload(p) == true)
        // Carried away for an hour, the server restarted meanwhile, opened again with three.
        var late = round([:], pid: 100, at: 0, connections: [1, 2, 3], pages: pages)
        late = round(late, pid: nil, at: 30)
        late = round(late, pid: 200, at: 3600, connections: [4, 5, 6], pages: pages)
        #expect(needsReload(late) == true)
    }

    /// Locked a minute: every connection closed and the app unlisted. Unlocked on the same server: two reconnect, a
    /// download opens a third for half a minute. Changes no longer arrived.
    @Test func anIPhoneBackFromALockIsOutOfDate() {
        let pages: Set<String> = ["abc-1", "abc-3"]
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3], pages: pages)
        p = round(p, pid: 100, listed: false, at: 60, connections: [])
        p = round(p, pid: 100, at: 125, connections: [4, 5], pages: pages)
        #expect(needsReload(p) == true)
        p = round(p, pid: 100, at: 137, connections: [4, 5, 6], pages: pages)
        p = round(p, pid: 100, at: 168, connections: [4, 5], pages: pages)
        #expect(needsReload(p) == true)
    }

    /// Live, what it holds is followed only as it shrinks: a connection that opens later is a download, never taken
    /// in. Once all it held are gone for `outOfDateAfter`, out of date, whatever else it holds.
    @Test func aLiveIPhoneTakesInNoConnectionThatOpensLater() {
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3])
        p = round(p, pid: 100, at: 3, connections: [1, 2, 3, 9])
        #expect(p["U1"]?[8081]?.held == ["c1", "c2", "c3"])
        p = round(p, pid: 100, at: 6, connections: [3, 9])
        #expect(p["U1"]?[8081]?.held == ["c3"] && needsReload(p) == false)
        p = round(p, pid: 100, at: 9, connections: [9, 10, 11])
        p = round(p, pid: 100, at: 9 + PhonesLogic.outOfDateAfter, connections: [9, 10, 11])
        #expect(needsReload(p) == true)
    }

    /// A reload (on the phone, or `r` in Metro) gives the app's second page a number it never had while live: live
    /// again at once, following what it holds then. A list caught mid-reload, with only the first page, is no sign;
    /// and once reloaded to it, that page is its own.
    @Test func anIPhoneReloadedIsLiveAtOnce() {
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3], pages: ["abc-1", "abc-2"])
        p = round(p, pid: nil, at: 10)
        p = round(p, pid: 200, at: 20, connections: [4, 5], pages: ["abc-1", "abc-2"])
        #expect(needsReload(p) == true)
        p = round(p, pid: 200, at: 30, connections: [4, 5, 6], pages: ["abc-1"])
        #expect(needsReload(p) == true)
        p = round(p, pid: 200, at: 33, connections: [4, 5, 7, 8], pages: ["abc-1", "abc-3"])
        #expect(needsReload(p) == false)
        #expect(p["U1"]?[8081]?.held == ["c4", "c5", "c7", "c8"])
        p = round(p, pid: 200, listed: false, at: 100, connections: [])
        p = round(p, pid: 200, at: 160, connections: [9, 10], pages: ["abc-1", "abc-3"])
        #expect(needsReload(p) == true)
    }

    /// Relaunched by hand, its pages start again at the numbers it had, so they say nothing, and nor does a count of
    /// connections: without a build heard, it stays out of date (a stale app back after a restart holds as many).
    @Test func anIPhoneRelaunchedByHandWithoutABuildStaysOutOfDate() {
        let pages: Set<String> = ["abc-1", "abc-2"]
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3], pages: pages)
        p = round(p, pid: 100, listed: false, at: 30, connections: [])
        p = round(p, pid: 100, at: 40, connections: [4, 5, 6, 7, 8], pages: pages)
        p = round(p, pid: 100, at: 72, connections: [4, 5, 6], pages: pages)
        p = round(p, pid: 100, at: 120, connections: [4, 5, 6], pages: pages)
        #expect(needsReload(p) == true)
        // Reopened after a lock: two that stay, and a download for 30 s, never three that outlast it.
        var locked = round([:], pid: 100, at: 0, connections: [1, 2, 3], pages: pages)
        locked = round(locked, pid: 100, listed: false, at: 30, connections: [])
        locked = round(locked, pid: 100, at: 40, connections: [4, 5, 6], pages: pages)
        locked = round(locked, pid: 100, at: 71, connections: [4, 5], pages: pages)
        locked = round(locked, pid: 100, at: 300, connections: [4, 5], pages: pages)
        #expect(needsReload(locked) == true)
    }

    // MARK: A build heard from the server

    /// A build for its platform, and a connection of its first seen after it: the app loaded it, live at once,
    /// whatever its pages say. Android's build, an old one, or one with no connection of the app's new since (the two
    /// that reconnected were seen before it), say nothing of it.
    @Test func aBuildForAnIPhoneWithAConnectionNewSinceIsItsLoad() {
        let pages: Set<String> = ["abc-1", "abc-2"]
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3], pages: pages)
        p = round(p, pid: 100, listed: false, at: 30, connections: [])
        p = round(p, pid: 100, at: 40, connections: [4, 5], pages: pages)
        #expect(needsReload(p) == true)
        #expect(needsReload(round(p, pid: 100, at: 46, connections: [4, 5, 6], pages: pages, built: ("android", 42))) == true)
        #expect(needsReload(round(p, pid: 100, at: 46, connections: [4, 5], pages: pages, built: ("ios", 42))) == true)
        let late = 42 + PhonesLogic.loadWindow + 1
        #expect(needsReload(round(p, pid: 100, at: late, connections: [4, 5, 6], pages: pages, built: ("ios", 42))) == true)
        let loaded = round(p, pid: 100, at: 46, connections: [4, 5, 6], pages: pages, built: ("ios", 42))
        #expect(needsReload(loaded) == false && loaded["U1"]?[8081]?.held == ["c4", "c5", "c6"])
    }

    /// Reopened stale after a restart, as recorded with a real iPhone: the two that reconnect by themselves, and two
    /// of its requests' connections that Metro kept open 78 s while it was in use. However long they hold, no load;
    /// a reload's new page id is one.
    @Test func aStaleAppsRequestsHeldLongAreNoLoad() {
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3], pages: ["abc-2"])
        p = round(p, pid: 200, at: 3, connections: [], pages: ["abc-2"])
        for at in stride(from: 6.0, through: 84, by: 3) { p = round(p, pid: 200, at: at, connections: [4, 5, 6, 7], pages: ["abc-2"]) }
        #expect(needsReload(p) == true)
        p = round(p, pid: 200, at: 90, connections: [4, 5], pages: ["abc-2"])
        #expect(needsReload(p) == true)
        p = round(p, pid: 200, at: 93, connections: [4, 5, 8], pages: ["abc-3"])
        #expect(needsReload(p) == false)
    }

    /// An Android app's connections named by adb's ends one round and by the phone's own the next (a second device
    /// came or went, or adb had none for a moment): the same app, still live.
    @Test func anAndroidAppNamedAnotherWayStaysLive() {
        func step(_ p: [String: [Int: Presence]], at seconds: TimeInterval, _ names: [String]) -> [String: [Int: Presence]] {
            PhonesLogic.presence(
                p, phones: [droid], answered: [8081: [MetroTarget(name: "Pixel 8 - 14 - API 34", id: "px")]],
                listeners: [8081: 100], known: [:], freshStarts: p.isEmpty ? ["U1": start.addingTimeInterval(-60)] : [:],
                now: start.addingTimeInterval(seconds), connections: ["U1": [8081: Set(names)]]
            )
        }
        for adb in [["adb 1", "adb 2", "adb 3"], ["adb 1", "adb 2"]] {
            var p = step([:], at: 0, adb)
            p = step(p, at: 3, ["ss 41", "ss 42", "ss 43"])
            p = step(p, at: 6, adb)
            p = step(p, at: 30, adb)
            #expect(needsReload(p) == false)
        }
    }

    /// Two iPhones on one server after it restarted under both: one reloads as the other reconnects, stale. The one
    /// build can't say whose load it was, so neither is live by it; the slower signs decide.
    @Test func oneBuildDoesNotMakeTwoIPhonesLive() {
        let a = Phone(name: "A", kind: .iPhone, id: "A", link: .cable)
        let b = Phone(name: "B", kind: .iPhone, id: "B", link: .cable)
        let targets = [MetroTarget(name: "A", id: "a", pages: ["a-2"]), MetroTarget(name: "B", id: "b", pages: ["b-2"])]
        func step(_ p: [String: [Int: Presence]], pid: Int32, at seconds: TimeInterval, a ca: [String], b cb: [String]?,
                  built: TimeInterval? = nil) -> [String: [Int: Presence]] {
            var connections: [String: [Int: Set<String>]] = ["A": [8081: Set(ca)]]
            if let cb { connections["B"] = [8081: Set(cb)] }
            return PhonesLogic.presence(
                p, phones: [a, b], answered: [8081: targets], listeners: [8081: pid], known: [:], freshStarts: [:],
                now: start.addingTimeInterval(seconds), connections: connections,
                builds: built.map { [8081: ["ios": start.addingTimeInterval($0)]] } ?? [:]
            )
        }
        var p = step([:], pid: 100, at: 0, a: ["a1", "a2", "a3"], b: ["b1", "b2", "b3"])
        p = step(p, pid: 200, at: 3, a: ["a4", "a5"], b: ["b4", "b5"])
        #expect(p["A"]?[8081]?.needsReload == true && p["B"]?[8081]?.needsReload == true)
        // Both opened a connection since the build: neither is live by it.
        let both = step(p, pid: 200, at: 10, a: ["a4", "a5", "a6"], b: ["b4", "b5", "b6"], built: 8)
        #expect(both["A"]?[8081]?.needsReload == true && both["B"]?[8081]?.needsReload == true)
        // B's connections can't be counted: it may be the one that loaded.
        let unknown = step(p, pid: 200, at: 10, a: ["a4", "a5", "a6"], b: nil, built: 8)
        #expect(unknown["A"]?[8081]?.needsReload == true)
        // Only A opened one since: its load.
        let one = step(p, pid: 200, at: 10, a: ["a4", "a5", "a6"], b: ["b4", "b5"], built: 8)
        #expect(one["A"]?[8081]?.needsReload == false && one["B"]?[8081]?.needsReload == true)
    }

    /// A build while the server also lists an app that is no phone's in reach (a Simulator, an emulator): it may
    /// have been that app's load, so a stale iPhone that just reconnected doesn't take it as its own.
    @Test func aBuildThatMayBeASimulatorsMakesNoIPhoneLive() {
        func step(_ p: [String: [Int: Presence]], pid: Int32, at seconds: TimeInterval, _ c: [String], simulator: Bool,
                  built: TimeInterval? = nil) -> [String: [Int: Presence]] {
            var targets = [MetroTarget(name: "iPhone", id: "abc", pages: ["abc-2"])]
            if simulator { targets.append(MetroTarget(name: "iPhone 16 Pro", id: "sim", pages: ["sim-1"])) }
            return PhonesLogic.presence(
                p, phones: [iPhone], answered: [8081: targets], listeners: [8081: pid], known: [:],
                freshStarts: p.isEmpty ? ["U1": start.addingTimeInterval(-60)] : [:], now: start.addingTimeInterval(seconds),
                connections: ["U1": [8081: Set(c)]], builds: built.map { [8081: ["ios": start.addingTimeInterval($0)]] } ?? [:]
            )
        }
        for simulator in [false, true] {
            var p = step([:], pid: 100, at: 0, ["a1", "a2", "a3"], simulator: simulator)
            p = step(p, pid: 200, at: 3, ["a4", "a5"], simulator: simulator)
            #expect(needsReload(p) == true)
            p = step(p, pid: 200, at: 9, ["a4", "a5", "a6"], simulator: simulator, built: 7)
            #expect(needsReload(p) == simulator)
        }
    }

    /// A Simulator listed beside the phone holds a build back only when it opened a connection as that build started
    /// (an app asking for a build opens its connections then): idle, it lets a relaunch be live at once; reloading as
    /// a stale phone reconnects, it holds it back, in the round it reloads and in later ones within the build's window,
    /// its connections gone or not, and from a cold build's start, before it is built. Unread, it may have reloaded.
    @Test func aSimulatorHoldsABuildBackOnlyWhenItLoaded() {
        let simulator = MetroTarget(name: "iPhone 17", id: "sim", pages: ["sim-1"])
        func step(_ p: [String: [Int: Presence]], pid: Int32, at seconds: TimeInterval, _ c: [String],
                  built: (start: TimeInterval, done: TimeInterval)? = nil,
                  foreign: [String: TimeInterval]?) -> [String: [Int: Presence]] {
            PhonesLogic.presence(
                p, phones: [iPhone], answered: [8081: [MetroTarget(name: "iPhone", id: "abc", pages: ["abc-2"]), simulator]],
                listeners: [8081: pid], known: [:], freshStarts: p.isEmpty ? ["U1": start.addingTimeInterval(-60)] : [:],
                now: start.addingTimeInterval(seconds), connections: ["U1": [8081: Set(c)]],
                builds: built.map { [8081: ["ios": start.addingTimeInterval($0.done)]] } ?? [:],
                buildStarts: built.map { [8081: ["ios": start.addingTimeInterval($0.start)]] } ?? [:],
                foreignSeen: foreign.map { [8081: $0.mapValues { start.addingTimeInterval($0) }] }
            )
        }
        // The Simulator's connections, open since before any of this.
        let idle = ["local PhoenixPr [::1]:62531": -600.0, "local PhoenixPr [::1]:62532": -600]
        var p = step([:], pid: 100, at: 0, ["a1", "a2", "a3"], foreign: idle)
        p = step(p, pid: 200, at: 3, ["a4", "a5"], foreign: idle)
        #expect(needsReload(p) == true)

        // Idle: the phone relaunched (a new connection since the build) is live at once.
        #expect(needsReload(step(p, pid: 200, at: 9, ["a4", "a5", "a6"], built: (6.9, 7), foreign: idle)) == false)
        // Reconnected after a server restart, seen a round before the phone's relaunch asked for its build: no load.
        var reconnected = idle
        reconnected["local PhoenixPr [::1]:64738"] = 6
        #expect(needsReload(step(p, pid: 200, at: 9, ["a4", "a5", "a6"], built: (6.9, 7), foreign: reconnected)) == false)

        // It reloaded at that build: the stale phone that reconnected isn't live by it.
        var loaded = idle
        loaded["local PhoenixPr [::1]:62888"] = 9
        let same = step(p, pid: 200, at: 9, ["a4", "a5", "a6"], built: (6.9, 7), foreign: loaded)
        #expect(needsReload(same) == true)
        // A round later, its new connection closed but remembered, the phone's new one too: still not.
        let rolled = PhonesLogic.foreignSeen(
            [8081: loaded.mapValues { start.addingTimeInterval($0) }], found: [8081: Set(idle.keys)], at: start.addingTimeInterval(15)
        )
        #expect(rolled[8081]?["local PhoenixPr [::1]:62888"] == start.addingTimeInterval(9))
        let later = step(same, pid: 200, at: 15, ["a4", "a5", "a6", "a7"], built: (6.9, 7),
                         foreign: rolled[8081]?.mapValues { $0.timeIntervalSince(start) })
        #expect(needsReload(later) == true)

        // A cold build: the Simulator's connection was seen as it started, well before it was built.
        var cold = idle
        cold["local PhoenixPr [::1]:62888"] = 4
        #expect(needsReload(step(p, pid: 200, at: 32, ["a4", "a5", "a6"], built: (2, 30), foreign: cold)) == true)

        // Not read: it may have loaded.
        #expect(needsReload(step(p, pid: 200, at: 9, ["a4", "a5", "a6"], built: (6.9, 7), foreign: nil)) == true)
    }

    /// What is gone from the servers' connections is kept for `foreignKeep` after it was first seen; what stays keeps
    /// when it was first seen.
    @Test func foreignConnectionsAreRememberedAWhile() {
        let first = PhonesLogic.foreignSeen([:], found: [8081: ["x", "y"]], at: start)
        let next = PhonesLogic.foreignSeen(first, found: [8081: ["x", "z"]], at: start.addingTimeInterval(10))
        #expect(next[8081] == ["x": start, "y": start, "z": start.addingTimeInterval(10)])
        let past = PhonesLogic.foreignSeen(next, found: [8081: ["x"]], at: start.addingTimeInterval(PhonesLogic.foreignKeep + 11))
        #expect(past[8081] == ["x": start])
        #expect(PhonesLogic.foreignSeen(past, found: [:], at: start.addingTimeInterval(2 * PhonesLogic.foreignKeep)).isEmpty)
    }

    /// Pages tell a reload only of an app that is surely this phone's: one learned as its own, or one no other phone
    /// in reach could be.
    @Test func anotherIPhonesPagesAreNotItsOwn() {
        let a = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "A", link: .cable)
        let b = Phone(name: "Test iPhone", kind: .iPhone, id: "B", link: .wifi)
        let byKind = [MetroTarget(name: "iPhone", id: "x", pages: ["x-2"]), MetroTarget(name: "iPhone", id: "y", pages: ["y-3"])]
        #expect(PhonesLogic.pages(of: a, in: byKind, known: [:], phones: [a, b]).isEmpty)
        #expect(PhonesLogic.pages(of: a, in: byKind, known: ["x": "A"], phones: [a, b]) == ["x-2"])
        #expect(PhonesLogic.pages(of: a, in: byKind, known: [:], phones: [a]) == ["x-2", "y-3"])
        // One learned as its own: only those, though another listed by its kind belongs to a phone now out of reach.
        var gone = b
        gone.link = .off
        #expect(PhonesLogic.pages(of: a, in: byKind, known: ["x": "A"], phones: [a, gone]) == ["x-2"])
        #expect(PhonesLogic.pages(of: a, in: byKind, known: [:], phones: [a, gone]).isEmpty)
        let byName = [MetroTarget(name: "Åsa's iPhone", id: "x", pages: ["x-2"]), MetroTarget(name: "Test iPhone", id: "y", pages: ["y-3"])]
        #expect(PhonesLogic.pages(of: a, in: byName, known: [:], phones: [a, b]) == ["x-2"])
    }

    /// An Android app reloaded after the server restarted under it: its build and what it opens after it make it live
    /// at once.
    @Test func anAndroidAppReloadedIsLiveOnItsBuild() {
        var p = round([:], phone: droid, pid: 100, at: 0, connections: [1, 2, 3])
        p = round(p, phone: droid, pid: 200, at: 3, connections: [4, 5])
        #expect(needsReload(p) == true)
        p = round(p, phone: droid, pid: 200, at: 10, connections: [4, 5, 6, 7, 8], built: ("android", 8))
        #expect(needsReload(p) == false)
    }

    /// Niche starting the app anew clears it, read or not, and what the new app holds is followed.
    @Test func aFreshStartClearsACountedOutOfDate() {
        var p = round([:], pid: 100, at: 0, connections: [1, 2, 3])
        p = round(p, pid: 200, at: 3, connections: [4, 5])
        p = round(p, pid: 200, at: 9, fresh: ["U1": start.addingTimeInterval(8)], connections: [6, 7, 8])
        #expect(needsReload(p) == false)
        p = round(p, pid: 200, at: 200, connections: [7, 8])
        p = round(p, pid: 200, at: 200 + PhonesLogic.outOfDateAfter, connections: [7, 8])
        #expect(needsReload(p) == false)
        #expect(needsReload(PhonesLogic.settled(round(round([:], pid: 100, at: 0, connections: [1, 2, 3]), pid: 200, at: 3, connections: [4, 5]), phoneID: "U1")) == false)
    }

    @Test func aPhoneOutOfReachIsSeenLeavingButNeverArriving() {
        let p = round([:], pid: 100, at: 0)
        var away = iPhone
        away.link = .off
        func next(_ targets: [MetroTarget]) -> Presence? {
            PhonesLogic.presence(p, phones: [away], answered: [8081: targets], listeners: [8081: 100], known: [:], freshStarts: [:],
                                 now: start.addingTimeInterval(3))["U1"]?[8081]
        }
        #expect(next([])?.isAway == true)
        // An app like it is listed: maybe another iPhone's. Nothing changes.
        #expect(next(onIt) == p["U1"]?[8081])
    }

    @Test func aPhoneOnTwoServersIsLiveOnTheOneItArrivedOnLast() {
        let early = Presence(pid: 1, at: start), late = Presence(pid: 2, at: start.addingTimeInterval(30))
        #expect(PhonesLogic.freshestPort([8081, 8082], presence: [8081: early, 8082: late]) == 8082)
        #expect(PhonesLogic.freshestPort([8081, 8082], presence: [8081: late, 8082: early]) == 8081)
        // A tie, or nothing seen: the lowest port, as before.
        #expect(PhonesLogic.freshestPort([8082, 8081], presence: [8081: early, 8082: early]) == 8081)
        #expect(PhonesLogic.freshestPort([8081, 8082], presence: [:]) == 8081)
        #expect(PhonesLogic.freshestPort([8081, 8082], presence: [8082: early]) == 8082)
        #expect(PhonesLogic.freshestPort([], presence: [:]) == nil)
    }

    @Test func aStalePhoneIsNeitherLiveNorOther() {
        var phone = iPhone
        phone.livePort = 8081
        phone.needsReload = true
        #expect(PhonesLogic.state(of: phone, myPort: 8081, connect: nil, now: start) == .stale)
        #expect(PhonesLogic.state(of: phone, myPort: 8082, connect: nil, now: start) == .stale)
        phone.needsReload = false
        #expect(PhonesLogic.state(of: phone, myPort: 8081, connect: nil, now: start) == .live)
    }
}

@Suite("Phones module: a server restarted under an open app")
@MainActor
struct StaleModuleTests {
    /// One iPhone on the cable, listed by 8081; the connection table cannot be read, so the list decides. The server's
    /// folder holds harbour-app, which the phone has as harbourApp, so Restart App can launch it.
    private func rig(runner: ((Tools) -> any CommandRunning)? = nil) throws -> Rig {
        let tools = Tools()
        tools.answer("xcrun devicectl list devices", Fixtures.devicectlList)
        tools.answer("xcrun devicectl device info apps", Fixtures.devicectlApps)
        tools.answer("ioreg -p IOUSB", Fixtures.ioregUSB)
        tools.answer("scutil --get LocalHostName", "Test-Mac\n")
        tools.fail(establishedLsof, status: 2)
        tools.answer(listenLsof, "node 100 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        let rig = try Rig(
            tools: tools, metro: FakeMetro([8081: iPhoneLive]), processes: FakeProcesses(folders: [100: "/w/a", 200: "/w/a"]),
            runner: runner?(tools), readProject: { _ in "harbour-app" }
        )
        // Niche started the app a minute ago: seen first, it is live.
        rig.module.restartedAt[udid] = rig.clock.function().addingTimeInterval(-60)
        return rig
    }

    private func restartServer(_ rig: Rig, after seconds: TimeInterval = 3) async {
        rig.tools.answer(listenLsof, "node 200 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        rig.clock.advance(seconds)
        await rig.module.refreshDevices()
    }

    private var phone: (Rig) -> Phone? { { $0.module.snapshot.phones.first { $0.id == udid } } }

    /// A server that restarted is listened to at once, though the last one's stream ended moments before: its builds
    /// right after are what tell a stale app from a loaded one.
    @Test func aRestartedServersBuildsAreHeardAtOnce() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.module.running = true
        defer { rig.module.stop() }
        await rig.module.refreshDevices()
        rig.metro.endBuilds(on: 8081)
        await waitUntil { rig.module.buildListeners[8081] == nil }
        // Sooner than any retry: only the new process is why it is asked.
        await restartServer(rig, after: 1)
        #expect(rig.metro.buildsAsked == [8081, 8081])
    }

    /// A server process whose `/events` fails at once, with nothing heard (another dev server), is asked
    /// `buildsRefusedLimit` times, then no more, and its last failure sets off no rounds.
    @Test func aServerWithoutEventsIsAskedOnlyAFewTimes() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.module.running = true
        defer { rig.module.stop() }
        await rig.module.refreshDevices()
        for asked in 1...PhonesModule.buildsRefusedLimit {
            #expect(rig.metro.buildsAsked.count == asked)
            let rounds = rig.module.buildRoundTasks.count
            rig.metro.endBuilds(on: 8081)
            await waitUntil { rig.module.buildListeners[8081] == nil }
            await settle()
            #expect(rig.module.buildRoundTasks.count == rounds + (asked < PhonesModule.buildsRefusedLimit ? 1 : 0))
            rig.clock.advance(PhonesModule.buildsRetrySoon)
            await rig.module.refreshDevices()
        }
        rig.clock.advance(PhonesModule.buildsRetry * 4)
        await rig.module.refreshDevices()
        #expect(rig.metro.buildsAsked.count == PhonesModule.buildsRefusedLimit)
        // A new process on the port is asked again.
        await restartServer(rig)
        #expect(rig.metro.buildsAsked.count == PhonesModule.buildsRefusedLimit + 1)
    }

    /// A stream that ran a while and ended (a server restarted) sets off `restartRounds`, so the new process is found
    /// within seconds.
    @Test func aStreamThatRanAWhileAndEndedReadsSoon() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.module.running = true
        defer { rig.module.stop() }
        await rig.module.refreshDevices()
        let rounds = rig.module.buildRoundTasks.count
        rig.clock.advance(PhonesModule.buildsRetrySoon)
        rig.metro.endBuilds(on: 8081)
        await waitUntil { rig.module.buildListeners[8081] == nil }
        await settle()
        #expect(rig.module.buildRoundTasks.count == rounds + PhonesModule.restartRounds.count)
    }

    /// Only a build of the app's main bundle is a load: a part of it loaded later (`import()` on a screen), from a file
    /// deeper in the project, is heard and let go, the first build heard from a server just restarted too (a stale
    /// app opening such a screen sends it before any load).
    @Test func aBuildOfAPartLoadedLaterIsNoLoad() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.module.running = true
        defer { rig.module.stop() }
        await rig.module.refreshDevices()
        await restartServer(rig)
        rig.metro.build("ios", on: 8081, entryFile: "/w/a/src/screens/Settings.tsx")
        rig.metro.build("android", on: 8081, entryFile: "/w/a/index.js")
        await waitUntil { rig.module.builds[8081]?["android"] != nil }
        #expect(rig.module.builds[8081]?["ios"] == nil && rig.module.builds[8081]?["android"] != nil)
        rig.metro.build("ios", on: 8081, entryFile: "/w/a/index.js")
        await waitUntil { rig.module.builds[8081]?["ios"] != nil }
        #expect(rig.module.builds[8081]?["ios"] != nil)
    }

    /// Each server process's builds are heard: a build is kept by its platform, and a new process on the port is
    /// listened to anew, the old one's builds let go.
    @Test func aServersBuildsAreHeardPerProcess() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.module.running = true
        defer { rig.module.stop() }
        await rig.module.refreshDevices()
        #expect(rig.metro.buildsAsked == [8081])
        rig.metro.build("ios", on: 8081)
        await waitUntil { rig.module.builds[8081]?["ios"] != nil }
        #expect(rig.module.builds[8081]?["ios"] != nil && rig.module.buildRoundTasks.count == PhonesModule.buildRounds.count)
        await restartServer(rig)
        #expect(rig.metro.buildsAsked == [8081, 8081] && rig.module.builds[8081] == nil)
    }

    /// A server's builds stream that ends (the Mac slept) is opened again, after `buildsRetry`; while the server is new
    /// (it may not have been ready), after `buildsRetrySoon`.
    @Test func aServersBuildsAreHeardAgainAfterTheirStreamEnds() async throws {
        let fresh = try rig(); defer { fresh.cleanUp() }
        fresh.module.running = true
        defer { fresh.module.stop() }
        await fresh.module.refreshDevices()
        fresh.metro.endBuilds(on: 8081)
        await waitUntil { fresh.module.buildListeners[8081] == nil }
        fresh.clock.advance(1)
        await fresh.module.refreshDevices()
        #expect(fresh.metro.buildsAsked == [8081])
        fresh.clock.advance(PhonesModule.buildsRetrySoon)
        await fresh.module.refreshDevices()
        #expect(fresh.metro.buildsAsked == [8081, 8081])

        let rig = try rig(); defer { rig.cleanUp() }
        rig.module.running = true
        defer { rig.module.stop() }
        await rig.module.refreshDevices()
        #expect(rig.metro.buildsAsked == [8081])
        rig.clock.advance(PhonesModule.newServer)
        await rig.module.refreshDevices()
        rig.metro.endBuilds(on: 8081)
        await waitUntil { rig.module.buildListeners[8081] == nil }
        #expect(rig.module.buildListeners[8081] == nil)
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(rig.metro.buildsAsked == [8081])
        rig.clock.advance(PhonesModule.buildsRetry)
        await rig.module.refreshDevices()
        #expect(rig.metro.buildsAsked == [8081, 8081])
    }

    @Test func theRowSaysRestartOnceTheServerRestarts() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(phone(rig)?.needsReload == false)
        await restartServer(rig)
        #expect(phone(rig)?.livePort == 8081 && phone(rig)?.needsReload == true)
        let row = try #require(rig.module.card.rows.first)
        #expect(row.mark == .dot(.problem, pulsing: false) && row.buttons.isEmpty)
        #expect(row.restart?.action == .show(phoneID: udid, port: 8081) && row.restart?.prominent == true)
    }

    @Test func aPhoneThatMovesToASecondServerIsLiveThereWhileTheFirstStillListsIt() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(phone(rig)?.livePort == 8081)
        rig.tools.answer(listenLsof, "node 100 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\nnode 300 alex 15u IPv6 0x2 0t0 TCP *:8082 (LISTEN)\n")
        rig.metro.set(8082, iPhoneLive)
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(phone(rig)?.livePort == 8082)
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(phone(rig)?.livePort == 8082)
    }

    /// An iPhone whose connections aren't read, back on its own after the server stopped listing it: it may have
    /// lost Fast Refresh, so the row asks for a restart.
    @Test func anIPhoneThatCameBackOnItsOwnAsksForARestart() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(phone(rig)?.needsReload == false)
        rig.metro.set(8081, "[]")
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        rig.metro.set(8081, iPhoneLive)
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(phone(rig)?.livePort == 8081 && phone(rig)?.needsReload == true)
        let row = try #require(rig.module.card.rows.first)
        #expect(row.restart?.action == .show(phoneID: udid, port: 8081) && row.restart?.prominent == true)
    }

    @Test func restartingTheAppOnThePhoneSettlesIt() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        await restartServer(rig)
        let stale = try #require(phone(rig))
        await rig.module.connect(stale, to: 8081)
        #expect(rig.tools.lines("xcrun devicectl device process launch").count == 1)
        #expect(phone(rig)?.needsReload == false)
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(phone(rig)?.needsReload == false)
    }

    /// A Restart App that lands while a reading runs is newer than what that reading saw: the reading does not bring
    /// the stale state back (`restartedAt` in `refreshDevices`).
    @Test func aRestartTakenWhileAReadingRunsIsNotUndoneByIt() async throws {
        var gate: GatedRunner?
        let rig = try rig { tools in
            let gated = GatedRunner(tools, holding: listenLsof)
            gate = gated
            return gated
        }
        defer { rig.cleanUp() }
        let gated = try #require(gate)
        // A first reading as usual, then the server restarts under the app.
        gated.open()
        await rig.module.refreshDevices()
        await restartServer(rig)
        #expect(phone(rig)?.needsReload == true)
        gated.close()
        rig.clock.advance(3)
        let reading = Task { await rig.module.refreshDevices() }
        await waitFor { gated.held > 0 }
        await rig.module.connect(try #require(phone(rig)), to: 8081)
        gated.open()
        await reading.value
        #expect(rig.tools.lines("xcrun devicectl device process launch").count == 1)
        #expect(phone(rig)?.livePort == 8081 && phone(rig)?.needsReload == false)
        #expect(rig.module.presence[udid]?[8081]?.needsReload == false)
    }

    /// End to end: the phone is live on the session's server, a build installs to it, and no reading ever sees the
    /// app away. Its line still ends on "Live on", from the install on.
    @Test func anInstallSeenByNoReadingStillEndsLive() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(phone(rig)?.livePort == 8081)
        rig.clock.advance(60)
        let started = rig.clock.now
        func file(_ build: SessionFile.Build) -> SessionFile {
            SessionFile(sessionID: "s1", cwd: "/w/a", branch: "main", isAppFolder: true, updatedAt: ms(rig.clock.now), build: build)
        }
        try rig.write(file(SessionFile.Build(platform: .iOS, target: "Åsa's iPhone", status: .running, startedAt: ms(started))))
        await rig.module.readSessions()
        rig.clock.advance(90)
        try rig.write(file(SessionFile.Build(
            platform: .iOS, target: "Åsa's iPhone", status: .done, startedAt: ms(started), endedAt: ms(rig.clock.now), outcome: .opened
        )))
        await rig.module.readSessions()
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(rig.module.card.build?.text.hasPrefix("Live on Åsa's iPhone") == true)
        await rig.module.readSessions()
        #expect(rig.module.liveActivity?.leadingText == "Live on Åsa's iPhone")
    }

    @Test func aRestartThatFailedLeavesThePhoneAsItWas() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.tools.fail("xcrun devicectl device process launch", stderr: Fixtures.launchErrorLocked)
        await rig.module.refreshDevices()
        await restartServer(rig)
        let stale = try #require(phone(rig))
        await rig.module.connect(stale, to: 8081)
        #expect(rig.module.connects[udid]?.status == .failed)
        #expect(phone(rig)?.needsReload == true)
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(phone(rig)?.needsReload == true)
    }
}

@Suite("Phones module: an Android app checked with adb")
@MainActor
struct AndroidLiveTests {
    private let samsung = #"[{"deviceName":"SM-S911B - 14 - API 34","id":"s-1","reactNative":{"logicalDeviceId":"s"}}]"#

    /// The Samsung on USB, listed by 8081, whose server runs in the session's folder with the app's package stored.
    private func rig() throws -> Rig {
        let tools = Tools()
        tools.answer("adb devices -l", Fixtures.adbDevices)
        tools.answer(listenLsof, "node 100 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        tools.answer("adb -s RF8T1 reverse --list", "UsbFfs tcp:8081 tcp:8081\n")
        tools.answer("adb -s RF8T1 shell pidof", "4321\n")
        let processes = FakeProcesses(folders: [100: "/w/app-a"], alive: [7367])
        let rig = try Rig(tools: tools, metro: FakeMetro([8081: samsung]), processes: processes)
        try rig.write(SessionFile(sessionID: "s1", cwd: "/w/app-a", projectName: "harbour-app", isAppFolder: true, pid: 7367,
                                  updatedAt: ms(rig.clock.now), apps: SessionFile.Apps(android: "com.example.harbourapp")))
        return rig
    }

    private func livePort(_ rig: Rig) async -> Int? {
        await rig.module.readSessions()
        await rig.module.refreshDevices()
        await rig.module.refreshDevices()
        return rig.module.snapshot.phones.first { $0.id == "RF8T1" }?.livePort
    }

    @Test func liveWhileTheAppRunsAndItsReverseReachesTheServer() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        #expect(await livePort(rig) == 8081)
        #expect(rig.tools.lines("adb -s RF8T1 shell pidof com.example.harbourapp").count == 1)
    }

    @Test func notLiveWithoutTheReverse() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.tools.answer("adb -s RF8T1 reverse --list", "UsbFfs tcp:8081 tcp:8082\n")
        #expect(await livePort(rig) == nil)
    }

    @Test func notLiveOnceTheAppHasStopped() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.tools.answer("adb -s RF8T1 shell pidof", CommandResult(status: 1))
        #expect(await livePort(rig) == nil)
    }

    @Test func checksThatCannotBeReadLeaveTheListToDecide() async throws {
        let rig = try rig(); defer { rig.cleanUp() }
        rig.tools.answer("adb -s RF8T1 reverse --list", CommandResult(status: -1, timedOut: true))
        rig.tools.answer("adb -s RF8T1 shell pidof", CommandResult(status: 127, stderr: Data("pidof: not found".utf8)))
        #expect(await livePort(rig) == 8081)
    }
}
