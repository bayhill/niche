import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

// A session that runs an iOS build and an Android build at once, or two sessions each with one: the contract's
// `builds`, the turns the wing and the card's header take, and dismissals, requests and the auto-connect per build.

/// A multiple of 3 s whose turn number is even: the first build in turn order has the turn.
private let turnStart = Date(timeIntervalSince1970: 1_764_763_200)
private let udid = "00008130-0019A4E23C58802E"

private func running(_ platform: SessionFile.Build.Platform, since seconds: Double, estimate: Double? = nil, at now: Date = turnStart)
    -> SessionFile.Build {
    SessionFile.Build(
        platform: platform, target: platform == .iOS ? "Åsa's iPhone" : "Pixel 8", phase: "Compiling", status: .running,
        startedAt: ms(now) - seconds * 1000, estimateMs: estimate.map { $0 * 1000 }, port: 8082
    )
}

private func failed(_ platform: SessionFile.Build.Platform, started: Double, ended: Double, at now: Date = turnStart)
    -> SessionFile.Build {
    SessionFile.Build(
        platform: platform, status: .failed, startedAt: ms(now) - started * 1000, endedAt: ms(now) - ended * 1000,
        errorKind: platform == .iOS ? .signing : .phoneFull, port: 8082
    )
}

/// One app session with `builds`, and the `build` the plugin also writes for older readers (the latest).
private func session(_ id: String = "s1", builds: [SessionFile.Build], at now: Date = turnStart, pid: Int32? = nil) -> SessionFile {
    SessionFile(
        sessionID: id, cwd: "/w/\(id)", branch: "HB-1204-tidy-the-settings", projectName: "harbour-app", isAppFolder: true,
        pid: pid, updatedAt: ms(now), build: builds.max { $0.startedAt < $1.startedAt }, builds: builds
    )
}

@Suite("Two builds at once: contract")
struct TwoBuildsContractTests {
    @Test func buildsIsTheWholeTruthWhenThere() throws {
        let json = #"""
        { "version": 1, "sessionId": "s", "cwd": "/w", "updatedAt": 1, "isAppFolder": true,
          "build": { "platform": "Android", "status": "running", "startedAt": 20 },
          "builds": [ { "platform": "iOS", "status": "running", "startedAt": 10, "estimateMs": 90000, "port": 8082 },
                      { "platform": "Android", "status": "failed", "startedAt": 20, "endedAt": 30, "errorKind": "phone-full" } ] }
        """#
        let file = try BuildWatchJSON.decodeSession(Data(json.utf8))
        #expect(file.builds?.count == 2)
        #expect(file.allBuilds.map(\.platform) == [.iOS, .android])
        // `build` says running; `builds` says failed, and wins.
        #expect(file.allBuilds[1].status == .failed && file.allBuilds[1].errorKind == .phoneFull)
        #expect(file.allBuilds[0].estimateMs == 90_000 && file.allBuilds[0].port == 8082)
        #expect(try BuildWatchJSON.decodeSession(BuildWatchJSON.encode(file)) == file)

        // An empty list is no build, whatever `build` says.
        let empty = #"{ "version": 1, "sessionId": "s", "cwd": "/w", "updatedAt": 1, "build": { "platform": "iOS", "status": "running", "startedAt": 5 }, "builds": [] }"#
        #expect(try BuildWatchJSON.decodeSession(Data(empty.utf8)).allBuilds.isEmpty)
    }

    @Test func withoutBuildsTheOneBuildIsTheList() throws {
        let json = #"{ "version": 1, "sessionId": "s", "cwd": "/w", "updatedAt": 1, "build": { "platform": "iOS", "status": "running", "startedAt": 5 } }"#
        let file = try BuildWatchJSON.decodeSession(Data(json.utf8))
        #expect(file.builds == nil)
        #expect(file.allBuilds == [SessionFile.Build(platform: .iOS, status: .running, startedAt: 5)])
        let none = #"{ "version": 1, "sessionId": "s", "cwd": "/w", "updatedAt": 1, "build": null }"#
        #expect(try BuildWatchJSON.decodeSession(Data(none.utf8)).allBuilds.isEmpty)
    }

    @Test func oneBuildPerPlatformTheLatest() {
        let file = SessionFile(sessionID: "s", cwd: "/w", updatedAt: 1, builds: [
            SessionFile.Build(platform: .android, status: .done, startedAt: 30),
            SessionFile.Build(platform: .iOS, status: .running, startedAt: 40),
            SessionFile.Build(platform: .android, status: .failed, startedAt: 10),
        ])
        #expect(file.allBuilds.map(\.startedAt) == [30, 40])
    }

    @Test func eachBuildHasItsOwnKey() {
        let file = session(builds: [running(.iOS, since: 60), running(.android, since: 60)])
        let keys = Set(file.allBuilds.map(file.buildKey))
        #expect(keys.count == 2)
        #expect(file.buildKey(file.allBuilds[0]).hasPrefix("s1@") && keys.contains { $0.contains("@Android@") })
    }
}

@Suite("Two builds at once: the wing")
struct TwoBuildsWingTests {
    @Test func twoRunningBuildsTakeTurnsEveryThreeSeconds() throws {
        // iOS started first, so it has the first turn.
        let sessions = [session(builds: [running(.iOS, since: 84, estimate: 150), running(.android, since: 50, estimate: 100)])]
        var seen: [LiveActivity] = []
        for offset in [0.0, 3, 6] {
            seen.append(try #require(PhonesActivity.make(sessions: sessions, dismissed: [], now: turnStart.addingTimeInterval(offset))))
        }
        // The platform as a mark, the time beside it.
        #expect(seen.map(\.trailing) == [
            .symbol("apple.logo", tint: .secondary), .image(AndroidRobot.image(tint: .secondary)),
            .symbol("apple.logo", tint: .secondary),
        ])
        #expect(seen.map(\.trailingText) == ["1:24", "0:53", "1:30"])
        // Each turn its own ring.
        #expect(seen[0].leading == .progress(84.0 / 150))
        #expect(seen[1].leading == .progress(0.53))
        // One activity throughout, so the wing morphs; where it ranks does not change between turns.
        #expect(Set(seen.map(\.id)) == [PhonesActivity.id] && Set(seen.map(\.updatedAt)).count == 1)
        #expect(seen.allSatisfy { $0.priority == .progress })
        // Mid-turn stays on the turn.
        let mid = PhonesActivity.make(sessions: sessions, dismissed: [], now: turnStart.addingTimeInterval(2.9))
        #expect(mid?.trailing == .symbol("apple.logo", tint: .secondary) && mid?.trailingText == "1:26")
        #expect(PhonesActivity.turns(sessions: sessions, dismissed: [], now: turnStart) == 2)
    }

    @Test func buildsInTwoSessionsTakeTurnsToo() throws {
        let sessions = [session("s1", builds: [running(.android, since: 10)]), session("s2", builds: [running(.iOS, since: 20)])]
        let first = PhonesActivity.make(sessions: sessions, dismissed: [], now: turnStart)
        let second = PhonesActivity.make(sessions: sessions, dismissed: [], now: turnStart.addingTimeInterval(3))
        #expect(first?.trailing == .symbol("apple.logo", tint: .secondary) && first?.trailingText == "0:20")
        #expect(second?.trailing == .image(AndroidRobot.image(tint: .secondary)) && second?.trailingText == "0:13")
    }

    @Test func oneBuildTakesNoTurns() throws {
        let one = [session(builds: [running(.iOS, since: 42, estimate: 150)])]
        #expect(PhonesActivity.turns(sessions: one, dismissed: [], now: turnStart) == 1)
        let a = PhonesActivity.make(sessions: one, dismissed: [], now: turnStart)
        let b = PhonesActivity.make(sessions: one, dismissed: [], now: turnStart.addingTimeInterval(3))
        #expect(a?.trailing == .symbol("apple.logo", tint: .secondary) && a?.trailingText == "0:42")
        #expect(b?.trailing == .symbol("apple.logo", tint: .secondary) && b?.trailingText == "0:45")
    }

    @Test func aFailedBuildOutranksTwoRunningOnes() throws {
        let sessions = [
            session("s1", builds: [running(.iOS, since: 60), running(.android, since: 30)]),
            session("s2", builds: [failed(.android, started: 90, ended: 5)]),
        ]
        for offset in [0.0, 3, 6] {
            let activity = PhonesActivity.make(sessions: sessions, dismissed: [], now: turnStart.addingTimeInterval(offset))
            #expect(activity?.priority == .attention && activity?.trailing == .image(AndroidRobot.image(tint: .warning)))
        }
        #expect(PhonesActivity.turns(sessions: sessions, dismissed: [], now: turnStart) == 1)
    }

    @Test func twoFailedBuildsTakeTurns() throws {
        let ios = failed(.iOS, started: 200, ended: 100)
        let android = failed(.android, started: 90, ended: 5)
        let sessions = [session(builds: [ios, android])]
        let turns = [0.0, 3, 6].map { PhonesActivity.make(sessions: sessions, dismissed: [], now: turnStart.addingTimeInterval($0)) }
        #expect(turns.map { $0?.trailing } == [
            .symbol("apple.logo", tint: .warning), .image(AndroidRobot.image(tint: .warning)),
            .symbol("apple.logo", tint: .warning),
        ])
        #expect(turns.allSatisfy { $0?.priority == .attention && $0?.id == PhonesActivity.id })
        // Lasting as long as the later one does.
        #expect(turns.allSatisfy { $0?.expiresAt == android.endedDate?.addingTimeInterval(PhonesTimers.failedActivity) })
        // Once the iOS one's ten minutes are over, only the Android one is left: no turns.
        let later = turnStart.addingTimeInterval(PhonesTimers.failedActivity - 99)
        #expect(PhonesActivity.turns(sessions: sessions, dismissed: [], now: later) == 1)
        #expect(PhonesActivity.make(sessions: sessions, dismissed: [], now: later.addingTimeInterval(3))?.trailing == .image(AndroidRobot.image(tint: .warning)))
    }

    @Test func aDismissedBuildTakesNoTurn() throws {
        let file = session(builds: [running(.iOS, since: 60), running(.android, since: 30)])
        let android = try #require(file.allBuilds.last)
        let dismissed: Set<String> = [file.buildKey(android)]
        #expect(PhonesActivity.turns(sessions: [file], dismissed: dismissed, now: turnStart) == 1)
        #expect(PhonesActivity.make(sessions: [file], dismissed: dismissed, now: turnStart.addingTimeInterval(3))?.trailingText
            == "1:03")
    }
}

@Suite("Two builds at once: the module")
@MainActor
struct TwoBuildsModuleTests {
    private func rig(_ sleeps: SleepLog, tools: Tools = Tools()) throws -> Rig {
        try Rig(tools: tools, clock: PhonesTestClock(turnStart), sleeps: sleeps)
    }

    @Test func theWingTicksEachSecondWhileABuildRuns() async throws {
        let sleeps = SleepLog()
        let rig = try rig(sleeps); defer { rig.cleanUp() }
        try rig.write(session(builds: [running(.iOS, since: 84.4)], pid: 7367))
        await rig.module.readSessions()
        await rig.module.readSessions()
        #expect(rig.module.liveActivity?.trailing == .symbol("apple.logo", tint: .secondary) && rig.module.liveActivity?.trailingText == "1:24")
        // One tick, waiting for the clock's next second (0.6 s, and a little), however often the file is read.
        await waitFor { !sleeps.durations.isEmpty }
        #expect(rig.module.turnTask != nil && sleeps.durations.count == 1)
        let first = try #require(sleeps.durations.first)
        #expect(first > .seconds(0.59) && first <= .seconds(0.65))
        rig.clock.advance(0.62)
        rig.module.updateActivity()
        #expect(rig.module.liveActivity?.trailingText == "1:25", "the next second, with no new reading")

        // The build ends: the tick stops.
        let done = SessionFile.Build(
            platform: .iOS, status: .done, startedAt: ms(turnStart) - 84_400, endedAt: ms(rig.clock.now), port: 8082
        )
        try rig.write(session(builds: [done], at: rig.clock.now, pid: 7367))
        await rig.module.readSessions()
        #expect(rig.module.turnTask == nil)
    }

    @Test func aTurnIsNotLateForABuildsSecond() {
        // The turn ends 0.2 s from now, before the iOS build's next second (0.5 s).
        let now = turnStart.addingTimeInterval(2.8)
        let ios = running(.iOS, since: 84.5, at: now), android = running(.android, since: 50, at: now)
        let wait = PhonesActivity.untilNextChange(sessions: [session(builds: [ios, android], at: now)], dismissed: [], now: now)
        #expect(abs((wait ?? 0) - 0.2) < 0.001)
        let one = PhonesActivity.untilNextChange(sessions: [session(builds: [ios], at: now)], dismissed: [], now: now)
        #expect(abs((one ?? 0) - 0.5) < 0.001, "one build: its own next second")
    }

    @Test func twoRunningBuildsTakeTurnsAsTheWingTicks() async throws {
        let rig = try rig(SleepLog()); defer { rig.cleanUp() }
        try rig.write(session(builds: [running(.iOS, since: 84), running(.android, since: 50)], pid: 7367))
        await rig.module.readSessions()
        #expect(rig.module.liveActivity?.trailing == .symbol("apple.logo", tint: .secondary) && rig.module.liveActivity?.trailingText == "1:24")

        // The turns, as the tick reads them.
        rig.clock.advance(3)
        rig.module.updateActivity()
        #expect(rig.module.liveActivity?.trailing == .image(AndroidRobot.image(tint: .secondary)) && rig.module.liveActivity?.trailingText == "0:53")
        rig.clock.advance(3)
        rig.module.updateActivity()
        #expect(rig.module.liveActivity?.trailing == .symbol("apple.logo", tint: .secondary) && rig.module.liveActivity?.trailingText == "1:30")
        #expect(rig.module.liveActivity?.id == PhonesActivity.id)
    }

    @Test func theTickItselfMovesTheWingOnAndWaitsForTheNextSecond() async throws {
        // The first wait returns at once with the clock moved on by it; the next one waits.
        let clock = PhonesTestClock(turnStart)
        let sleeps = SleepLog(wakes: 1, clock: clock)
        let rig = try Rig(clock: clock, sleeps: sleeps); defer { rig.cleanUp() }
        try rig.write(session(builds: [running(.iOS, since: 84), running(.android, since: 50)], pid: 7367))
        await rig.module.readSessions()
        await waitFor { sleeps.durations.count == 2 }
        // A second on, still iOS's turn.
        #expect(rig.module.liveActivity?.trailing == .symbol("apple.logo", tint: .secondary) && rig.module.liveActivity?.trailingText == "1:25")
        #expect(sleeps.durations.count == 2 && rig.module.turnTask != nil)
        // The second wait runs to the second after: 1 s less the 0.02 s the first ran past its boundary.
        let next = try #require(sleeps.durations.last)
        #expect(next > .seconds(0.95) && next <= .seconds(1))
    }

    @Test func dismissingOneBuildKeepsTheOther() async throws {
        let rig = try rig(SleepLog()); defer { rig.cleanUp() }
        try rig.write(session(builds: [failed(.iOS, started: 200, ended: 100), failed(.android, started: 90, ended: 5)], pid: 7367))
        await rig.module.readSessions()
        #expect(rig.module.page.builds.map(\.id) == ["s1/Android", "s1/iOS"])
        #expect(rig.module.turnTask != nil)

        rig.module.perform(.dismissBuild(sessionID: "s1", platform: .android))
        #expect(rig.module.page.builds.map(\.id) == ["s1/iOS"])
        #expect(rig.module.liveActivity?.trailing == .symbol("apple.logo", tint: .warning))
        #expect(rig.module.turnTask == nil)
        // The next reading of the same file keeps it dismissed.
        await rig.module.readSessions()
        #expect(rig.module.page.builds.map(\.id) == ["s1/iOS"])

        rig.module.perform(.askFix(sessionID: "s1", platform: .iOS))
        #expect(rig.module.page.builds.isEmpty && rig.module.liveActivity == nil)

        let files = try FileManager.default.contentsOfDirectory(at: rig.paths.requests(for: "s1"), includingPropertiesForKeys: nil)
        let requests = try files.map { try BuildWatchJSON.decodeRequest(Data(contentsOf: $0)) }
        #expect(Set(requests.map { "\($0.kind.rawValue) \($0.platform?.rawValue ?? "null")" }) == ["dismiss-build Android", "ask-fix iOS"])
    }

    @Test func withNoPlatformTheMostRecentBuildIsMeant() async throws {
        let rig = try rig(SleepLog()); defer { rig.cleanUp() }
        try rig.write(session(builds: [failed(.iOS, started: 90, ended: 5), failed(.android, started: 200, ended: 100)], pid: 7367))
        await rig.module.readSessions()
        rig.module.perform(.dismissBuild(sessionID: "s1", platform: nil))
        #expect(rig.module.page.builds.map(\.line.platform) == [.android])
        let file = try #require(try FileManager.default.contentsOfDirectory(at: rig.paths.requests(for: "s1"), includingPropertiesForKeys: nil).first)
        #expect(try BuildWatchJSON.decodeRequest(Data(contentsOf: file)).platform == nil)
    }

    @Test func theCardsButtonsNameTheirBuild() throws {
        let snapshot = Snapshot(
            sessions: [session(builds: [failed(.iOS, started: 200, ended: 100), failed(.android, started: 90, ended: 5)])],
            checkedAt: turnStart
        )
        let page = PhonesPageModel(snapshot: snapshot, connects: [:], dismissed: [], now: turnStart, rules: .standard)
        #expect(page.builds.compactMap { $0.row?.dismiss } == [
            .dismissBuild(sessionID: "s1", platform: .android), .dismissBuild(sessionID: "s1", platform: .iOS),
        ])
        #expect(page.builds.compactMap { $0.row?.buttons.first?.action } == [
            .askFix(sessionID: "s1", platform: .android), .askFix(sessionID: "s1", platform: .iOS),
        ])
        #expect(page.builds.map(\.row?.id) == ["build-s1-Android", "build-s1-iOS"])
    }

    @Test func anIOSBuildConnectsOnceWhateverTheAndroidBuildBesideItDoes() async throws {
        let tools = Tools()
        let rig = try rig(SleepLog(), tools: tools); defer { rig.cleanUp() }
        rig.module.snapshot = Snapshot(
            phones: [
                Phone(name: "Åsa's iPhone", kind: .iPhone, id: udid, link: .cable),
                Phone(name: "Pixel 8", kind: .android, id: "RF8T1", link: .cable),
            ],
            sessions: [], macName: "danas-macbook-air.local", checkedAt: turnStart
        )
        let now = rig.clock.now
        func write(_ builds: [SessionFile.Build]) throws {
            var file = session(builds: builds, at: now, pid: 7367)
            file.apps = SessionFile.Apps(ios: "harbourApp", android: "com.example.harbour")
            try rig.write(file)
        }
        var ios = running(.iOS, since: 90, at: now)
        var android = running(.android, since: 30, at: now)
        try write([ios, android])
        await rig.module.readSessions()

        ios.status = .done
        ios.endedAt = ms(now) - 2_000
        try write([ios, android])
        await rig.module.readSessions()
        await waitFor { !tools.lines("xcrun devicectl device process launch").isEmpty }

        // The Android build finishes, then starts again: the done iOS build is not connected a second time.
        android.status = .done
        android.endedAt = ms(now) - 1_000
        try write([ios, android])
        await rig.module.readSessions()
        try write([ios, running(.android, since: 1, at: now)])
        await rig.module.readSessions()
        await rig.module.readSessions()
        try await Task.sleep(for: .milliseconds(50))
        #expect(tools.lines("xcrun devicectl device process launch").count == 1)
        #expect(tools.lines("xcrun").first?.hasSuffix("danas-macbook-air.local:8082") == true)
        #expect(tools.lines("adb").isEmpty)

        // A new iOS build is a new build: it connects once more.
        let again = SessionFile.Build(
            platform: .iOS, target: "Åsa's iPhone", status: .done, startedAt: ms(now) - 30_000, endedAt: ms(now) - 1_000, port: 8082
        )
        try write([again, running(.android, since: 1, at: now)])
        // A round finds the phone busy while the first Connect settles, and tries again on the next.
        for _ in 0..<20 where tools.lines("xcrun devicectl device process launch").count < 2 {
            await rig.module.readSessions()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(tools.lines("xcrun devicectl device process launch").count == 2)
    }
}

/// The card's header with two builds, taking turns in step with the wing; the page lists both.
@Suite("Two builds at once: card and page")
@MainActor
struct TwoBuildsCardTests {
    private func snapshot(_ sessions: [SessionFile]) -> Snapshot {
        Snapshot(
            phones: [
                Phone(name: "Åsa's iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8082),
                Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable, livePort: 8082),
            ],
            servers: [AppServer(port: 8082, pid: 2, folder: "/w/s1", branch: "HB-1204-tidy-the-settings", ownerSessionID: "s1")],
            sessions: sessions, macName: "m.local", checkedAt: turnStart
        )
    }

    private func card(_ snapshot: Snapshot, at offset: TimeInterval) -> PhonesCardModel {
        PhonesCardModel(
            snapshot: snapshot, connects: [:], dismissed: [], now: turnStart.addingTimeInterval(offset), rules: .standard
        )
    }

    @Test func theHeaderTakesTurnsInStepWithTheWing() throws {
        let two = snapshot([session(builds: [running(.iOS, since: 84, estimate: 150), running(.android, since: 50, estimate: 100)])])
        let headers = [0.0, 3, 6].map { card(two, at: $0).build }
        #expect(headers.map { $0?.text } == [
            "iOS for Åsa's iPhone · 1:24", "Android for Pixel 8 · 0:53", "iOS for Åsa's iPhone · 1:30",
        ])
        #expect(headers.map { $0?.platform } == [.iOS, .android, .iOS])
        for offset in [0.0, 3, 6] {
            let wing = PhonesActivity.make(sessions: two.sessions, dismissed: [], now: turnStart.addingTimeInterval(offset))
            let platform = try #require(card(two, at: offset).build?.platform)
            #expect(wing?.trailing == platform.glyph(tint: .secondary))
        }
    }

    @Test func twoFailedBuildsTakeTurnsWithTheirRow() {
        let two = snapshot([session(builds: [failed(.iOS, started: 200, ended: 100), failed(.android, started: 90, ended: 5)])])
        let first = card(two, at: 0), second = card(two, at: 3)
        #expect(first.build?.text == "iOS build failed after 1:40" && first.rows.last?.detail == PhonesCopy.naming(PhonesCopy.buildError(.signing), for: .iPhone))
        #expect(second.build?.text == "Android build failed after 1:25" && second.rows.last?.detail == PhonesCopy.buildError(.phoneFull))
        #expect(second.rows.last?.dismiss == .dismissBuild(sessionID: "s1", platform: .android))
    }

    @Test func thePageListsBothBuildsWithoutTurns() {
        let two = snapshot([session(builds: [running(.iOS, since: 84, estimate: 150), running(.android, since: 50, estimate: 100)])])
        for offset in [0.0, 3] {
            let page = PhonesPageModel(
                snapshot: two, connects: [:], dismissed: [], now: turnStart.addingTimeInterval(offset), rules: .standard
            )
            // Both in their server's row, the latest first, as ever; no line of their own.
            #expect(page.builds.isEmpty)
            #expect(page.servers.flatMap(\.builds).map(\.platform) == [.android, .iOS])
        }
    }

    /// A running build says where it goes and how long it has run, never its estimate: the ring shows that alone,
    /// waiting at 95% past it until the build ends, never a spinner; and no ×, which would read as cancel.
    @Test func aBuildSaysOnlyHowLongItHasRun() {
        let onTime = card(snapshot([session(builds: [running(.iOS, since: 84, estimate: 150)])]), at: 0).build
        #expect(onTime?.text == "iOS for Åsa's iPhone · 1:24" && onTime?.state == .running(progress: 84.0 / 150))
        let late = card(snapshot([session(builds: [running(.iOS, since: 161, estimate: 150)])]), at: 0).build
        #expect(late?.text == "iOS for Åsa's iPhone · 2:41")
        #expect(late?.state == .running(progress: 0.95) && late?.canDismiss == false)
        // With no estimate, a ring that fills more slowly as it goes, about half way at two minutes.
        let none = { (seconds: TimeInterval) in card(snapshot([session(builds: [running(.iOS, since: seconds, estimate: nil)])]), at: 0).build?.state }
        guard case .running(let early?)? = none(10), case .running(let half?)? = none(120), case .running(let long?)? = none(3_600) else {
            Issue.record("no ring without an estimate")
            return
        }
        #expect(early > 0 && early < half && abs(half - 0.49) < 0.02 && long == 0.95)
    }

    /// A guess is drawn as the curve, scaled by the guess; the plugin's own progress, where it sends one, is drawn as
    /// it is (it never goes back), only capped; and the ring never goes back when the estimate grows.
    @Test func theRingFollowsThePluginsProgressWhereItSendsOne() {
        #expect(abs(PhonesTimers.progress(elapsed: 120, estimate: 150, isGuess: true) - (1 - exp(-120.0 / 150))) < 1e-9)
        #expect(abs(PhonesTimers.progress(elapsed: 120, estimate: 0) - (1 - exp(-120.0 / 180))) < 1e-9)
        #expect(PhonesTimers.progress(elapsed: 60, estimate: 120, reported: 0.8) == 0.8)
        #expect(PhonesTimers.progress(elapsed: 60, estimate: 120, reported: 0.2) == 0.2)
        #expect(PhonesTimers.progress(elapsed: 60, estimate: 120, reported: 0.99) == 0.95)
        // The plugin revised the estimate up (a cold build): its progress holds the ring where it was.
        let before = PhonesTimers.progress(elapsed: 100, estimate: 120, reported: 0.8)
        let after = PhonesTimers.progress(elapsed: 101, estimate: 480, reported: 0.84)
        #expect(after >= before)
        var b = SessionFile.Build(platform: .iOS, target: "Åsa's iPhone", status: .running, startedAt: ms(turnStart) - 60_000,
                                  estimateMs: 120_000, progress: 0.7, port: 8082)
        #expect(card(snapshot([session(builds: [b])]), at: 0).build?.state == .running(progress: 0.7))
        b.estimateIsGuess = true
        b.progress = nil
        #expect(card(snapshot([session(builds: [b])]), at: 0).build?.state
            == .running(progress: PhonesTimers.progress(elapsed: 60, estimate: 120, isGuess: true)))
    }

    /// A build long past its estimate, or one with none that has run twenty minutes, may be stuck (a signing
    /// prompt, a shell gone while its session lives on): it can be cleared, though one only a little late cannot.
    @Test func aStuckBuildCanBeCleared() {
        // Twice the estimate and five minutes over: 150 s → 450 s.
        let slow = card(snapshot([session(builds: [running(.iOS, since: 449, estimate: 150)])]), at: 0).build
        #expect(slow?.canDismiss == false)
        let stuck = card(snapshot([session(builds: [running(.iOS, since: 451, estimate: 150)])]), at: 0).build
        #expect(stuck?.canDismiss == true)
        #expect(!PhonesTimers.isStuck(elapsed: 1_199, estimate: 0))
        #expect(PhonesTimers.isStuck(elapsed: 1_201, estimate: 0))
        // A long build is not called stuck early: 20 minutes estimated → stuck only after 40.
        #expect(!PhonesTimers.isStuck(elapsed: 2_399, estimate: 1_200))
    }

    /// The plugin's revised estimate says when a build is stuck, while the ring keeps to the first one: 451 s on the
    /// first 150 s waits at 95%, where the revised 600 s would draw 75%.
    @Test func aRevisedEstimateSaysWhenItIsStuck() {
        var slow = running(.iOS, since: 451, estimate: 150)
        slow.revisedEstimateMs = 600_000
        let line = card(snapshot([session(builds: [slow])]), at: 0).build
        #expect(line?.canDismiss == false && line?.state == .running(progress: 0.95))
    }

    /// A build the person stopped is no failure: a quiet line to dismiss, no row, no Ask Claude, nothing in the wing.
    @Test func aStoppedBuildIsNotAFailure() {
        var stopped = failed(.iOS, started: 60, ended: 5)
        stopped.errorKind = .stopped
        let shown = card(snapshot([session(builds: [stopped])]), at: 0)
        #expect(shown.build?.text == "iOS build stopped after 0:55" && shown.build?.state == .stopped && shown.build?.canDismiss == true)
        #expect(!shown.rows.contains { $0.dismiss == .dismissBuild(sessionID: "s1", platform: .iOS) })
        #expect(PhonesActivity.make(sessions: [session(builds: [stopped])], dismissed: [], now: turnStart) == nil)
    }

    /// The wing says where a finished build ended: live on the phone, else installed, else built only.
    @Test func theDoneWingSaysWhereTheBuildEnded() {
        let done = SessionFile.Build(platform: .iOS, status: .done, startedAt: ms(turnStart) - 90_000, endedAt: ms(turnStart) - 1_000)
        let file = session(builds: [done])
        let live = PhonesActivity.make(sessions: [file], dismissed: [], now: turnStart) { _, _ in "Åsa's iPhone" }
        #expect(live?.leadingText == "Live on Åsa's iPhone" && live?.showsOverFullscreen == true)
        #expect(PhonesActivity.make(sessions: [file], dismissed: [], now: turnStart)?.leadingText == "Installed")
        var built = done
        built.outcome = .built
        let app = PhonesActivity.make(sessions: [session(builds: [built])], dismissed: [], now: turnStart) { _, _ in "Åsa's iPhone" }
        #expect(app?.leadingText == "Built")
        #expect(card(snapshot([session(builds: [built])]), at: 0).build?.text == "iOS app built in 1:29")
    }

    @Test func aFinishIsFeltOnceAsItHappens() {
        let run = running(.iOS, since: 30)
        var done = run
        done.status = .done; done.endedAt = ms(turnStart)
        #expect(PhonesLogic.aBuildFinished(from: [session(builds: [run])], to: [session(builds: [done])]))
        #expect(!PhonesLogic.aBuildFinished(from: [session(builds: [done])], to: [session(builds: [done])]))
        #expect(!PhonesLogic.aBuildFinished(from: [], to: [session(builds: [done])]), "a build found finished is not felt")
    }
}

@Suite("A running build's line")
struct BuildLineSplitTests {
    @Test func theTimeIsKeptApartFromTheName() {
        let line = PhonesCardModel.BuildLine(
            sessionID: "s1", platform: .android, state: .running(progress: nil),
            text: "Android for Pixel 8 Pro with a long name · 1:06", canDismiss: false, target: "Pixel 8 Pro with a long name",
            elapsed: "1:06"
        )
        #expect(line.nameAndTime?.0 == "Android for Pixel 8 Pro with a long name" && line.nameAndTime?.1 == " · 1:06")
        var done = line
        done.elapsed = nil
        #expect(done.nameAndTime == nil, "a finished build's line stays whole")
    }
}
