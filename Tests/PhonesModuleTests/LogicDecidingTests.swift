import Foundation
import Testing
@testable import PhonesModule

// Ported from build-watch's tests/device.test.ts: who is live where, whose a server is, what a row says.

@Suite("Phones logic: deciding")
struct LogicDecidingTests {
    let asa = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "u1", link: .wifi)
    let test = Phone(name: "Test iPhone", kind: .iPhone, id: "u2", link: .wifi)
    let ipad = Phone(name: "iPad", kind: .iPad, id: "u3", link: .wifi)
    let samsung = Phone(name: "SM S911B", kind: .android, id: "RF8T1", link: .cable)

    // MARK: Live

    @Test func aRealIPhoneIsLiveByItsKind() {
        let targets = PhonesLogic.targets(metroJSON: Data(Fixtures.metroList.utf8))
        #expect(PhonesLogic.isLive(asa, targets: targets, known: [:]))
        #expect(!PhonesLogic.isLive(ipad, targets: targets, known: [:]))
        #expect(!PhonesLogic.isLive(asa, targets: [MetroTarget(name: "iPhone Duo", id: "sim")], known: [:]))
        #expect(PhonesLogic.isLive(samsung, targets: [MetroTarget(name: "SM-S911B - 14 - API 34", id: "x")], known: [:]))
        #expect(!PhonesLogic.isLive(samsung, targets: [MetroTarget(name: "Pixel 8 - 15 - API 35", id: "y")], known: [:]))
        #expect(!PhonesLogic.isLive(asa, targets: [], known: [:]))
    }

    @Test func twoIPhonesTheIdsLearnedForEachTellThemApart() {
        let onA = [MetroTarget(name: "iPhone", id: "abc")]
        // Nothing learned yet: either could be the one.
        #expect(PhonesLogic.isLive(asa, targets: onA, known: [:]))
        #expect(PhonesLogic.isLive(test, targets: onA, known: [:]))
        let known = ["abc": "u1"]
        #expect(PhonesLogic.isLive(asa, targets: onA, known: known))
        #expect(!PhonesLogic.isLive(test, targets: onA, known: known))
        // A learned id counts even under another name.
        #expect(PhonesLogic.isLive(asa, targets: [MetroTarget(name: "Something", id: "abc")], known: known))
    }

    // MARK: Learning

    func connecting(_ phoneID: String, port: Int = 8082, before: [String] = [], status: ConnectRecord.Status = .connecting) -> ConnectRecord {
        ConnectRecord(phoneID: phoneID, status: status, port: port, at: Date(timeIntervalSince1970: 0), idsBefore: before)
    }

    @Test func learnsWhoseAnIdIsFromALonePhoneOrFromAConnect() {
        let ports = [8082: [MetroTarget(name: "iPhone", id: "abc")]]
        // One iPhone paired with the Mac: the iPhone on the server is it.
        #expect(PhonesLogic.learnIDs(known: [:], pending: [], targetsByPort: ports, phones: [asa]) == ["abc": "u1"])
        // Two: nothing to learn, unless one was just connected and the id is new on that port.
        let two = [asa, test]
        #expect(PhonesLogic.learnIDs(known: [:], pending: [], targetsByPort: ports, phones: two) == [:])
        #expect(PhonesLogic.learnIDs(known: [:], pending: [connecting("u2")], targetsByPort: ports, phones: two) == ["abc": "u2"])
        #expect(PhonesLogic.learnIDs(known: [:], pending: [connecting("u2", before: ["abc"])], targetsByPort: ports, phones: two) == [:])
        // An id already someone's stays theirs.
        #expect(PhonesLogic.learnIDs(known: ["abc": "u1"], pending: [], targetsByPort: ports, phones: [test]) == ["abc": "u1"])
        // A failed Connect, or one to another port, teaches nothing.
        #expect(PhonesLogic.learnIDs(known: [:], pending: [connecting("u2", status: .failed)], targetsByPort: ports, phones: two) == [:])
        #expect(PhonesLogic.learnIDs(known: [:], pending: [connecting("u2", port: 8081)], targetsByPort: ports, phones: two) == [:])
        // An unreachable iPhone still counts as paired.
        let off = Phone(name: "Old iPhone", kind: .iPhone, id: "u9", link: .off)
        #expect(PhonesLogic.learnIDs(known: [:], pending: [], targetsByPort: ports, phones: [asa, off]) == [:])
    }

    @Test func learnedIdsByPhoneKeepTheLastFive() {
        let ports = [8081: (1...7).map { MetroTarget(name: "iPhone", id: "id\($0)") }]
        let learned = PhonesLogic.learnIDs(byPhone: ["u1": ["old"]], pending: [], targetsByPort: ports, phones: [asa])
        #expect(learned == ["u1": ["id3", "id4", "id5", "id6", "id7"]])
        // Nothing new: the same map.
        let same = ["u1": ["abc"]]
        #expect(PhonesLogic.learnIDs(byPhone: same, pending: [], targetsByPort: [8081: [MetroTarget(name: "iPhone", id: "abc")]], phones: [asa]) == same)
        #expect(PhonesLogic.targetOwners(["u2": ["abc", "d"], "u1": ["abc"]]) == ["abc": "u1", "d": "u2"])
    }

    // MARK: Phones

    @Test func aKindOnUSBIsOnTheCableWhenReachableOrAlone() {
        let apple = PhonesLogic.appleDevices(devicectlTable: Fixtures.devicectlList)
        let usb = PhonesLogic.usbKinds(ioreg: Fixtures.ioregUSB)
        #expect(PhonesLogic.phones(apple: apple, android: [], usb: usb).map { [$0.name, $0.link.rawValue, $0.modelCode] } == [
            ["Åsa's iPhone", "cable", "iPhone15,4"], ["iPad", "off", "iPad14,5"],
        ])
        #expect(PhonesLogic.phones(apple: apple, android: [], usb: []).map(\.link) == [.wifi, .off])
        // The only iPad, plugged in though devicectl does not reach it yet.
        #expect(PhonesLogic.phones(apple: apple, android: [], usb: [.iPad]).map(\.link) == [.wifi, .cable])
        // Two iPhones, one unreachable: only the reachable one is on the cable.
        let other = AppleDevice(name: "Test iPhone", udid: "u2", kind: .iPhone, state: "unavailable")
        #expect(PhonesLogic.phones(apple: [apple[0], other], android: [], usb: [.iPhone]).map(\.link) == [.cable, .off])
    }

    @Test func androidIsOnTheCableOrWifiBySerialAndOffWhenOffline() {
        let android = PhonesLogic.androidDevices(adbList: Fixtures.adbDevices)
        #expect(PhonesLogic.phones(apple: [], android: android, usb: []) == [
            Phone(name: "SM S911B", kind: .android, id: "RF8T1", link: .cable),
            Phone(name: "10.10.100.5:5555", kind: .android, id: "10.10.100.5:5555", link: .wifi),
            Phone(name: "X", kind: .android, id: "X", link: .off),
        ])
        let unauthorized = AndroidDevice(serial: "R5", model: "R5", state: "unauthorized", isUSB: true)
        #expect(PhonesLogic.phones(apple: [], android: [unauthorized], usb: []).map(\.link) == [.cable])
        // Attached, and waiting for "Allow USB debugging" on its screen; the others ask for nothing.
        #expect(PhonesLogic.phones(apple: [], android: [unauthorized], usb: []).map(\.needsApproval) == [true])
        #expect(PhonesLogic.phones(apple: [], android: android, usb: []).allSatisfy { !$0.needsApproval })
        // Apple first, then Android.
        let apple = PhonesLogic.appleDevices(devicectlTable: Fixtures.devicectlList)
        #expect(PhonesLogic.phones(apple: apple, android: android, usb: []).map(\.kind) == [.iPhone, .iPad, .android, .android, .android])
    }

    @Test func findsThePhoneABuildWentTo() {
        let list = [Phone(name: "Åsa's iPhone", kind: .iPhone, id: "u1", link: .cable), Phone(name: "iPad", kind: .iPad, id: "u2", link: .off)]
        #expect(PhonesLogic.buildTarget(platform: .iOS, target: "Åsa's iPhone", phones: list)?.id == "u1")
        #expect(PhonesLogic.buildTarget(platform: .iOS, target: "", phones: list)?.id == "u1")
        #expect(PhonesLogic.buildTarget(platform: .iOS, target: nil, phones: list)?.id == "u1")
        #expect(PhonesLogic.buildTarget(platform: .iOS, target: "Someone else", phones: list) == nil)
        #expect(PhonesLogic.buildTarget(platform: .android, target: "", phones: list) == nil)
        // By its UDID too.
        #expect(PhonesLogic.buildTarget(platform: .iOS, target: "u2", phones: list)?.name == "iPad")
    }

    // MARK: Whose a server is

    /// `ps -A -o pid=,ppid=,comm=` → pid → parent pid, as libproc gives it in the app.
    static func parents(_ ps: String) -> [Int32: Int32] {
        var table: [Int32: Int32] = [:]
        for line in ps.split(separator: "\n") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 2, let pid = Int32(fields[0]), let ppid = Int32(fields[1]) else { continue }
            table[pid] = ppid
        }
        return table
    }

    static let clone = "/Users/alex/Acme.HarbourApp"
    let windowA = SessionFile(sessionID: "a", cwd: Self.clone, pid: 7367, updatedAt: 1)
    let windowB = SessionFile(sessionID: "b", cwd: Self.clone, pid: 39236, updatedAt: 1)

    @Test func eachServerIsTheSessionsThatStartedIt() {
        let parents = Self.parents(Fixtures.psTable)
        let sessions = [windowA, windowB]
        func owner(_ pid: Int32, folder: String? = nil) -> String? {
            PhonesLogic.owner(server: Listener(port: 8081, pid: pid), folder: folder, parents: parents, sessions: sessions)
        }
        #expect(owner(9465) == "a")
        #expect(owner(40618) == "b")
        #expect(owner(50000) == nil)
        // The window, not the shared folder, decides.
        #expect(owner(9465, folder: Self.clone) == "a")
        #expect(owner(40618, folder: Self.clone) == "b")
    }

    @Test func startedElsewhereTheClosestSessionFolderHoldingTheServersDecides() {
        let parents = Self.parents(Fixtures.psTable)
        let root = SessionFile(sessionID: "root", cwd: "/Users/alex/mono/", updatedAt: 1)
        let app = SessionFile(sessionID: "app", cwd: "/Users/alex/mono/apps/phone", updatedAt: 1)
        let sibling = SessionFile(sessionID: "sibling", cwd: "/Users/alex/mono/apps/phone-2", updatedAt: 1)
        let sessions = [root, app, sibling]
        func owner(_ folder: String?) -> String? {
            PhonesLogic.owner(server: Listener(port: 8081, pid: 50000), folder: folder, parents: parents, sessions: sessions)
        }
        #expect(owner("/Users/alex/mono/apps/phone") == "app")
        #expect(owner("/Users/alex/mono/apps/phone/") == "app")
        #expect(owner("/Users/alex/mono/apps/phone/packages/x") == "app")
        #expect(owner("/Users/alex/mono/apps") == "root")
        #expect(owner("/Users/alex/other") == nil)
        #expect(owner(nil) == nil)
        // Two sessions on one folder: the lowest session id, however recently each wrote its file.
        let newer = SessionFile(sessionID: "z", cwd: "/Users/alex/mono/apps/phone", updatedAt: 2)
        let earlier = SessionFile(sessionID: "a", cwd: "/Users/alex/mono/apps/phone", updatedAt: 1)
        #expect(PhonesLogic.owner(server: Listener(port: 8081, pid: 50000), folder: "/Users/alex/mono/apps/phone", parents: parents,
                                  sessions: [newer, earlier]) == "a")
    }

    @Test func aLoopInTheParentsEnds() {
        let parents: [Int32: Int32] = [10: 11, 11: 10]
        #expect(PhonesLogic.owner(server: Listener(port: 8081, pid: 10), folder: nil, parents: parents, sessions: [windowA]) == nil)
    }

    // MARK: Words

    @Test func namesABranchByItsTicket() {
        #expect(PhonesLogic.shortBranch("HB-1205-tidy-the-settings-screen") == "HB-1205")
        #expect(PhonesLogic.shortBranch("develop") == "develop")
        #expect(PhonesLogic.shortBranch("feature/a-very-long-branch-name-here") == "feature/a-very-long-bra…")
        #expect(PhonesLogic.shortBranch(nil) == "this branch")
        #expect(PhonesLogic.shortBranch("") == "this branch")
    }

    // MARK: A row's state

    @Test func liveOnlyWhenItIsOnThisBranchsServer() {
        let at = Date(timeIntervalSince1970: 0)
        var phone = asa
        phone.livePort = 8082
        #expect(PhonesLogic.state(of: phone, myPort: 8082, connect: nil, now: at) == .live)
        phone.livePort = 8081
        #expect(PhonesLogic.state(of: phone, myPort: 8082, connect: nil, now: at) == .other)
        #expect(PhonesLogic.state(of: asa, myPort: 8082, connect: nil, now: at) == .off)
        // No server for this session: never live, however it stands.
        #expect(PhonesLogic.state(of: asa, myPort: nil, connect: nil, now: at) == .off)
        #expect(PhonesLogic.state(of: phone, myPort: nil, connect: nil, now: at) == .other)
    }

    @Test func aConnectWaits30SecondsForTheAppThenSaysItFailed() {
        let c = ConnectRecord(phoneID: "u1", status: .connecting, port: 8082, at: Date(timeIntervalSince1970: 1))
        func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }
        #expect(PhonesLogic.state(of: asa, myPort: 8082, connect: c, now: at(20)) == .connecting)
        #expect(PhonesLogic.state(of: asa, myPort: 8082, connect: c, now: at(31)) == .failed(reason: PhonesLogic.connectTimedOut))
        #expect(PhonesLogic.state(of: asa, myPort: 8082, connect: c, now: at(40)) == .failed(reason: PhonesLogic.connectTimedOut))
        var live = asa
        live.livePort = 8082
        #expect(PhonesLogic.state(of: live, myPort: 8082, connect: c, now: at(2)) == .live)
        // A Connect to another server does not count for this one.
        #expect(PhonesLogic.state(of: asa, myPort: 8081, connect: c, now: at(2)) == .off)
        // Nor another phone's.
        #expect(PhonesLogic.state(of: test, myPort: 8082, connect: c, now: at(2)) == .off)
    }

    @Test func aFailedConnectSaysWhyAndAReleaseCopySaysSo() {
        let at = Date(timeIntervalSince1970: 0)
        let failed = ConnectRecord(phoneID: "RF8T1", status: .failed, port: 8082, at: at, error: "The phone is locked. Unlock it, then try again.")
        #expect(PhonesLogic.state(of: samsung, myPort: 8082, connect: failed, now: at) == .failed(reason: "The phone is locked. Unlock it, then try again."))
        var bare = failed
        bare.error = nil
        #expect(PhonesLogic.state(of: samsung, myPort: 8082, connect: bare, now: at) == .failed(reason: PhonesLogic.connectFailed))
        var release = failed
        release.isRelease = true
        #expect(PhonesLogic.state(of: samsung, myPort: 8082, connect: release, now: at) == .releaseCopy)
    }

    // MARK: The Connects

    /// A Connect whose server stops settles at once: under way or just failed, it says the server stopped for ten
    /// seconds; older, it goes. One whose server runs keeps the usual timers.
    @Test func aConnectWhoseServerStoppedSettlesAtOnce() {
        let at = Date(timeIntervalSince1970: 1_000_000)
        func settled(_ record: ConnectRecord, served: Set<Int> = [8081], after: TimeInterval = 0) -> ConnectRecord? {
            PhonesLogic.settledConnects(["p": record], servedPorts: served, at: at.addingTimeInterval(after))["p"]
        }
        let launching = ConnectRecord(phoneID: "p", status: .connecting, port: 8082, at: at, idsBefore: ["a"], isLaunching: true)
        let stopped = settled(launching)
        #expect(stopped == ConnectRecord(phoneID: "p", status: .failed, port: 8082, at: at, error: PhonesCopy.serverStopped, idsBefore: ["a"]))
        #expect(settled(ConnectRecord(phoneID: "p", status: .connecting, port: 8082, at: at.addingTimeInterval(-20)))?.error == PhonesCopy.serverStopped)
        // It says so for ten seconds, then the row goes back to where the phone stands.
        #expect(settled(stopped!, after: 10) != nil)
        #expect(settled(stopped!, after: 11) == nil)
        // A failure just before the server went is put down to it; an old one, still showing, just goes.
        let failed = ConnectRecord(phoneID: "p", status: .failed, port: 8082, at: at, error: PhonesCopy.unknownServer, detail: "x")
        #expect(settled(failed, after: 5)?.error == PhonesCopy.serverStopped && settled(failed, after: 5)?.detail == nil)
        #expect(settled(failed, after: 60) == nil)
        // Its server still running: the usual two minutes, and a launch however long it takes.
        #expect(settled(failed, served: [8082], after: 60) == failed)
        #expect(settled(failed, served: [8082], after: 121) == nil)
        #expect(settled(launching, served: [8082], after: 600) == launching)
        // A release build is what is on the phone, not a moment: it stays while its server runs.
        var release = failed
        release.isRelease = true
        #expect(settled(release, served: [8082], after: 3600) == release)
    }
}
