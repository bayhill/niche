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
            // Two apps on 8081 (a simulator and the iPhone), none on 8082.
            AppServer(port: 8081, pid: 9465, folder: folderA, branch: "HB-1205-tidy-the-settings", ownerSessionID: "s1", apps: 2),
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
        #expect(tools.lines("xcrun devicectl list").count == 1)
        rig.clock.advance(11)
        await rig.module.refreshDevices()
        #expect(tools.lines("xcrun devicectl list").count == 2)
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

        let (sessions, others) = await PhonesModule.loadSessions(folder: rig.paths.sessions, now: now, processes: FakeProcesses(alive: [100]))
        #expect(sessions.map(\.sessionID) == ["one"])
        #expect(others == [2, 3])
        await rig.module.readSessions()
        await rig.module.readSessions()
        #expect(rig.module.snapshot.sessions.map(\.sessionID) == ["one"])
        #expect(rig.module.loggedVersions == [2, 3])
        #expect(FileManager.default.fileExists(atPath: rig.paths.session("two").path))
    }

    /// A stopped server's owner marker and log go once a day old; a listening one's never, however old.
    @Test func aStoppedServersFilesAreRemovedADayLater() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let fm = FileManager.default, now = rig.clock.now
        try fm.createDirectory(at: rig.paths.servers, withIntermediateDirectories: true)
        func write(_ port: Int, age: TimeInterval) throws {
            for url in [rig.paths.ownerMarker(port: port), rig.paths.serverLog(port: port)] {
                try Data("1 2\n".utf8).write(to: url)
                try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
            }
        }
        try write(8081, age: 2 * 86_400)  // still listening
        try write(8082, age: 2 * 86_400)  // stopped a while ago
        try write(8083, age: 60)  // just started, not listening yet
        await PhonesModule.pruneServers(paths: rig.paths, listening: [8081], now: now)
        let left = try fm.contentsOfDirectory(atPath: rig.paths.servers.path).sorted()
        #expect(left == ["8081.log", "8081.owner", "8083.log", "8083.owner"])

        // Leftover temporary files in a request folder go a day later too; the folder stays while its session does.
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

    // MARK: Ownership

    @Test func aServerStartedForASessionBelongsToItByItsMarker() async throws {
        let tools = Tools()
        tools.answer(listenLsof, "node 50011 alex 15u IPv6 0x1 0t0 TCP *:8083 (LISTEN)\n")
        let processes = FakeProcesses(ps: Fixtures.psTableStartedServer, folders: [50011: "/elsewhere"])
        let rig = try Rig(tools: tools, metro: FakeMetro([8083: "[]"]), processes: processes); defer { rig.cleanUp() }
        for session in sessions(at: rig.clock.now) { try rig.write(session) }
        try FileManager.default.createDirectory(at: rig.paths.servers, withIntermediateDirectories: true)
        try Fixtures.ownerMarker.write(to: rig.paths.ownerMarker(port: 8083), atomically: true, encoding: .utf8)
        await rig.module.readSessions()
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.servers.first?.ownerSessionID == "s2")

        // A marker from an earlier server on the port, whose starter is not this server's ancestor, says nothing.
        try "4444 39236\n".write(to: rig.paths.ownerMarker(port: 8083), atomically: true, encoding: .utf8)
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.servers.first?.ownerSessionID == nil)
    }

    @Test func aMarkerAnOlderPluginLeftInTmpStillCountsWhileTheNewOneIsMissing() async throws {
        let tools = Tools()
        tools.answer(listenLsof, "node 50011 alex 15u IPv6 0x1 0t0 TCP *:8083 (LISTEN)\n")
        let processes = FakeProcesses(ps: Fixtures.psTableStartedServer, folders: [50011: "/elsewhere"])
        let rig = try Rig(tools: tools, metro: FakeMetro([8083: "[]"]), processes: processes); defer { rig.cleanUp() }
        for session in sessions(at: rig.clock.now) { try rig.write(session) }
        let legacy = BuildWatchPaths.legacyOwnerMarker(port: 8083, in: rig.legacyMarkers)
        #expect(legacy.lastPathComponent == "build-watch-metro-8083.owner")
        try Fixtures.ownerMarker.write(to: legacy, atomically: true, encoding: .utf8)
        await rig.module.readSessions()
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.servers.first?.ownerSessionID == "s2")

        // The per-user marker wins over the old one.
        try FileManager.default.createDirectory(at: rig.paths.servers, withIntermediateDirectories: true)
        try "4444 39236\n".write(to: rig.paths.ownerMarker(port: 8083), atomically: true, encoding: .utf8)
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.servers.first?.ownerSessionID == nil)
    }

    @Test func startOneRunsTheServerDetachedAndNotesItsOwner() async throws {
        let tools = Tools()
        tools.answer(listenLsof, Fixtures.lsofListen)
        let rig = try Rig(tools: tools, metro: FakeMetro([8081: "[]", 8082: "[]"])); defer { rig.cleanUp() }
        for session in sessions(at: rig.clock.now) { try rig.write(session) }
        await rig.module.readSessions()
        await rig.module.refreshDevices()
        let s1 = try #require(rig.module.snapshot.sessions.first)

        await rig.module.startServer(for: s1)
        let call = try #require(tools.calls.last)
        let marker = rig.paths.ownerMarker(port: 8083).path
        let log = rig.paths.serverLog(port: 8083).path
        #expect(marker.hasSuffix("/AppSupport/build-watch/servers/8083.owner") && log.hasSuffix("/AppSupport/build-watch/servers/8083.log"))
        #expect(posixMode(rig.paths.servers) == 0o700)
        #expect(call.executable.path == "/bin/sh")
        #expect(Array(call.arguments.dropFirst(2)) == ["sh", folderA, "8083", "7367", marker, "/fake/bin/npx", log])
        #expect(call.arguments[1].hasPrefix("umask 077; "))
        #expect(call.arguments[1].contains(#"nohup "$5" --no-install react-native start --port "$2" > "$6" 2>&1 < /dev/null & echo "$! $3" > "$4""#))
        #expect(call.environment?["PATH"] == "/fake/bin:/usr/bin")
        #expect(rig.module.starts["s1"]?.port == 8083)

        // A second press for the other session takes the next port.
        await rig.module.startServer(for: rig.module.snapshot.sessions[1])
        #expect(rig.module.starts["s2"]?.port == 8084)
    }

    /// The start script itself, run by the real shell in a temporary folder, with `/usr/bin/true` standing in for npx:
    /// a folder without React Native installed is refused before npx runs (so npx can never download it), one with it
    /// installed in a folder above (a workspace) starts.
    @Test func startScriptRefusesAFolderWithoutReactNativeInstalled() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let fm = FileManager.default
        let workspace = env.root.appending(path: "workspace", directoryHint: .isDirectory)
        let app = workspace.appending(path: "packages/app", directoryHint: .isDirectory)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        let marker = env.root.appending(path: "8083.owner"), log = env.root.appending(path: "8083.log")
        func start() async -> CommandResult {
            await ProcessCommandRunner().run(
                URL(filePath: "/bin/sh"),
                arguments: ["-c", PhonesModule.startScript, "sh", app.path, "8083", "7367", marker.path, "/usr/bin/true", log.path],
                timeout: .seconds(10)
            )
        }

        let refused = await start()
        #expect(refused.status == 4)
        #expect(PhonesModule.startError(status: refused.status) == PhonesCopy.StartError.notInstalled)
        #expect(!fm.fileExists(atPath: log.path) && !fm.fileExists(atPath: marker.path))

        let bin = workspace.appending(path: "node_modules/.bin", directoryHint: .isDirectory)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let cli = bin.appending(path: "react-native")
        try Data("#!/bin/sh\n".utf8).write(to: cli)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let started = await start()
        #expect(started.succeeded)
        await waitFor { fm.fileExists(atPath: marker.path) }
        #expect((try? String(contentsOf: marker, encoding: .utf8))?.hasSuffix(" 7367\n") == true)
        #expect(PhonesModule.startError(status: 3) == PhonesCopy.StartError.folder)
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
            isExecutable: { ["/fake/sdk/platform-tools/adb", "/fake/bin/npx"].contains($0) }
        )
        #expect(found.adb?.path == "/fake/sdk/platform-tools/adb" && found.npx?.path == "/fake/bin/npx")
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
