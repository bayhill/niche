import Foundation
import NotchCore
import NotchCoreTesting
import Synchronization
import Testing
@testable import PhonesModule

// How the readings hold up when a tool is slow or silent, how often they run, and what a Connect or Start one does
// over time.

private let udid = "00008130-0019A4E23C58802E"
private let folderA = "/w/app-a"
private let iPhoneLive = #"[{"deviceName":"iPhone","id":"abc-1","reactNative":{"logicalDeviceId":"abc"}}]"#

private func session(_ id: String = "s1", cwd: String = folderA, pid: Int32 = 7367, at now: Date, build: SessionFile.Build? = nil,
                     apps: SessionFile.Apps = SessionFile.Apps(ios: "harbourApp")) -> SessionFile {
    SessionFile(sessionID: id, cwd: cwd, branch: "HB-1205-x", projectName: "harbour-app", isAppFolder: true, pid: pid,
                updatedAt: ms(now), build: build, apps: apps)
}

/// One iPhone in reach on the cable; the connection table cannot be read, so the server's list decides.
private func oneIPhone(_ tools: Tools) {
    tools.answer("xcrun devicectl list devices", Fixtures.devicectlList)
    tools.answer("ioreg -p IOUSB", Fixtures.ioregUSB)
    tools.fail(establishedLsof, status: 2)
}

@Suite("Phones module: readings over time")
@MainActor
struct PollingTests {
    // MARK: C2b: a reading that fails keeps the last good one

    @Test func aFailedLsofKeepsTheServersItLastSaw() async throws {
        let tools = Tools()
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        let rig = try Rig(tools: tools, metro: FakeMetro([8081: "[]"])); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.servers.map(\.port) == [8081])
        tools.answer(listenLsof, CommandResult(status: -1, timedOut: true))
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.servers.map(\.port) == [8081])
        // lsof's "nothing found" is status 1 with no output: a good reading of no servers.
        tools.answer(listenLsof, CommandResult(status: 1))
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.servers.isEmpty)
    }

    @Test func aServerIsDroppedOnlyAfterThreeMissedAnswers() async throws {
        let tools = Tools()
        oneIPhone(tools)
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        let metro = FakeMetro([8081: iPhoneLive])
        let rig = try Rig(tools: tools, metro: metro); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.phones.first?.livePort == 8081)
        metro.set(8081, nil)  // bundling: too busy to answer
        for _ in 0..<2 {
            await rig.module.refreshDevices()
            #expect(rig.module.snapshot.servers.map(\.port) == [8081])
            #expect(rig.module.snapshot.phones.first?.livePort == 8081)
        }
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.servers.isEmpty && rig.module.snapshot.phones.first?.livePort == nil)
    }

    @Test func noPortIsPickedWhenTheTakenOnesCannotBeRead() async throws {
        let tools = Tools()
        tools.answer(listenLsof, CommandResult(status: -1, timedOut: true))
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        try rig.write(session(at: rig.clock.now))
        await rig.module.readSessions()
        await rig.module.refreshDevices()
        await rig.module.startServer(for: rig.module.snapshot.sessions[0])
        #expect(tools.lines("sh").isEmpty)
        let line = try #require(rig.module.card.servers)
        #expect(line.text.contains("didn't start") && line.button?.title == "Try again")
    }

    // MARK: C2c: Start one

    @Test func aStartIsDoneWhenAnythingAnswersOnItsPort() async throws {
        let tools = Tools()
        let metro = FakeMetro()
        let rig = try Rig(tools: tools, metro: metro); defer { rig.cleanUp() }
        try rig.write(session(at: rig.clock.now))
        await rig.module.readSessions()
        await rig.module.refreshDevices()
        await rig.module.startServer(for: rig.module.snapshot.sessions[0])
        #expect(rig.module.starts["s1"]?.port == 8081)
        // A server comes up on the port, run from a folder no session holds: the start is over all the same.
        tools.answer(listenLsof, "node 50000 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        metro.set(8081, "[]")
        await rig.module.refreshDevices()
        #expect(rig.module.starts["s1"] == nil)
    }

    @Test func aStartThatListensButDoesNotAnswerYetIsStillStarting() async throws {
        let tools = Tools()
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        try rig.write(session(at: rig.clock.now))
        await rig.module.readSessions()
        await rig.module.refreshDevices()
        await rig.module.startServer(for: rig.module.snapshot.sessions[0])
        // Something listens on the port, bundling, past the minute.
        tools.answer(listenLsof, "node 50000 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        rig.clock.advance(61)
        try rig.write(session(at: rig.clock.now))
        await rig.module.readSessions()
        await rig.module.refreshDevices()
        #expect(rig.module.card.servers?.text.hasPrefix("Starting an app server for HB-1205") == true)
        // Nothing listens any more: it didn't start.
        tools.answer(listenLsof, CommandResult(status: 1))
        await rig.module.refreshDevices()
        #expect(rig.module.card.servers?.text.contains("didn't start") == true)
    }

    @Test func aFolderThatCannotBeOpenedIsSaidAtOnce() async throws {
        let tools = Tools()
        tools.fail("sh -c", status: 3)
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        try rig.write(session(at: rig.clock.now))
        await rig.module.readSessions()
        await rig.module.refreshDevices()
        await rig.module.startServer(for: rig.module.snapshot.sessions[0])
        let line = try #require(rig.module.card.servers)
        #expect(line.text.contains("didn't start") && line.text.contains("folder"))
        #expect(!line.text.contains(".log") && !line.text.contains("/"))
        #expect(line.button?.title == "Try again")
    }

    // MARK: C3: a relaunch does not reconnect

    @Test func aBuildAlreadyDoneAtTheFirstReadingIsNotConnectedAgain() async throws {
        let tools = Tools()
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        let now = rig.clock.now
        rig.module.snapshot = Snapshot(phones: [Phone(name: "Åsa's iPhone", kind: .iPhone, id: udid, link: .cable)],
                                       servers: [AppServer(port: 8082, pid: 1, folder: folderA, ownerSessionID: "s1")],
                                       macName: "m.local", checkedAt: now)
        let done = SessionFile.Build(platform: .iOS, target: "Åsa's iPhone", status: .done, startedAt: ms(now) - 90_000,
                                     endedAt: ms(now) - 5_000, port: 8082)
        try rig.write(session(at: now, build: done))
        await rig.module.readSessions()
        try await Task.sleep(for: .milliseconds(50))
        #expect(tools.lines("xcrun").isEmpty)
        // The next build that finishes is connected.
        let next = SessionFile.Build(platform: .iOS, target: "Åsa's iPhone", status: .done, startedAt: ms(now) - 30_000,
                                     endedAt: ms(now) - 1_000, port: 8082)
        try rig.write(session(at: now, build: next))
        await rig.module.readSessions()
        await waitFor { !tools.lines("xcrun devicectl device process launch").isEmpty }
        #expect(tools.lines("xcrun devicectl device process launch").count == 1)
    }

    @Test func anInstallWhileAConnectRunsIsConnectedOnceThatSettles() async throws {
        let tools = Tools()
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        let now = rig.clock.now
        rig.module.snapshot = Snapshot(phones: [Phone(name: "Åsa's iPhone", kind: .iPhone, id: udid, link: .cable)],
                                       servers: [AppServer(port: 8082, pid: 1, folder: folderA, ownerSessionID: "s1")],
                                       macName: "m.local", checkedAt: now)
        try rig.write(session(at: now))
        await rig.module.readSessions()
        let done = SessionFile.Build(platform: .iOS, target: "Åsa's iPhone", status: .done, startedAt: ms(now) - 30_000,
                                     endedAt: ms(now) - 1_000, port: 8082)
        try rig.write(session(at: now, build: done))
        rig.module.inFlight.insert(udid)
        await rig.module.readSessions()
        try await Task.sleep(for: .milliseconds(50))
        #expect(tools.lines("xcrun").isEmpty)
        rig.module.inFlight.remove(udid)
        await rig.module.readSessions()
        await waitFor { !tools.lines("xcrun devicectl device process launch").isEmpty }
        #expect(tools.lines("xcrun devicectl device process launch").count == 1)
    }

    // MARK: C4: a Connect's record

    @Test func aFailedConnectIsForgottenOnceThePhoneIsLiveAnywhereOrAfterTwoMinutes() async throws {
        let tools = Tools()
        oneIPhone(tools)
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        let metro = FakeMetro([8081: "[]"])
        let rig = try Rig(tools: tools, metro: metro); defer { rig.cleanUp() }
        let failed = ConnectRecord(phoneID: udid, status: .failed, port: 8082, at: rig.clock.now, error: "x")
        rig.module.connects[udid] = failed
        await rig.module.refreshDevices()
        #expect(rig.module.connects[udid] != nil)
        metro.set(8081, iPhoneLive)
        await rig.module.refreshDevices()
        #expect(rig.module.connects[udid] == nil)

        metro.set(8081, "[]")
        rig.module.connects[udid] = failed
        rig.clock.advance(119)
        await rig.module.refreshDevices()
        #expect(rig.module.connects[udid] != nil)
        rig.clock.advance(2)
        await rig.module.refreshDevices()
        #expect(rig.module.connects[udid] == nil)
    }

    @Test func aConnectStillWaitingIsKeptWhileTheAppIsStillOnItsOldServer() async throws {
        let tools = Tools()
        oneIPhone(tools)
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        let rig = try Rig(tools: tools, metro: FakeMetro([8081: iPhoneLive])); defer { rig.cleanUp() }
        rig.module.connects[udid] = ConnectRecord(phoneID: udid, status: .connecting, port: 8082, at: rig.clock.now)
        await rig.module.refreshDevices()
        #expect(rig.module.connects[udid]?.status == .connecting)
    }

    // MARK: C5: one Connect at a time, and its wait

    private func connectRig(_ tools: Tools, runner: (any CommandRunning)? = nil) throws -> Rig {
        let rig = try Rig(tools: tools, metro: FakeMetro([8082: iPhoneLive]), runner: runner)
        let now = rig.clock.now
        rig.module.snapshot = Snapshot(
            phones: [Phone(name: "Åsa's iPhone", kind: .iPhone, id: udid, link: .cable)],
            servers: [AppServer(port: 8082, pid: 40618, folder: folderA, branch: "HB-1205-x", ownerSessionID: "s1")],
            sessions: [session(at: now)], macName: "m.local", checkedAt: now
        )
        return rig
    }

    @Test func pressingAgainWhileAConnectRunsDoesNothing() async throws {
        let tools = Tools()
        let gated = GatedRunner(tools, holding: "xcrun devicectl device process launch")
        let rig = try connectRig(tools, runner: gated); defer { rig.cleanUp() }
        rig.module.perform(.show(phoneID: udid, port: 8082))
        rig.module.perform(.show(phoneID: udid, port: 8082))
        rig.module.perform(.tryAgain(phoneID: udid, port: 8082))
        await waitFor { gated.held > 0 }
        try await Task.sleep(for: .milliseconds(50))
        // While the launch runs, past the 30 s wait, the row still says it is connecting.
        rig.clock.advance(40)
        #expect(rig.module.card.rows.first?.detail == "Restarting the app on HB-1205…")
        gated.open()
        await waitFor { rig.module.connects[udid].map { $0.at == rig.clock.now } ?? false }
        try await Task.sleep(for: .milliseconds(50))
        #expect(tools.lines("xcrun devicectl device process launch").count == 1)
        // The wait starts when the launch returns.
        rig.clock.advance(20)
        #expect(rig.module.card.rows.first?.detail == "Restarting the app on HB-1205…")
        rig.clock.advance(11)
        #expect(rig.module.card.rows.first?.detail == PhonesLogic.connectTimedOut)
        #expect(rig.module.sentTo[udid] == SentRecord(port: 8082, at: rig.clock.now.addingTimeInterval(-31)))
        // Settled: a press works again.
        rig.module.perform(.tryAgain(phoneID: udid, port: 8082))
        await waitFor { tools.lines("xcrun devicectl device process launch").count == 2 }
        #expect(tools.lines("xcrun devicectl device process launch").count == 2)
    }

    // MARK: C6: requests and what a Connect learns

    @Test func putTheDebugBuildBackKeepsTheRowWhenNoSessionCanBeAsked() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let now = rig.clock.now
        let record = ConnectRecord(phoneID: "R5", status: .failed, port: 8083, at: now, error: PhonesCopy.releaseCopy, isRelease: true)
        rig.module.snapshot = Snapshot(phones: [Phone(name: "SM", kind: .android, id: "R5", link: .cable)],
                                       servers: [AppServer(port: 8083, pid: 1, folder: "/elsewhere")], checkedAt: now)
        rig.module.connects["R5"] = record
        rig.module.perform(.debugBack(phoneID: "R5", port: 8083))
        #expect(rig.module.connects["R5"] == record)
    }

    @Test func askClaudeToFixItHidesTheBuildOnlyOnceTheRequestIsWritten() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let now = rig.clock.now
        let failed = SessionFile.Build(platform: .iOS, status: .failed, startedAt: ms(now) - 60_000, endedAt: ms(now) - 2_000)
        try rig.write(session(at: now, build: failed))
        await rig.module.readSessions()
        // A file where the requests folder should be: the request cannot be written.
        try Data().write(to: rig.paths.root.appending(path: "requests"))
        rig.module.perform(.askFix(sessionID: "s1", platform: nil))
        #expect(rig.module.card.build?.state == .failed)
        try FileManager.default.removeItem(at: rig.paths.root.appending(path: "requests"))
        rig.module.perform(.askFix(sessionID: "s1", platform: nil))
        #expect(rig.module.card.build == nil)
    }

    @Test func requestsForASessionWhoseFileIsGoneAreRemoved() async throws {
        let rig = try Rig(processes: FakeProcesses(alive: [7367])); defer { rig.cleanUp() }
        let now = rig.clock.now
        try rig.write(session(at: now))
        var stale = session("s2", cwd: "/w/b", at: now)
        stale.updatedAt -= 120_000
        try rig.write(stale)
        for id in ["s1", "s2", "gone"] { #expect(rig.module.send(.askFix, to: id, serial: nil, port: nil) != nil) }
        await rig.module.readSessions()
        let left = try FileManager.default.contentsOfDirectory(atPath: rig.paths.root.appending(path: "requests").path).sorted()
        #expect(left == ["s1", "s2"])
    }

    @Test func theAppsAlreadyOnTheServerAreReadAtTheMomentOfTheConnect() async throws {
        let tools = Tools()
        let rig = try connectRig(tools); defer { rig.cleanUp() }
        // No reading yet: the last poll knows nothing of 8082's apps.
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8082)
        #expect(rig.module.connects[udid]?.idsBefore == ["abc"])
    }

    // MARK: P1: idle readings

    @Test func readingsSlowDownWithNothingToShow() throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        #expect(rig.module.deviceInterval == .seconds(60))
        rig.module.snapshot.sessions = [session(at: rig.clock.now)]
        #expect(rig.module.deviceInterval == .seconds(15))
        rig.module.snapshot.sessions = []
        rig.module.cardAppeared()
        #expect(rig.module.deviceInterval == .seconds(3))
    }

    @Test func theConnectionReadsRunOnlyWithAPhoneAndAServer() async throws {
        let tools = Tools()
        oneIPhone(tools)
        let rig = try Rig(tools: tools, metro: FakeMetro([8081: "[]"])); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        let costly = ["lsof -nP -iTCP:8081-8099 -sTCP:ESTABLISHED", "ifconfig", "ioreg -w0 -t -r -c IONetworkInterface"]
        #expect(costly.allSatisfy { tools.lines($0).isEmpty })
        #expect(tools.lines(listenLsof).count == 1)
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        await rig.module.refreshDevices()
        #expect(costly.allSatisfy { tools.lines($0).count == 1 })
    }

    // MARK: P2: parsing off the main actor

    @Test func theToolsOutputIsParsedOffTheMainActor() async throws {
        let onMain = Mutex<[String: Bool]>([:])
        var rules = PhonesRules.standard
        rules.listeners = { text in
            onMain.withLock { $0["listeners"] = Thread.isMainThread }
            return PhonesLogic.listeners(lsof: text)
        }
        rules.livePort = { phone, byPort, known, established, addresses, cable, usb in
            onMain.withLock { $0["livePort"] = Thread.isMainThread }
            return PhonesLogic.livePort(of: phone, targetsByPort: byPort, known: known, established: established,
                                        addresses: addresses, cableInterfaces: cable, usb: usb)
        }
        rules.learnIDs = { known, pending, byPort, phones in
            onMain.withLock { $0["learnIDs"] = Thread.isMainThread }
            return PhonesLogic.learnIDs(byPhone: known, pending: pending, targetsByPort: byPort, phones: phones)
        }
        let tools = Tools()
        oneIPhone(tools)
        tools.answer(listenLsof, "node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)\n")
        let rig = try Rig(tools: tools, metro: FakeMetro([8081: iPhoneLive]), rules: rules); defer { rig.cleanUp() }
        await rig.module.refreshDevices()
        #expect(rig.module.snapshot.phones.first?.livePort == 8081)
        #expect(onMain.withLock { $0 } == ["listeners": false, "livePort": false, "learnIDs": false])
    }
}
