import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

// Reload on All Devices: what it sends, when it is offered, and how long it says it was sent.

@Suite("Phones: reload on all devices")
@MainActor
struct ReloadTests {
    let now = Date(timeIntervalSince1970: 1_764_763_200)

    private func servers(apps: Int = 1) -> [AppServer] {
        [AppServer(port: 8081, pid: 1, folder: "/w/b", branch: "develop", apps: apps)]
    }

    @Test func aReloadIsSentToItsServerAndNotedAsSentOrNot() async throws {
        let metro = FakeMetro([8081: "[]"])
        let rig = try Rig(metro: metro); defer { rig.cleanUp() }
        rig.module.snapshot = Snapshot(servers: servers() + [AppServer(port: 8082, pid: 2)], checkedAt: rig.clock.now)
        await rig.module.reloadServer(8081)
        #expect(metro.reloads == [8081] && rig.module.reloads[8081]?.outcome == .sent)
        // A server that does not answer did not take it.
        await rig.module.reloadServer(8082)
        #expect(rig.module.reloads[8082]?.outcome == .failed)
        // A port with no app server is never asked.
        await rig.module.reloadServer(8090)
        #expect(metro.reloads == [8081, 8082] && rig.module.reloads[8090] == nil)
    }

    @Test func aReloadIsOfferedOnlyWhileAnAppIsOnTheServer() {
        func page(apps: Int, phones: [Phone] = []) -> PhonesPageModel {
            PhonesPageModel(snapshot: Snapshot(phones: phones, servers: servers(apps: apps), checkedAt: now), connects: [:], starts: [:],
                            dismissed: [], now: now, rules: .standard)
        }
        #expect(page(apps: 0).servers[0].reload == nil)
        #expect(page(apps: 2).servers[0].reload?.action == .reload(port: 8081))
        // A phone the readings put on it counts even before the server's count does.
        let live = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable, livePort: 8081)
        #expect(page(apps: 0, phones: [live]).servers[0].reload?.action == .reload(port: 8081))
        // The card's one line carries it only while that line is one project's.
        let one = PhonesCardModel(snapshot: Snapshot(servers: servers(), checkedAt: now), connects: [:], starts: [:], dismissed: [],
                                  now: now, rules: .standard)
        #expect(one.servers?.button?.action == .reload(port: 8081))
        let two = PhonesCardModel(snapshot: Snapshot(servers: servers() + [AppServer(port: 8082, pid: 2, apps: 1)], checkedAt: now),
                                  connects: [:], starts: [:], dismissed: [], now: now, rules: .standard)
        #expect(two.servers?.button == nil)
    }

    @Test func aPhoneThatNeedsAReloadIsNotCountedLiveOnItsProjectsLine() {
        let stale = Phone(name: "Pixel 8", kind: .android, id: "P1", link: .cable, livePort: 8081, needsReload: true)
        let live = Phone(name: "Åsa's iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8081)
        func server(_ phones: [Phone]) -> PhonesPageModel.Server {
            PhonesPageModel(snapshot: Snapshot(phones: phones, servers: servers(), checkedAt: now), connects: [:], starts: [:],
                            dismissed: [], now: now, rules: .standard).servers[0]
        }
        #expect(server([stale]).tone == .off && !server([stale]).detail.contains("Pixel 8"))
        #expect(server([stale]).reload?.prominent == true)
        #expect(server([stale, live]).tone == .live && server([stale, live]).detail.contains("Åsa's iPhone"))
    }

    @Test func aSentReloadSaysSoBrieflyAndOneNotTakenSaysSoOnItsLine() {
        func server(_ record: ReloadRecord, after seconds: TimeInterval) -> PhonesPageModel.Server {
            PhonesPageModel(snapshot: Snapshot(servers: servers(), checkedAt: now), connects: [:], starts: [:], dismissed: [],
                            now: now.addingTimeInterval(seconds), rules: .standard, reloads: [8081: record]).servers[0]
        }
        let sent = ReloadRecord(at: now, outcome: .sent)
        #expect(server(sent, after: 1).reload?.symbol != nil)
        #expect(server(sent, after: PhonesTimers.reloadNote).reload?.symbol == nil)
        let failed = ReloadRecord(at: now, outcome: .failed)
        #expect(server(failed, after: 1).tone == .problem && server(failed, after: 1).reload?.symbol == nil)
        #expect(server(failed, after: PhonesTimers.reloadNote).tone == .live || server(failed, after: PhonesTimers.reloadNote).tone == .off)
    }
}
