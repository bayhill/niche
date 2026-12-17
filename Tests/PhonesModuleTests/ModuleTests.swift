import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

private let udid = "00008130-0019A4E23C58802E"
private let folderA = "/w/app-a"
private let folderB = "/w/app-b"

/// Two app sessions as the plugin writes them: s1 in folder A under Claude 7367, s2 in folder B under Claude 39236.
private func sessions(at now: Date, build: SessionFile.Build? = nil, apps: SessionFile.Apps = SessionFile.Apps()) -> [SessionFile] {
    [
        SessionFile(sessionID: "s1", cwd: folderA, branch: "HB-1205-tidy-the-settings", projectName: "harbour-app",
                    isAppFolder: true, pid: 7367, updatedAt: ms(now), build: build, apps: apps),
        SessionFile(sessionID: "s2", cwd: folderB, branch: "develop", projectName: "harbour-app",
                    isAppFolder: true, pid: 39236, updatedAt: ms(now)),
    ]
}

@Suite("Phones module")
@MainActor
struct PhonesModuleTests {
    @Test func identity() {
        let module = PhonesModule.sample()
        #expect(module.id == .phones && module.id.rawValue == "phones")
        #expect(CoreSettings.optInModules.contains(.phones))
    }

    @Test func theSampleShowsTwoPhonesTwoServersAndABuild() {
        let module = PhonesModule.sample()
        #expect(module.placement == .page(order: PhonesModule.pageOrder))
        #expect(module.snapshot.phones.count == 2 && module.snapshot.servers.count == 2)
        #expect(module.snapshot.sessions.contains { $0.build?.status == .running })
        #expect(module.liveActivity?.priority == .progress)
        // Touching nothing: a fixture writes no request.
        #expect(module.send(.askFix, to: "sample-session-1", serial: nil, port: nil) == nil)
    }

    @Test func onHomeItHasSomethingOnlyWithAPhoneInReachOrAnAppSession() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let module = rig.module
        let at = rig.clock.now
        #expect(!module.hasHomeContent)
        module.snapshot = Snapshot(sessions: [SessionFile(sessionID: "s", cwd: "/x", isAppFolder: false, updatedAt: 1)], checkedAt: at)
        #expect(!module.hasHomeContent)
        module.snapshot.sessions[0].isAppFolder = true
        #expect(module.hasHomeContent)
        module.snapshot = Snapshot(phones: [Phone(name: "iPad", kind: .iPad, id: "U", link: .off)], checkedAt: at)
        #expect(!module.hasHomeContent)
        module.snapshot = Snapshot(phones: [Phone(name: "Pixel", kind: .android, id: "S1", link: .cable)], checkedAt: at)
        #expect(module.hasHomeContent)
        // Its tab stays whatever there is to show.
        #expect(module.placement == .page(order: PhonesModule.pageOrder))
    }

    // MARK: Polling

    @Test func eachAndroidPhoneIsAskedForItsOwnConnections() async {
        let tools = Tools()
        tools.answer("adb -s R5 shell ss", "0 0 [::ffff:127.0.0.1]:59482 [::ffff:127.0.0.1]:8081\n")
        tools.fail("adb -s P8 shell ss")
        let phones = [
            Phone(name: "SM-A556B", kind: .android, id: "R5", link: .cable), Phone(name: "Pixel 8", kind: .android, id: "P8", link: .cable),
        ]
        let tables = await PhonesModule.androidTables(of: phones, adb: URL(filePath: "/fake/bin/adb"), runner: tools.runner)
        // One that doesn't answer is left out: its connections can't be told.
        #expect(tables == ["R5": "0 0 [::ffff:127.0.0.1]:59482 [::ffff:127.0.0.1]:8081\n"])
        #expect(await PhonesModule.androidTables(of: phones, adb: nil, runner: tools.runner).isEmpty)
    }

    /// A lone iPhone beside another app on the server (here a device not paired): its name is looked up to tell its
    /// connections from that app's. Once answered, it is looked up again only after `namesRetry`, though that app's
    /// connection stays no phone's; devicectl's JSON is asked for once.
    @Test func aPhonesNameIsLookedUpAgainOnlyNowAndThen() async throws {
        let tools = Tools()
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        tools.answer(establishedLsof, """
        node 9465 alex 22u IPv6 0x7 0t0 TCP 10.10.100.98:8081->10.10.100.97:54176 (ESTABLISHED)
        node 9465 alex 23u IPv6 0x8 0t0 TCP 10.10.100.98:8081->10.10.100.31:41000 (ESTABLISHED)

        """)
        tools.answer("ifconfig", Fixtures.ifconfig)
        tools.answer("xcrun devicectl list devices", Fixtures.devicectlList)
        tools.answer("xcrun devicectl list devices -q --json-output", """
        {"result":{"devices":[{"hardwareProperties":{"udid":"\(udid)"},"connectionProperties":{"potentialHostnames":["Asas-iPhone.coredevice.local"]}}]}}
        """)
        tools.answer("dscacheutil -q host -a name Asas-iPhone.local", "name: asas-iphone.local\nip_address: 10.10.100.97\n\n")
        tools.answer("ioreg -p IOUSB", Fixtures.ioregUSB)
        let metro = FakeMetro([8081: #"[{"deviceName":"iPhone","id":"abc-1","reactNative":{"logicalDeviceId":"abc"}},{"deviceName":"Pixel 7","id":"x-1"}]"#])
        let rig = try Rig(tools: tools, metro: metro); defer { rig.cleanUp() }
        rig.module.restartedAt[udid] = rig.clock.function().addingTimeInterval(-60)
        await rig.module.refreshDevices()
        #expect(tools.lines("dscacheutil").count == 1)
        #expect(rig.module.presence[udid]?[8081]?.held == ["en0 10.10.100.97:54176"])
        for _ in 0..<3 {
            rig.clock.advance(3)
            await rig.module.refreshDevices()
        }
        #expect(tools.lines("dscacheutil").count == 1)
        rig.clock.advance(PhonesModule.lookupRetry)
        await rig.module.refreshDevices()
        #expect(tools.lines("dscacheutil").count == 1)
        rig.clock.advance(PhonesModule.namesRetry)
        await rig.module.refreshDevices()
        #expect(tools.lines("dscacheutil").count == 2)
        // devicectl's JSON is asked for again only after `namesRetry` too.
        #expect(tools.lines("xcrun devicectl list devices -q --json-output").count == 2)
    }

    @Test func phonesNamesAreLookedUpAllAtOnce() async {
        let tools = Tools()
        tools.answer("dscacheutil -q host -a name Manss-iPhone.local", "name: manss-iphone.local\nip_address: 192.168.1.97\n\n")
        tools.answer("dscacheutil -q host -a name Manss-iPad.local", "")
        let found = await PhonesModule.lookUp(
            [("A", "Manss-iPhone.local"), ("B", "Manss-iPad.local")], runner: tools.runner
        )
        // A name that gives no address is left out.
        #expect(found == ["A": ["192.168.1.97"]])
        #expect(tools.lines("dscacheutil").count == 2)
    }

    @Test func aReadingBuildsTheSnapshot() async throws {
        let tools = Tools()
        tools.answer(listenLsof, Fixtures.lsofListen.replacingOccurrences(of: "node 7001", with: "node 40618"))
        tools.fail(establishedLsof, status: 2)
        tools.answer("xcrun devicectl list devices", Fixtures.devicectlList)
        tools.answer("ioreg -p IOUSB", Fixtures.ioregUSB)
        tools.answer("adb devices -l", Fixtures.adbDevices)
        tools.answer("scutil --get LocalHostName", "Danas-MacBook-Air\n")
        tools.answer("git -C \(folderA) branch --show-current", "HB-1205-tidy-the-settings\n")
        tools.answer("git -C \(folderB) branch --show-current", "develop\n")
        let metro = FakeMetro([8081: Fixtures.metroList, 8082: "[]"])
        let processes = FakeProcesses(ps: Fixtures.psTable, folders: [9465: folderA, 40618: folderB])
        let rig = try Rig(tools: tools, metro: metro, processes: processes); defer { rig.cleanUp() }
        for session in sessions(at: rig.clock.now) { try rig.write(session) }

        await rig.module.readSessions()
        await rig.module.refreshDevices()
        let snapshot = rig.module.snapshot

        #expect(snapshot.macName == "danas-macbook-air.local")
        #expect(snapshot.sessions.map(\.sessionID) == ["s1", "s2"])
        #expect(snapshot.servers == [
            AppServer(port: 8081, pid: 9465, folder: folderA, branch: "HB-1205-tidy-the-settings", ownerSessionID: "s1"),
            AppServer(port: 8082, pid: 40618, folder: folderB, branch: "develop", ownerSessionID: "s2"),
        ])
        let iPhone = try #require(snapshot.phones.first { $0.id == udid })
        #expect(iPhone.name == "Åsa's iPhone" && iPhone.link == .cable && iPhone.livePort == 8081)
        #expect(snapshot.phones.first { $0.kind == .iPad }?.link == .off)
        #expect(snapshot.phones.first { $0.id == "RF8T1" }?.link == .cable)
        // adb came from the login shell's PATH; nothing ran by bare name.
        #expect(tools.calls.allSatisfy { $0.executable.path.hasPrefix("/") })
        #expect(tools.calls.contains { $0.executable.path == "/fake/bin/adb" })
        #expect(tools.calls.contains { $0.executable.path == "/fake/bin/git" })
        // The only iPhone paired: its app id is learned and kept, readable by the user alone.
        let ids = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: rig.paths.learnedDeviceIDs))
        #expect(ids == [udid: ["abc"]])
        #expect(posixMode(rig.paths.learnedDeviceIDs) == 0o600)
        // The login shell is asked once; devicectl waits for the slow round.
        await rig.module.refreshDevices()
        #expect(tools.lines("zsh").count == 1)
        let tables = { tools.lines("xcrun devicectl list").filter { !$0.contains("--json-output") }.count }
        #expect(tables() == 1)
        rig.clock.advance(11)
        await rig.module.refreshDevices()
        #expect(tables() == 2)
        // Phones in reach besides the iPhone: its name on the local network is asked for once, and with no app's
        // count unknown, never looked up.
        #expect(tools.lines("xcrun devicectl list devices -q --json-output").count == 1)
        #expect(tools.lines("dscacheutil").isEmpty)
    }

    @Test func aReadingNotesTheToolsTheMacLacks() async throws {
        // adb is on the login shell's PATH and devicectl answers: nothing is missing.
        let found = try Rig(); defer { found.cleanUp() }
        await found.module.refreshDevices()
        #expect(found.module.snapshot.missingTools.isEmpty)

        // No adb on PATH, and xcrun finds no devicectl.
        let tools = Tools(path: "/usr/bin")
        tools.fail("xcrun devicectl list devices", stderr: #"xcrun: error: unable to find utility "devicectl""#, status: 72)
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.missingTools == [.xcode, .adb])
        // Xcode installed since: the next slow round takes the note away.
        tools.answer("xcrun devicectl list devices", Fixtures.devicectlList)
        rig.clock.advance(11)
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.missingTools == [.adb])
    }

    @Test func aDeadConnectionIsNotLive() async throws {
        let tools = Tools()
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        tools.answer(establishedLsof, Fixtures.lsofEstablishedOldCable)
        tools.answer("ifconfig", Fixtures.ifconfig)
        tools.answer("ioreg -w0 -t -r -c IONetworkInterface", Fixtures.ioregNetworkTree)
        tools.answer("xcrun devicectl list devices", Fixtures.devicectlList)
        tools.answer("ioreg -p IOUSB", Fixtures.ioregUSB)
        let rig = try Rig(tools: tools, metro: FakeMetro([8081: Fixtures.metroList])); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.phones.first { $0.id == udid }?.livePort == nil)

        tools.answer(establishedLsof, Fixtures.lsofEstablishedCable)
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.phones.first { $0.id == udid }?.livePort == 8081)

        // lsof's "nothing found" (status 1, no output) is a reading: no connection, so not live.
        tools.answer(establishedLsof, CommandResult(status: 1))
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.phones.first { $0.id == udid }?.livePort == nil)
    }

    /// A server that stops listing the app while it still holds the connections it held while live (a locked Android
    /// phone's debugger connection drops for minutes): still live there, as changes still reach it. Once those
    /// connections close too, not live.
    @Test func aServerThatStopsListingTheAppKeepsItLiveWhileItsConnectionsHold() async throws {
        let tools = Tools()
        let three = """
        node 9465 alex 19u IPv6 0x2 0t0 TCP 172.20.34.106:8081->172.20.12.201:56456 (ESTABLISHED)
        node 9465 alex 20u IPv6 0x3 0t0 TCP 172.20.34.106:8081->172.20.12.201:56457 (ESTABLISHED)
        node 9465 alex 21u IPv6 0x4 0t0 TCP 172.20.34.106:8081->172.20.12.201:56458 (ESTABLISHED)

        """
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        tools.answer(establishedLsof, three)
        tools.answer("ifconfig", Fixtures.ifconfig)
        tools.answer("ioreg -w0 -t -r -c IONetworkInterface", Fixtures.ioregNetworkTree)
        tools.answer("xcrun devicectl list devices", Fixtures.devicectlList)
        tools.answer("ioreg -p IOUSB", Fixtures.ioregUSB)
        // The iPhone's app alone on the server.
        let metro = FakeMetro([8081: #"[{"deviceName":"iPhone","id":"abc-1","reactNative":{"logicalDeviceId":"abc"}}]"#])
        let rig = try Rig(tools: tools, metro: metro); defer { rig.cleanUp() }
        // Niche started the app a minute ago: seen first, it is live.
        rig.module.restartedAt[udid] = rig.clock.function().addingTimeInterval(-60)
        func live() -> Int? { rig.module.snapshot.phones.first { $0.id == udid }?.livePort }
        await rig.module.refreshDevices()
        #expect(live() == 8081)

        // No longer listed, one of the three still open: still live.
        metro.set(8081, "[]")
        tools.answer(establishedLsof, String(three.split(separator: "\n")[2]) + "\n")
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(live() == 8081)

        // A round that could not read the connections says nothing: still live, and still so once they read again.
        tools.fail(establishedLsof, status: 2)
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(live() == 8081)
        tools.answer(establishedLsof, String(three.split(separator: "\n")[2]) + "\n")
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(live() == 8081)

        // Every one it held closed: not live.
        tools.answer(establishedLsof, CommandResult(status: 1))
        rig.clock.advance(3)
        await rig.module.refreshDevices()
        #expect(live() == nil)
    }

    /// An Android app the server does not list (a locked phone's debugger connection gone): adb's connections to the
    /// server are its own while it is the one Android phone in reach, so two of them are a live app, one is not. Kept
    /// so, it is held to what a listed one is: adb's reverse to that server in place.
    @Test func anUnlistedAndroidAppIsLiveByAdbsConnections() async throws {
        let adbLine = { (port: Int) in "adb 50158 alex 12u IPv4 0x4 0t0 TCP 127.0.0.1:\(port)->127.0.0.1:8081 (ESTABLISHED)\n" }
        func rig(_ table: String, reverse: String = "UsbFfs tcp:8081 tcp:8081\n") throws -> Rig {
            let tools = Tools()
            tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
            tools.answer(establishedLsof, table)
            tools.answer("ifconfig", Fixtures.ifconfig)
            tools.answer("ioreg -w0 -t -r -c IONetworkInterface", Fixtures.ioregNetworkTree)
            tools.answer("adb devices -l", "List of devices attached\nRF8T1 device usb:1-1 product:x model:SM_S911B device:y\n\n")
            tools.answer("adb -s RF8T1 reverse --list", reverse)
            return try Rig(tools: tools, metro: FakeMetro([8081: "[]"]))
        }
        let two = try rig(adbLine(62287) + adbLine(61829)); defer { two.cleanUp() }
        await two.module.refreshDevices()
        #expect(two.module.snapshot.phones.first { $0.id == "RF8T1" }?.livePort == 8081)
        let one = try rig(adbLine(62287)); defer { one.cleanUp() }
        await one.module.refreshDevices()
        #expect(one.module.snapshot.phones.first { $0.id == "RF8T1" }?.livePort == nil)
        // Its reverse to that server gone: sockets that linger are no live app.
        let unreversed = try rig(adbLine(62287) + adbLine(61829), reverse: "UsbFfs tcp:8081 tcp:8082\n"); defer { unreversed.cleanUp() }
        await unreversed.module.refreshDevices()
        #expect(unreversed.module.snapshot.phones.first { $0.id == "RF8T1" }?.livePort == nil)
    }

    /// An Android app first seen: live only if the server sent it a load's code over one of adb's connections (read
    /// with nettop), else out of date; unread, the count is the guess, and out of date at first too.
    @Test func anAndroidAppFirstSeenIsLiveOnlyByItsDownload() async throws {
        let adbLine = { (port: Int) in "adb 50158 alex 12u IPv4 0x4 0t0 TCP 127.0.0.1:\(port)->127.0.0.1:8081 (ESTABLISHED)\n" }
        func reload(nettop: String?) async throws -> Bool? {
            let tools = Tools()
            tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
            tools.answer(establishedLsof, adbLine(62287) + adbLine(61829) + adbLine(61830))
            tools.answer("ifconfig", Fixtures.ifconfig)
            tools.answer("ioreg -w0 -t -r -c IONetworkInterface", Fixtures.ioregNetworkTree)
            tools.answer("adb devices -l", "List of devices attached\nRF8T1 device usb:1-1 product:x model:SM_S911B device:y\n\n")
            tools.answer("adb -s RF8T1 reverse --list", "UsbFfs tcp:8081 tcp:8081\n")
            if let nettop { tools.answer("nettop -p 9465", nettop) } else { tools.fail("nettop -p 9465") }
            let rig = try Rig(tools: tools, metro: FakeMetro([8081: "[]"]))
            defer { rig.cleanUp() }
            await rig.module.refreshDevices()
            return rig.module.snapshot.phones.first { $0.id == "RF8T1" }?.needsReload
        }
        let head = ",bytes_in,bytes_out,\nnode.9465,1,2,\n"
        #expect(try await reload(nettop: head + "tcp4 127.0.0.1:8081<->127.0.0.1:61829,409,24379521,\n") == false)
        #expect(try await reload(nettop: head + "tcp4 127.0.0.1:8081<->127.0.0.1:61829,409,3610,\n") == true)
        #expect(try await reload(nettop: nil) == true)
    }

    /// Beside an emulator, adb's connections can't be told apart, so the Android phone is asked for its own table,
    /// whose connections are then its own.
    @Test func anAndroidPhoneBesideAnEmulatorIsCountedByItsOwnTable() async throws {
        let adbLine = { (port: Int) in "adb 50158 alex 12u IPv4 0x4 0t0 TCP 127.0.0.1:\(port)->127.0.0.1:8081 (ESTABLISHED)\n" }
        let tools = Tools()
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        tools.answer(establishedLsof, adbLine(62287) + adbLine(61829) + adbLine(61830))
        tools.answer("ifconfig", Fixtures.ifconfig)
        tools.answer("ioreg -w0 -t -r -c IONetworkInterface", Fixtures.ioregNetworkTree)
        tools.answer(
            "adb devices -l",
            "List of devices attached\nRF8T1 device usb:1-1 product:x model:SM_S911B device:y\nemulator-5554 device product:sdk model:sdk device:emu\n\n"
        )
        tools.answer("adb -s RF8T1 reverse --list", "UsbFfs tcp:8081 tcp:8081\n")
        tools.answer("adb -s RF8T1 shell ss", "0 0 [::ffff:127.0.0.1]:59482 [::ffff:127.0.0.1]:8081\n")
        let rig = try Rig(tools: tools, metro: FakeMetro([8081: "[]"])); defer { rig.cleanUp() }
        // Its app was live there a round ago, by adb's connections.
        var was = Presence(pid: 9465, at: rig.clock.function().addingTimeInterval(-3))
        was.held = ["adb 62287"]
        rig.module.presence = ["RF8T1": [8081: was]]
        rig.module.presenceLoaded = true
        await rig.module.refreshDevices()
        #expect(tools.lines("adb -s RF8T1 shell ss").count == 1)
        #expect(rig.module.presence["RF8T1"]?[8081]?.opened.map { Set($0.keys) } == ["ss 59482"])
    }

    @Test func sessionFilesAreFreshAliveOrGone() async throws {
        let rig0 = try Rig(processes: FakeProcesses(alive: [100, 200]))
        defer { rig0.cleanUp() }
        let now = rig0.clock.now
        func file(_ id: String, age: TimeInterval, pid: Int32?) -> SessionFile {
            SessionFile(sessionID: id, cwd: "/w/\(id)", isAppFolder: true, pid: pid, updatedAt: ms(now) - age * 1000)
        }
        try rig0.write(file("fresh", age: 5, pid: 100))
        try rig0.write(file("nopid", age: 1, pid: nil))
        try rig0.write(file("stale", age: 61, pid: 200))
        try rig0.write(file("dead", age: 1, pid: 300))
        try rig0.write(file("old", age: 2 * 86_400, pid: 100))
        let junk = rig0.paths.sessions.appending(path: "junk.json")
        try Data("{".utf8).write(to: junk)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: junk.path)
        try Data("{}".utf8).write(to: rig0.paths.sessions.appending(path: "fresh.json.tmp"))
        // A write the plugin never finished, a day ago.
        let leftover = rig0.paths.sessions.appending(path: "gone.json.tmp")
        try Data("{".utf8).write(to: leftover)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: leftover.path)

        await rig0.module.readSessions()
        #expect(rig0.module.snapshot.sessions.map(\.sessionID) == ["fresh", "nopid"])
        let left = try FileManager.default.contentsOfDirectory(atPath: rig0.paths.sessions.path).sorted()
        #expect(left == ["dead.json", "fresh.json", "fresh.json.tmp", "nopid.json", "stale.json"])
    }

    /// A session file of another contract version is skipped, whatever it holds, and its version reported once.
    @Test func aSessionFileOfAnotherVersionIsSkipped() async throws {
        let rig = try Rig(processes: FakeProcesses(alive: [100])); defer { rig.cleanUp() }
        let now = rig.clock.now
        try rig.write(SessionFile(sessionID: "one", cwd: "/w/one", isAppFolder: true, pid: 100, updatedAt: ms(now)))
        try rig.write(SessionFile(version: 2, sessionID: "two", cwd: "/w/two", isAppFolder: true, pid: 100, updatedAt: ms(now)))
        // A version 3 file in a shape this Niche cannot read at all: still a version, not a broken file.
        try Data(#"{"version":3,"session":{"id":"three"}}"#.utf8).write(to: rig.paths.session("three"))

        // A version 0 file from a plugin long gone: not live, so no one is told to restart it.
        try Data(#"{"version":0,"pid":100,"updatedAt":0}"#.utf8).write(to: rig.paths.session("zero"))

        let (sessions, others, live) = await PhonesModule.loadSessions(folder: rig.paths.sessions, now: now, processes: FakeProcesses(alive: [100]))
        #expect(sessions.map(\.sessionID) == ["one"])
        #expect(others == [0, 2, 3])
        #expect(live == [2], "version 2 is live; 3 says nothing of when it was written; 0 is long quiet")
        await rig.module.readSessions()
        await rig.module.readSessions()
        #expect(rig.module.snapshot.sessions.map(\.sessionID) == ["one"])
        #expect(rig.module.loggedVersions == [0, 2, 3])
        #expect(rig.module.snapshot.otherPluginVersions == [2])
        rig.module.apply(phones: [], macName: nil)
        #expect(rig.module.snapshot.otherPluginVersions == [2], "a device reading keeps what the session reading found")
        #expect(FileManager.default.fileExists(atPath: rig.paths.session("two").path))
    }

    /// Leftover temporary files in a request folder go a day later; the folder stays while its session does.
    @Test func leftoverRequestTemporaryFilesAreRemovedADayLater() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let fm = FileManager.default, now = rig.clock.now
        try rig.write(SessionFile(sessionID: "s1", cwd: "/w/s1", updatedAt: ms(now)))
        let folder = rig.paths.requests(for: "s1")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appending(path: ".1-x.json.AB12CD34.tmp"), new = folder.appending(path: ".2-y.json.EF56AB78.tmp")
        for url in [old, new] { try Data("{".utf8).write(to: url) }
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: old.path)
        await PhonesModule.pruneRequests(paths: rig.paths, now: now)
        #expect(try fm.contentsOfDirectory(atPath: folder.path) == [new.lastPathComponent])
    }

    @Test func theHeartbeatIsWrittenWhileRunningAndRemovedOnStop() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.module.start(rig.env.context(for: .phones))
        await rig.module.start(rig.env.context(for: .phones))
        let url = rig.paths.heartbeat
        await waitFor { FileManager.default.fileExists(atPath: url.path) }
        let beat = try BuildWatchJSON.decodeHeartbeat(Data(contentsOf: url))
        #expect(beat == NicheHeartbeat(pid: 4242, updatedAt: rig.clock.now.milliseconds))
        #expect(posixMode(url) == 0o600)
        #expect(posixMode(rig.paths.root) == 0o700)
        rig.module.stop()
        rig.module.stop()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// The device loop's waits are 3, 15 or 60 s; the sessions' 2 s and the heartbeat's 5 s are not among them.
    private func lastDeviceWait(_ sleeps: SleepLog) -> Duration? {
        sleeps.durations.last { [3, 15, 60].map(Duration.seconds).contains($0) }
    }

    @Test func pollingRunsFasterWhileTheCardShows() async throws {
        let tools = Tools()
        let sleeps = SleepLog()
        let rig = try Rig(tools: tools, sleeps: sleeps); defer { rig.cleanUp() }
        let readings = { tools.lines(listenLsof).count }
        await rig.module.start(rig.env.context(for: .phones))
        await waitFor { lastDeviceWait(sleeps) != nil }
        #expect(lastDeviceWait(sleeps) == .seconds(60) && readings() == 1)
        // An app session turns up while the loop waits a minute: it reads at once, then every 15 s.
        try rig.write(SessionFile(sessionID: "s1", cwd: folderA, isAppFolder: true, pid: 7367, updatedAt: ms(rig.clock.now)))
        await rig.module.readSessions()
        await waitFor { lastDeviceWait(sleeps) == .seconds(15) }
        #expect(lastDeviceWait(sleeps) == .seconds(15) && readings() == 2)
        // The card shows: at once, then every 3 s.
        rig.module.cardAppeared()
        await waitFor { lastDeviceWait(sleeps) == .seconds(3) }
        #expect(lastDeviceWait(sleeps) == .seconds(3) && readings() == 3)
        // A second view and the card going: no extra reading; the next wait is the longer one again.
        rig.module.cardAppeared()
        rig.module.cardDisappeared()
        rig.module.cardDisappeared()
        try await Task.sleep(for: .milliseconds(50))
        #expect(readings() == 3 && rig.module.deviceInterval == .seconds(15))
    }

    // MARK: Connect

    /// A module whose snapshot already holds the phones, the two servers and the sessions.
    private func connectRig(
        tools: Tools, apps: SessionFile.Apps = SessionFile.Apps(), runner: (any CommandRunning)? = nil
    ) throws -> Rig {
        let rig = try Rig(tools: tools, runner: runner)
        let now = rig.clock.now
        rig.module.snapshot = Snapshot(
            phones: [
                Phone(name: "Åsa's iPhone", kind: .iPhone, id: udid, link: .cable),
                Phone(name: "SM S911B", kind: .android, id: "RF8T1", link: .cable),
            ],
            servers: [
                AppServer(port: 8081, pid: 9465, folder: folderB, branch: "develop", ownerSessionID: "s2"),
                AppServer(port: 8082, pid: 40618, folder: folderA, branch: "HB-1205-tidy-the-settings", ownerSessionID: "s1"),
            ],
            sessions: sessions(at: now, apps: apps), macName: "danas-macbook-air.local", checkedAt: now
        )
        return rig
    }

    @Test func connectingAnIPhoneLaunchesTheAppPointedAtTheMac() async throws {
        let tools = Tools()
        let rig = try connectRig(tools: tools, apps: SessionFile.Apps(ios: "harbourApp")); defer { rig.cleanUp() }
        let phone = rig.module.snapshot.phones[0]
        await rig.module.connect(phone, to: 8082)
        #expect(tools.lines("xcrun") == [
            "xcrun devicectl device process launch --terminate-existing --device \(udid) harbourApp -- -RCT_jsLocation danas-macbook-air.local:8082",
        ])
        #expect(rig.module.connects[udid]?.status == .connecting)
        #expect(rig.module.card.rows.first?.detail == "Opening the app with HB-1205…")
    }

    @Test func anIPhoneWithNoStoredIDIsFoundByTheProjectName() async throws {
        let tools = Tools()
        tools.answer("xcrun devicectl device info apps", Fixtures.devicectlApps)
        tools.fail("xcrun devicectl device process launch", stderr: Fixtures.launchErrorLocked)
        let rig = try connectRig(tools: tools); defer { rig.cleanUp() }
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8082)
        #expect(tools.lines("xcrun devicectl device process launch").first?.contains(" harbourApp -- ") == true)
        let record = try #require(rig.module.connects[udid])
        #expect(record.status == .failed && record.error == "The phone is locked. Unlock it, then try again.")
        #expect(record.detail == "ERROR: The device is locked.")
        let row = try #require(rig.module.card.rows.first)
        #expect(row.detail == "The phone is locked. Unlock it, then try again.")
        #expect(row.buttons.map(\.title) == ["Try Again"])
    }

    @Test func connectingAnAndroidPhoneReversesThePortsAndRestartsTheApp() async throws {
        let tools = Tools()
        tools.answer("adb -s RF8T1 shell dumpsys package", Fixtures.dumpsysDebug)
        let apps = SessionFile.Apps(android: "com.example.harbourapp", androidPort: 8083)
        let rig = try connectRig(tools: tools, apps: apps); defer { rig.cleanUp() }
        await rig.module.connect(rig.module.snapshot.phones[1], to: 8082)
        #expect(tools.lines("adb") == [
            "adb -s RF8T1 shell dumpsys package com.example.harbourapp",
            "adb -s RF8T1 reverse tcp:8081 tcp:8082",
            "adb -s RF8T1 reverse tcp:8082 tcp:8082",
            "adb -s RF8T1 reverse tcp:8083 tcp:8082",
            "adb -s RF8T1 shell am force-stop com.example.harbourapp",
            "adb -s RF8T1 shell monkey -p com.example.harbourapp -c android.intent.category.LAUNCHER 1",
        ])
        #expect(tools.calls.filter { $0.executable.lastPathComponent == "adb" }.allSatisfy { $0.executable.path == "/fake/bin/adb" })
        #expect(rig.module.connects["RF8T1"]?.status == .connecting)
    }

    /// Turning the module off mid-Connect: the step running ends on its own, no further step starts, and nothing is
    /// left showing.
    @Test func stoppingCancelsAConnectUnderWay() async throws {
        let tools = Tools()
        tools.answer("adb -s RF8T1 shell dumpsys package", Fixtures.dumpsysDebug)
        let gated = GatedRunner(tools, holding: "adb -s RF8T1 shell dumpsys package")
        let apps = SessionFile.Apps(android: "com.example.harbourapp")
        let rig = try connectRig(tools: tools, apps: apps, runner: gated); defer { rig.cleanUp() }
        rig.module.perform(.show(phoneID: "RF8T1", port: 8082))
        await waitFor { gated.held > 0 }
        #expect(rig.module.connects["RF8T1"]?.status == .connecting)
        rig.module.stop()
        gated.open()
        await waitFor { rig.module.inFlight.isEmpty }
        #expect(tools.lines("adb") == ["adb -s RF8T1 shell dumpsys package com.example.harbourapp"])
        #expect(rig.module.connects["RF8T1"] == nil && rig.module.sentTo["RF8T1"] == nil)
        #expect(rig.module.actionTasks.isEmpty)
    }

    @Test func stoppingCancelsAnIPhoneLaunchsOutcome() async throws {
        let tools = Tools()
        let gated = GatedRunner(tools, holding: "xcrun devicectl device process launch")
        let rig = try connectRig(tools: tools, apps: SessionFile.Apps(ios: "harbourApp"), runner: gated); defer { rig.cleanUp() }
        rig.module.perform(.show(phoneID: udid, port: 8082))
        await waitFor { gated.held > 0 }
        rig.module.stop()
        gated.open()
        await waitFor { rig.module.inFlight.isEmpty }
        #expect(rig.module.connects[udid] == nil && rig.module.sentTo[udid] == nil && rig.module.restartedAt[udid] == nil)
    }

    /// The server stops while a Connect is under way: the row says so at the next reading, offers no Try Again, and
    /// ten seconds later goes back to where the phone stands, with its usual choices.
    @Test func aServerThatStopsMidConnectSaysSoAndOffersNoTryAgain() async throws {
        let tools = Tools()
        let rig = try connectRig(tools: tools, apps: SessionFile.Apps(ios: "harbourApp")); defer { rig.cleanUp() }
        let phones = rig.module.snapshot.phones
        await rig.module.connect(phones[0], to: 8082)
        #expect(rig.module.connects[udid]?.status == .connecting)

        // The reading finds 8082 gone (and, here, 8081 too: the module's own readings hold no servers).
        rig.module.apply(phones: phones, macName: "danas-macbook-air.local")
        let row = try #require(rig.module.card.rows.first)
        #expect(row.detail == PhonesCopy.serverStopped && row.buttons.isEmpty)

        rig.clock.advance(11)
        rig.module.apply(phones: phones, macName: "danas-macbook-air.local")
        #expect(rig.module.connects[udid] == nil)
        #expect(rig.module.card.rows.first?.detail != PhonesCopy.serverStopped)
    }

    /// Pressed for a server that has gone by the time the Connect asks it: said as such, never as a folder with no app.
    @Test func aConnectToAServerAlreadyGoneSaysItStopped() async throws {
        let tools = Tools()
        let rig = try connectRig(tools: tools, apps: SessionFile.Apps(ios: "harbourApp")); defer { rig.cleanUp() }
        rig.module.snapshot.servers.removeAll { $0.port == 8082 }
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8082)
        #expect(tools.lines("xcrun").isEmpty)
        #expect(rig.module.connects[udid]?.error == PhonesCopy.serverStopped)
        let row = try #require(rig.module.card.rows.first)
        #expect(row.detail == PhonesCopy.serverStopped && row.buttons.isEmpty)
    }

    @Test func aReleaseCopyStopsTheConnectAndOffersTheDebugBuild() async throws {
        let tools = Tools()
        tools.answer("adb -s RF8T1 shell pm list packages", Fixtures.adbPackageList)
        tools.answer("adb -s RF8T1 shell dumpsys package", Fixtures.dumpsysRelease)
        let rig = try connectRig(tools: tools); defer { rig.cleanUp() }
        await rig.module.connect(rig.module.snapshot.phones[1], to: 8082)
        #expect(tools.lines("adb") == [
            "adb -s RF8T1 shell pm list packages -3",
            "adb -s RF8T1 shell dumpsys package com.example.harbourapp",
        ])
        #expect(rig.module.connects["RF8T1"]?.isRelease == true)
        let row = try #require(rig.module.card.rows.first { $0.id == "RF8T1" })
        let button = try #require(row.buttons.first)
        #expect(button.title == "Put the Debug Build Back" && button.action == .debugBack(phoneID: "RF8T1", port: 8082))

        rig.module.perform(button.action)
        #expect(rig.module.connects["RF8T1"] == nil)
        let files = try FileManager.default.contentsOfDirectory(at: rig.paths.requests(for: "s1"), includingPropertiesForKeys: nil)
        let request = try BuildWatchJSON.decodeRequest(Data(contentsOf: try #require(files.first)))
        #expect(request == BuildWatchRequest(kind: .debugBack, serial: "RF8T1", port: 8082, at: rig.clock.now.milliseconds))
    }

    @Test func anIOSBuildThatFinishesConnectsItsPhoneOnce() async throws {
        let tools = Tools()
        let rig = try connectRig(tools: tools, apps: SessionFile.Apps(ios: "harbourApp")); defer { rig.cleanUp() }
        let now = rig.clock.now
        // Running at the first reading, then done: connected once.
        var build = SessionFile.Build(platform: .iOS, target: "Åsa's iPhone", status: .running, startedAt: ms(now) - 90_000, port: 8082)
        for session in sessions(at: now, build: build, apps: SessionFile.Apps(ios: "harbourApp")) { try rig.write(session) }
        await rig.module.readSessions()
        build.status = .done
        build.endedAt = ms(now) - 5_000
        for session in sessions(at: now, build: build, apps: SessionFile.Apps(ios: "harbourApp")) { try rig.write(session) }
        await rig.module.readSessions()
        await waitFor { !tools.lines("xcrun devicectl device process launch").isEmpty }
        await rig.module.readSessions()
        try await Task.sleep(for: .milliseconds(50))
        #expect(tools.lines("xcrun devicectl device process launch").count == 1)
        #expect(tools.lines("xcrun").first?.hasSuffix("danas-macbook-air.local:8082") == true)
    }

    @Test func anOldOrAndroidBuildIsNotConnected() async throws {
        let tools = Tools()
        let rig = try connectRig(tools: tools, apps: SessionFile.Apps(ios: "harbourApp")); defer { rig.cleanUp() }
        let now = rig.clock.now
        let old = SessionFile.Build(platform: .iOS, target: "Åsa's iPhone", status: .done, startedAt: ms(now) - 300_000,
                                    endedAt: ms(now) - 121_000)
        try rig.write(sessions(at: now, build: old)[0])
        await rig.module.readSessions()
        let android = SessionFile.Build(platform: .android, status: .done, startedAt: ms(now) - 60_000, endedAt: ms(now) - 1_000)
        try rig.write(sessions(at: now, build: android)[0])
        await rig.module.readSessions()
        try await Task.sleep(for: .milliseconds(50))
        #expect(tools.lines("xcrun").isEmpty && tools.lines("adb").isEmpty)
    }

    // MARK: Requests

    @Test func requestsAreWrittenWithTheRightShapeAndPermissions() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let url = try #require(rig.module.send(.askFix, to: "s1", serial: nil, port: nil))
        let folder = rig.paths.requests(for: "s1")
        #expect(url.deletingLastPathComponent().path == folder.path)
        #expect(url.lastPathComponent.hasPrefix("\(rig.clock.now.milliseconds)-") && url.pathExtension == "json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(Set(object.keys) == ["version", "kind", "serial", "port", "platform", "at"])
        #expect((object["version"] as? NSNumber)?.intValue == 1)
        #expect(object["kind"] as? String == "ask-fix" && object["serial"] is NSNull && object["port"] is NSNull)
        #expect(object["platform"] is NSNull)
        #expect((object["at"] as? NSNumber)?.int64Value == rig.clock.now.milliseconds)
        #expect(posixMode(url) == 0o600)
        #expect(posixMode(folder) == 0o700)
        // Nothing half-written is left beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [url.lastPathComponent])
        // A session id that is not one folder name is refused.
        #expect(rig.module.send(.askFix, to: "../x", serial: nil, port: nil) == nil)
    }

    @Test func dismissingAFailedBuildClearsTheWingAndTellsTheSession() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let now = rig.clock.now
        let failed = SessionFile.Build(platform: .iOS, status: .failed, startedAt: ms(now) - 60_000, endedAt: ms(now) - 2_000,
                                       errorKind: .signing)
        try rig.write(sessions(at: now, build: failed)[0])
        await rig.module.readSessions()
        #expect(rig.module.liveActivity?.priority == .attention)
        #expect(rig.module.card.rows.last?.detail == PhonesCopy.buildError(.signing))

        rig.module.perform(.dismissBuild(sessionID: "s1", platform: .iOS))
        #expect(rig.module.liveActivity == nil)
        #expect(rig.module.card.build == nil)
        let files = try FileManager.default.contentsOfDirectory(at: rig.paths.requests(for: "s1"), includingPropertiesForKeys: nil)
        #expect(try files.map { try BuildWatchJSON.decodeRequest(Data(contentsOf: $0)).kind } == [.dismissBuild])
        // The next reading of the same file keeps it dismissed.
        await rig.module.readSessions()
        #expect(rig.module.liveActivity == nil)
    }

    // MARK: Tools

    @Test func theLoginShellPathIsReadPastItsNoise() async {
        let parsed = ToolPaths.parse(shellOutput: "Welcome\n__NICHE__/opt/homebrew/bin:/usr/bin\n__NICHE__/sdk\n")
        #expect(parsed.path == "/opt/homebrew/bin:/usr/bin" && parsed.androidHome == "/sdk")
        #expect(ToolPaths.parse(shellOutput: "").path == nil)

        let tools = Tools(path: "/usr/bin")
        tools.answer("zsh -lic", "__NICHE__/usr/bin:/fake/bin\n__NICHE__/fake/sdk\n")
        let found = await ToolPaths.resolve(
            runner: tools.runner, home: URL(filePath: "/fake/home"), appEnvironment: [:],
            isExecutable: { $0 == "/fake/sdk/platform-tools/adb" }
        )
        #expect(found.adb?.path == "/fake/sdk/platform-tools/adb")
        #expect(found.git.path == "/usr/bin/git")

        let silent = Tools()
        silent.fail("zsh -lic")
        let fallback = await ToolPaths.resolve(runner: silent.runner, home: URL(filePath: "/h"), appEnvironment: [:], isExecutable: { _ in false })
        #expect(fallback.path == ToolPaths.fallbackPath && fallback.adb == nil)
    }
}

@Suite("Phones wing")
struct PhonesActivityTests {
    let now = Date(timeIntervalSince1970: 1_764_763_200)

    private func session(_ build: SessionFile.Build, app: Bool = true) -> [SessionFile] {
        [SessionFile(sessionID: "s", cwd: "/w", isAppFolder: app, updatedAt: ms(now), build: build)]
    }

    @Test func aRunningBuildShowsItsProgress() throws {
        let build = SessionFile.Build(platform: .iOS, status: .running, startedAt: ms(now) - 42_000, estimateMs: 150_000)
        let activity = try #require(PhonesActivity.make(sessions: session(build), dismissed: [], now: now))
        #expect(activity.priority == .progress && activity.module == .phones)
        guard case .progress(let value) = activity.leading else { Issue.record("not a ring"); return }
        #expect(abs(value - 0.28) < 0.0001)
        #expect(activity.trailing == .symbol("apple.logo", tint: .secondary) && activity.trailingText == "0:42")
        #expect(activity.updatedAt == build.startedDate && activity.expiresAt == nil)

        let long = SessionFile.Build(platform: .android, status: .running, startedAt: ms(now) - 400_000, estimateMs: 150_000)
        let capped = try #require(PhonesActivity.make(sessions: session(long), dismissed: [], now: now))
        #expect(capped.leading == .progress(0.95) && capped.trailing == .image(AndroidRobot.image(tint: .secondary)))
        #expect(capped.trailingText == "6:40")
        #expect(PhonesActivity.make(sessions: session(build, app: false), dismissed: [], now: now) == nil)
    }

    @Test func aFailedBuildAsksForAttentionForTenMinutes() throws {
        let build = SessionFile.Build(platform: .android, status: .failed, startedAt: ms(now) - 100_000, endedAt: ms(now) - 60_000)
        let activity = try #require(PhonesActivity.make(sessions: session(build), dismissed: [], now: now))
        #expect(activity.priority == .attention)
        #expect(activity.leading == .symbol("exclamationmark.triangle.fill", tint: .warning))
        #expect(activity.expiresAt == build.endedDate?.addingTimeInterval(600))
        #expect(PhonesActivity.make(sessions: session(build), dismissed: [], now: now.addingTimeInterval(541)) == nil)
        #expect(PhonesActivity.make(sessions: session(build), dismissed: ["s@Android@\(Int64(build.startedAt))"], now: now) == nil)
    }

    @Test func aFinishedBuildSaysSoBriefly() throws {
        let build = SessionFile.Build(platform: .iOS, status: .done, startedAt: ms(now) - 100_000, endedAt: ms(now) - 10_000)
        let activity = try #require(PhonesActivity.make(sessions: session(build), dismissed: [], now: now))
        #expect(activity.priority == .passive && activity.leading == .symbol("checkmark.circle.fill", tint: .success))
        #expect(activity.expiresAt == build.endedDate?.addingTimeInterval(30))
        #expect(PhonesActivity.make(sessions: session(build), dismissed: [], now: now.addingTimeInterval(21)) == nil)
    }
}
