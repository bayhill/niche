import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

// What a session file may hand the module before it reaches a command line: app ids, ports and the file's own name.

private let udid = "00008130-0019A4E23C58802E"

@Suite("Phones module: what a session file may ask for")
@MainActor
struct SafetyTests {
    /// Two phones, one server per session; s1 owns 8082 in /w/app-a, s2 owns 8081 in /w/app-b.
    private func rig(tools: Tools, metro: FakeMetro = FakeMetro(), s1Apps: SessionFile.Apps = SessionFile.Apps(),
                     s1Project: String? = "harbour-app", s2Project: String? = "harbour-app") throws -> Rig {
        let rig = try Rig(tools: tools, metro: metro)
        let now = rig.clock.now
        rig.module.snapshot = Snapshot(
            phones: [
                Phone(name: "Åsa's iPhone", kind: .iPhone, id: udid, link: .cable),
                Phone(name: "SM S911B", kind: .android, id: "RF8T1", link: .cable),
            ],
            servers: [
                AppServer(port: 8081, pid: 9465, folder: "/w/app-b", branch: "develop", ownerSessionID: "s2"),
                AppServer(port: 8082, pid: 40618, folder: "/w/app-a", branch: "HB-1205-x", ownerSessionID: "s1"),
            ],
            sessions: [
                SessionFile(sessionID: "s1", cwd: "/w/app-a", branch: "HB-1205-x", projectName: s1Project, isAppFolder: true,
                            pid: 7367, updatedAt: ms(now), apps: s1Apps),
                SessionFile(sessionID: "s2", cwd: "/w/app-b", branch: "develop", projectName: s2Project, isAppFolder: true,
                            pid: 39236, updatedAt: ms(now)),
            ],
            macName: "m.local", checkedAt: now
        )
        return rig
    }

    // MARK: S1: app ids

    @Test func appIdsAreCheckedBeforeAnyToolSeesThem() {
        #expect(PhonesLogic.isAndroidPackage("com.example.harbourapp"))
        #expect(PhonesLogic.isAndroidPackage("a.b_c.D9"))
        for bad in ["harbourapp", "com.example.x;reboot", "-com.x", "com..x", ".com.x", "1com.x", "com.x\n", "com.x y", ""] {
            #expect(!PhonesLogic.isAndroidPackage(bad), "\(bad)")
        }
        #expect(PhonesLogic.isBundleID("harbourApp"))
        #expect(PhonesLogic.isBundleID("com.example.harbour-app"))
        for bad in ["-harbourApp", "--terminate-existing", "a b", "a;b", "a\n", "", ".x"] {
            #expect(!PhonesLogic.isBundleID(bad), "\(bad)")
        }
    }

    @Test func aBadAndroidPackageFromTheSessionRunsNothingOnThePhone() async throws {
        let tools = Tools()
        let rig = try rig(tools: tools, s1Apps: SessionFile.Apps(android: "com.example.x;reboot")); defer { rig.cleanUp() }
        await rig.module.connect(rig.module.snapshot.phones[1], to: 8082)
        // Not used, so the package is looked up on the phone instead (third-party apps only).
        #expect(tools.lines("adb") == ["adb -s RF8T1 shell pm list packages -3"])
        #expect(rig.module.connects["RF8T1"]?.error == PhonesCopy.unknownApp)
    }

    @Test func aBadPackageListedOnThePhoneIsNotUsed() async throws {
        let tools = Tools()
        tools.answer("adb -s RF8T1 shell pm list packages", "package:harbourapp\n")
        let rig = try rig(tools: tools); defer { rig.cleanUp() }
        await rig.module.connect(rig.module.snapshot.phones[1], to: 8082)
        #expect(tools.lines("adb") == ["adb -s RF8T1 shell pm list packages -3"])
        #expect(rig.module.connects["RF8T1"]?.error == PhonesCopy.unknownApp)
    }

    @Test func aBundleIdThatReadsAsAnOptionIsNeverLaunched() async throws {
        let tools = Tools()
        let rig = try rig(tools: tools, s1Apps: SessionFile.Apps(ios: "--terminate-existing")); defer { rig.cleanUp() }
        // Not used: the phone's own list decides, and its entry is no better.
        tools.answer("xcrun devicectl device info apps", #"{"apps":[{"bundleIdentifier" : "-harbourApp", "name" : "Harbour"}]}"#)
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8082)
        #expect(tools.lines("xcrun devicectl device process launch").isEmpty)
        #expect(rig.module.connects[udid]?.error == PhonesCopy.unknownApp)
    }

    // MARK: S2: ports

    @Test func portsOutsideTheAppServerRangeAreDroppedOnReading() throws {
        let json = #"""
        { "version": 1, "sessionId": "s", "cwd": "/x", "updatedAt": 1,
          "build": { "platform": "Android", "status": "done", "startedAt": 1, "port": 22 },
          "apps": { "android": "com.x.y", "androidPort": 5037 } }
        """#
        let file = try BuildWatchJSON.decodeSession(Data(json.utf8))
        #expect(file.build?.port == nil && file.apps.androidPort == nil && file.apps.android == "com.x.y")
        let fine = json.replacingOccurrences(of: "22", with: "8099").replacingOccurrences(of: "5037", with: "8081")
        let kept = try BuildWatchJSON.decodeSession(Data(fine.utf8))
        #expect(kept.build?.port == 8099 && kept.apps.androidPort == 8081)
    }

    @Test func aConnectNeverForwardsOrPointsAtAPortOutsideTheRange() async throws {
        let tools = Tools()
        tools.answer("adb -s RF8T1 shell dumpsys package", Fixtures.dumpsysDebug)
        let apps = SessionFile.Apps(android: "com.example.harbourapp", androidPort: 5037)
        let rig = try rig(tools: tools, s1Apps: apps); defer { rig.cleanUp() }
        await rig.module.connect(rig.module.snapshot.phones[1], to: 8082)
        #expect(!tools.lines("adb").contains { $0.contains("5037") })
        #expect(tools.lines("adb -s RF8T1 reverse") == ["adb -s RF8T1 reverse tcp:8081 tcp:8082", "adb -s RF8T1 reverse tcp:8082 tcp:8082"])

        await rig.module.connect(rig.module.snapshot.phones[0], to: 22)
        #expect(tools.lines("xcrun").isEmpty && rig.module.connects[udid] == nil)
    }

    // MARK: S3: the file's name

    @Test func aSessionFileCountsOnlyUnderItsOwnName() async throws {
        let rig = try Rig(processes: FakeProcesses(alive: [100])); defer { rig.cleanUp() }
        let now = rig.clock.now
        try rig.write(SessionFile(sessionID: "a", cwd: "/w/a", isAppFolder: true, pid: 100, updatedAt: ms(now)))
        let other = SessionFile(sessionID: "victim", cwd: "/w/b", isAppFolder: true, pid: 100, updatedAt: ms(now))
        try BuildWatchJSON.encode(other).write(to: rig.paths.session("impostor"))
        await rig.module.readSessions()
        #expect(rig.module.snapshot.sessions.map(\.sessionID) == ["a"])
    }

    // MARK: C1: the project a Connect is for

    @Test func aServerNoSessionHoldsIsNotGivenSomeOtherSessionsApp() async throws {
        let tools = Tools()
        let rig = try rig(tools: tools, s1Apps: SessionFile.Apps(ios: "harbourApp", android: "com.example.harbourapp"))
        defer { rig.cleanUp() }
        rig.module.snapshot.servers.append(AppServer(port: 8083, pid: 50000, folder: "/elsewhere", branch: "main"))
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8083)
        await rig.module.connect(rig.module.snapshot.phones[1], to: 8083)
        #expect(tools.lines("xcrun").isEmpty && tools.lines("adb").isEmpty)
        #expect(rig.module.connects[udid]?.error == PhonesCopy.unknownServer)
        #expect(rig.module.connects["RF8T1"]?.error == PhonesCopy.unknownServer)
    }

    @Test func aServerInsideASessionsFolderIsThatSessionsProject() async throws {
        let tools = Tools()
        let rig = try rig(tools: tools, s1Apps: SessionFile.Apps(ios: "harbourApp")); defer { rig.cleanUp() }
        rig.module.snapshot.servers.append(AppServer(port: 8083, pid: 50000, folder: "/w/app-a/packages/app", branch: "x"))
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8083)
        #expect(tools.lines("xcrun devicectl device process launch").first?.contains(" harbourApp -- ") == true)
    }

    @Test func anAppFoundOnAPhoneIsKeptForItsProjectOnly() async throws {
        let tools = Tools()
        tools.answer("xcrun devicectl device info apps", Fixtures.devicectlApps)
        let rig = try rig(tools: tools, s2Project: "lighthouse-app"); defer { rig.cleanUp() }
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8082)
        #expect(tools.lines("xcrun devicectl device process launch").count == 1)
        // The other session's project is another app: what was found for the first is not reused.
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8081)
        #expect(tools.lines("xcrun devicectl device process launch").count == 1)
        #expect(rig.module.connects[udid]?.error == PhonesCopy.unknownApp)
        // The first project's id is still known: found once, not asked again.
        await rig.module.connect(rig.module.snapshot.phones[0], to: 8082)
        #expect(tools.lines("xcrun devicectl device info apps").count == 2)
        #expect(tools.lines("xcrun devicectl device process launch").count == 2)
    }

    // MARK: P3: the login shell's PATH

    @Test func aLoginShellThatTimedOutIsAskedOnceMore() async throws {
        let tools = Tools()
        tools.answer("zsh -lic", CommandResult(status: -1, timedOut: true))
        let rig = try Rig(tools: tools); defer { rig.cleanUp() }
        _ = await rig.module.resolvedTools()
        #expect(rig.module.tools?.path == "/usr/bin:\(ToolPaths.fallbackPath)")
        tools.answer("zsh -lic", "__NICHE__/fake/bin:/usr/bin\n__NICHE__\n")
        _ = await rig.module.resolvedTools()
        #expect(rig.module.tools?.path == "/fake/bin:/usr/bin")
        _ = await rig.module.resolvedTools()
        #expect(tools.lines("zsh").count == 2)

        // Timed out twice: the fallback stays, and the shell is not asked a third time.
        let slow = Tools()
        slow.answer("zsh -lic", CommandResult(status: -1, timedOut: true))
        let rig2 = try Rig(tools: slow); defer { rig2.cleanUp() }
        for _ in 0..<4 { _ = await rig2.module.resolvedTools() }
        #expect(slow.lines("zsh").count == 2)
    }

    /// A server's list is read up to a limit, and no further: one that sends more counts as not answering.
    @Test func anAppServersListIsReadOnlyUpToALimit() async throws {
        func body(_ count: Int) -> AsyncStream<UInt8> {
            AsyncStream { continuation in
                for _ in 0..<count { continuation.yield(UInt8(ascii: "x")) }
                continuation.finish()
            }
        }
        #expect(try await URLSessionMetro.collect(body(10), limit: 10) == Data(repeating: UInt8(ascii: "x"), count: 10))
        #expect(try await URLSessionMetro.collect(body(11), limit: 10) == nil)
        #expect(try await URLSessionMetro.collect(body(0), limit: 10) == Data())
        #expect(URLSessionMetro.maxBody == 512 * 1024)
    }
}
