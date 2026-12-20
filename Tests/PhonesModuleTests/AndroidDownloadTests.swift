import Foundation
import Testing
@testable import PhonesModule

/// An Android app whose server's downloads can be read: a load shows by the connection that carried its code, and
/// nothing about its count of connections makes it live. Each sequence is one recorded on a Samsung against Phoenix's
/// Metro, connections renumbered.
@Suite struct AndroidDownloadTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let samsung = Phone(name: "SM-A556B", kind: .android, id: "R5", link: .cable)

    private func round(
        _ previous: [String: [Int: Presence]], pid: Int32 = 100, listed: Bool = true, at seconds: TimeInterval,
        _ ids: [Int], big: [Int] = [], fresh: TimeInterval? = nil, built: TimeInterval? = nil, read: Bool = true
    ) -> [String: [Int: Presence]] {
        PhonesLogic.presence(
            previous, phones: [samsung],
            answered: [8081: listed ? [MetroTarget(name: "SM-A556B - 17 - API 37", id: "sm")] : []],
            listeners: [8081: pid], known: [:],
            freshStarts: fresh.map { ["R5": start.addingTimeInterval($0)] } ?? [:],
            now: start.addingTimeInterval(seconds),
            connections: ["R5": [8081: Set(ids.map { "adb \($0)" })]],
            builds: built.map { [8081: ["android": start.addingTimeInterval($0)]] } ?? [:],
            downloads: read ? [8081: Set(big.map { "adb \($0)" })] : [:]
        )
    }

    private func stale(_ p: [String: [Int: Presence]]) -> Bool? { p["R5"]?[8081]?.needsReload }

    /// A live phone, as Niche's start left it.
    private func live() -> [String: [Int: Presence]] { round([:], at: 0, [1, 2, 3], fresh: -5) }

    @Test func seenFirstWithoutADownloadIsOutOfDate() {
        #expect(stale(round([:], at: 0, [1, 2])) == true)
        #expect(stale(round([:], at: 0, [1, 2, 3])) == true)
    }

    @Test func seenFirstWithADownloadIsLive() {
        #expect(stale(round([:], at: 0, [1, 2, 3], big: [3])) == false)
    }

    /// Where downloads can't be read (two devices on adb), first sight is out of date too, and a live app's count
    /// held however long is no sign of a load: a stale app back after a restart holds as many.
    @Test func seenFirstUnreadStaysOutOfDateThroughACount() {
        var p = round([:], at: 0, [1, 2, 3], read: false)
        #expect(stale(p) == true)
        p = round(p, at: 120, [1, 2, 3], read: false)
        #expect(stale(p) == true)
    }

    /// Metro restarted, the app opened again: two small connections, then a third (for 33 s at 12:26 on the Samsung;
    /// a live app's lasted 67 s, so here past a minute). Never a download, so never live.
    @Test func backAfterAServerRestartStaysOutOfDateThroughAThirdConnection() {
        var p = live()
        p = round(p, pid: 200, at: 6, [11, 12])
        #expect(stale(p) == true)
        for at in stride(from: 9.0, through: 60, by: 3) { p = round(p, pid: 200, at: at, [11, 12, 13]) }
        #expect(stale(p) == true)
        p = round(p, pid: 200, at: 70, [11, 12])
        #expect(stale(p) == true)
    }

    /// A reload brings it back: with a build event at once, and without one (Expo, a missed event) by its download.
    @Test func aReloadMakesItLiveWithOrWithoutABuildEvent() {
        var p = live()
        p = round(p, pid: 200, at: 6, [11, 12])
        var heard = round(p, pid: 200, at: 30, [11, 12, 20, 21], built: 26)
        #expect(stale(heard) == false)
        heard = round(heard, pid: 200, at: 60, [12, 21])
        #expect(stale(heard) == false)
        p = round(p, pid: 200, at: 30, [11, 12, 20, 21], big: [20])
        #expect(stale(p) == false)
    }

    /// Locked: the server stops listing it and two connections drop, Fast Refresh's stays (11:29 on the Samsung).
    /// Unlocked: two new small ones. Live throughout.
    @Test func aLockAndUnlockStaysLive() {
        var p = live()
        p = round(p, listed: false, at: 30, [3])
        #expect(stale(p) == false && p["R5"]?[8081]?.isAway == false)
        p = round(p, listed: false, at: 90, [3])
        p = round(p, at: 120, [3, 4, 5])
        p = round(p, at: 150, [3, 4, 5])
        #expect(stale(p) == false)
    }

    /// Home screen and back: one connection closes, the rest stay (11:43:56 to 11:44:18).
    @Test func homeScreenAndBackStaysLive() {
        var p = live()
        p = round(p, at: 30, [2, 3])
        p = round(p, at: 60, [2, 3])
        #expect(stale(p) == false)
    }

    /// Swiped away and opened again, first crashing on start (11:44:22 to 11:44:32): each start downloads.
    @Test func aRelaunchAfterACrashIsLive() {
        var p = live()
        p = round(p, listed: false, at: 10, [])
        #expect(p["R5"]?[8081]?.isAway == true)
        p = round(p, at: 13, [21, 22], big: [21])
        #expect(stale(p) == false)
        p = round(p, listed: false, at: 17, [])
        p = round(p, at: 20, [31, 32, 33], big: [32])
        #expect(stale(p) == false)
        p = round(p, at: 80, [31, 33])
        #expect(stale(p) == false)
    }

    /// Back from away without a download: it reconnected stale.
    @Test func backFromAwayWithoutADownloadIsOutOfDate() {
        var p = live()
        p = round(p, listed: false, at: 10, [])
        p = round(p, at: 13, [21, 22])
        #expect(stale(p) == true)
    }

    /// Back from away, a load read while its connection is still carrying the code counts once it has.
    @Test func aLoadReadMidDownloadCountsOnceDone() {
        var p = live()
        p = round(p, listed: false, at: 10, [])
        p = round(p, at: 13, [21, 22])
        #expect(stale(p) == true)
        p = round(p, at: 16, [21, 22], big: [21])
        #expect(stale(p) == false)
    }

    /// Seen first while its load's connection is still carrying the code: live once it has.
    @Test func seenFirstMidDownloadIsLiveOnceDone() {
        var p = round([:], at: 0, [1, 2])
        #expect(stale(p) == true)
        p = round(p, at: 3, [1, 2, 3], big: [2])
        #expect(stale(p) == false)
    }

    /// Seen first unlisted (its debugger's connection not back yet) while its load's connection is still carrying the
    /// code: live once it has, whether the server lists it by then or not.
    @Test func seenFirstUnlistedMidDownloadIsLiveOnceDone() {
        let first = round([:], listed: false, at: 0, [1, 2])
        #expect(stale(first) == true)
        #expect(stale(round(first, listed: false, at: 3, [1, 2, 3], big: [2])) == false)
        #expect(stale(round(first, at: 3, [1, 2, 3], big: [2])) == false)
    }

    /// A download it already held (its own load's, still open) brings nothing back once it went stale.
    @Test func aDownloadItAlreadyHeldIsNoNewLoad() {
        var p = round([:], at: 0, [1, 2, 3], big: [3])
        p = round(p, pid: 200, at: 6, [3, 11])
        #expect(stale(p) == true)
        p = round(p, pid: 200, at: 9, [3, 11], big: [3])
        #expect(stale(p) == true)
    }

    @Test func readsTheDownloadsFromNettop() {
        let nettop = """
        ,bytes_in,bytes_out,
        node.13401,1115108,87737584,
        tcp6 fe80::c91:98cd:928c:989d%en0.8081<->fe80::897:aa33:508c:de3b%en0.54935,137209,6449,
        tcp4 127.0.0.1:8081<->127.0.0.1:49251,78993,361,
        tcp4 127.0.0.1:8081<->127.0.0.1:57025,409,24379521,
        tcp4 127.0.0.1:8082<->127.0.0.1:57026,409,24379521,
        tcp6 ::1.8081<->::1.64911,341,87678378,
        tcp6 *.8081<->*.*,,,
        """
        #expect(PhonesLogic.downloads(nettop: nettop, port: 8081) == ["adb 57025"])
        #expect(PhonesLogic.downloads(nettop: ",bytes_in,bytes_out,\ntcp6 *.8081<->*.*,,,", port: 8081) == [])
        #expect(PhonesLogic.downloads(nettop: "", port: 8081) == nil)
    }
}
