import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing
@testable import PhonesModule

/// One sheet per state, with the view at every Home size and on its own tab, in $TMPDIR/niche-snapshots: for
/// checking each state at each size the module offers.
@Suite("Phones at every size")
@MainActor
struct PhonesStateSheetTests {
    static let dir = snapshotTemp.appending(path: "niche-snapshots", directoryHint: .isDirectory)
    static let now = Date(timeIntervalSince1970: 1_764_763_200)
    var now: Date { Self.now }

    /// The panel drawn from models, as `PhonesPanel` draws the module's.
    struct Sheet: View {
        let card: PhonesCardModel
        let page: PhonesPageModel
        @Environment(\.homeBoxSize) private var size

        var body: some View {
            if let size, size != .full {
                switch PhonesCardFit(size) {
                case .standard: PhonesCardContent(card: card, perform: { _ in })
                case .column: PhonesColumnContent(card: card, perform: { _ in })
                case .strip: PhonesStripContent(card: card, perform: { _ in })
                }
            } else {
                PhonesPageContent(page: page, perform: { _ in }, scrolls: false)
            }
        }
    }

    private func sheet(
        _ name: String, _ snapshot: Snapshot, connects: [String: ConnectRecord] = [:], starts: [String: StartRecord] = [:],
        at time: Date? = nil
    ) throws {
        let at = time ?? now
        let card = PhonesCardModel(snapshot: snapshot, connects: connects, starts: starts, dismissed: [], now: at, rules: .standard)
        let page = PhonesPageModel(snapshot: snapshot, connects: connects, starts: starts, dismissed: [], now: at, rules: .standard)
        let url = try ViewSnapshot.writeSizes(
            offered: PhonesModule.sample().homeSizes, to: Self.dir.appending(path: "phones-sheet-\(name).png")
        ) { AnyView(Sheet(card: card, page: page)) }
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    private func session(_ id: String, branch: String, build: SessionFile.Build? = nil) -> SessionFile {
        SessionFile(sessionID: id, cwd: "/w/\(id)", branch: branch, projectName: "harbour-app", isAppFolder: true,
                    updatedAt: ms(now), build: build)
    }

    @Test func theEmptyCardSaysWhatToDoOrWhichPhoneIsOutOfReach() {
        func card(_ phones: [Phone]) -> PhonesCardModel {
            PhonesCardModel(snapshot: Snapshot(phones: phones, checkedAt: now), connects: [:], starts: [:], dismissed: [], now: now, rules: .standard)
        }
        let none = card([])
        #expect(none.emptyTitle == "Plug in a phone or join the Mac's Wi‑Fi")
        #expect(none.emptyMessage == "Each one shows here with the branch it runs live.")
        let locked = card([Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off)])
        #expect(locked.emptyTitle == "Unlock or plug in Test iPhone" && locked.emptyMessage == nil)
        let two = card([Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off), Phone(name: "iPad", kind: .iPad, id: "U2", link: .off)])
        #expect(two.emptyTitle == "No phone reachable · unlock one, or plug it in")
        #expect(card([Phone(name: "Pixel 8", kind: .android, id: "P1", link: .wifi)]).emptyTitle == nil)
        let page = PhonesPageModel(snapshot: .empty(at: now), connects: [:], starts: [:], dismissed: [], now: now, rules: .standard)
        #expect(page.emptyMessage == PhonesCopy.emptyMessage)
        for text in [none.emptyTitle, none.emptyMessage, locked.emptyTitle, two.emptyTitle].compactMap(\.self) {
            #expect(!text.lowercased().contains("you") && !text.contains("!"))
        }
    }

    @Test func aLoneRowGetsTheLinesItsBoxHasRoomFor() {
        #expect(PhonesCardFit.column.detailLines(rows: 1) == 3 && PhonesCardFit.column.detailLines(rows: 2) == 1)
        #expect(PhonesCardFit.standard.detailLines(rows: 1) == 2 && PhonesCardFit.standard.detailLines(rows: 3) == 1)
    }

    @Test func everyStateAtEverySize() throws {
        // Nothing yet: no phone, no session, no server.
        try sheet("empty", .empty(at: now))

        // One phone, live on the one server.
        let server = AppServer(port: 8081, pid: 1, folder: "/w/s1", branch: "develop", ownerSessionID: "s1")
        try sheet("one", Snapshot(
            phones: [Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8081)],
            servers: [server], sessions: [session("s1", branch: "develop")], macName: "m.local", checkedAt: now
        ))

        // Many phones, two servers, one build running.
        let running = SessionFile.Build(
            platform: .iOS, target: "Test iPhone", phase: "Compiling", status: .running, startedAt: ms(now) - 42_000,
            estimateMs: 150_000, progress: 0.28, port: 8082
        )
        let many = Snapshot(
            phones: [
                Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8082),
                Phone(name: "Pixel 8", kind: .android, id: "P1", link: .wifi, livePort: 8081),
                Phone(name: "SM S911B", kind: .android, id: "R1", link: .cable),
                Phone(name: "Pixel 6a", kind: .android, id: "P2", link: .wifi),
                Phone(name: "iPad", kind: .iPad, id: "U2", link: .off),
            ],
            servers: [server, AppServer(port: 8082, pid: 2, folder: "/w/s2", branch: "HB-1204-tidy-the-settings", ownerSessionID: "s2")],
            sessions: [session("s1", branch: "develop"), session("s2", branch: "HB-1204-tidy-the-settings", build: running)],
            macName: "m.local", checkedAt: now
        )
        try sheet("many", many)

        // Long names: a phone's, and a 40-character branch.
        let longBranch = "feature/HB-1300-rework-the-onboarding-flow"
        try sheet("long", Snapshot(
            phones: [
                Phone(name: "Test iPhone with a rather long name for its owner", kind: .iPhone, id: "U1", link: .cable, livePort: 8081),
                Phone(name: "Samsung Galaxy S24 Ultra of the design team", kind: .android, id: "P1", link: .wifi),
            ],
            servers: [AppServer(port: 8081, pid: 1, folder: "/w/s1", branch: longBranch, ownerSessionID: "s1")],
            sessions: [session("s1", branch: longBranch)], macName: "m.local", checkedAt: now
        ))

        // A phone needing unlock, a Connect that failed, and a server that didn't start.
        let start = StartRecord(port: 8083, at: now.addingTimeInterval(-70), log: "/Users/sample/Library/Application Support/Niche/build-watch/servers/8083.log")
        try sheet("attention", Snapshot(
            phones: [
                Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off),
                Phone(name: "Pixel 8", kind: .android, id: "P1", link: .wifi),
            ],
            servers: [server], sessions: [session("s1", branch: "develop"), session("s2", branch: "HB-1205-x")],
            macName: "m.local", checkedAt: now
        ), connects: [
            "P1": ConnectRecord(phoneID: "P1", status: .failed, port: 8081, at: now.addingTimeInterval(-5),
                                error: "The Mac can't reach the phone. Unlock it and check the cable, then try again."),
        ], starts: ["s2": start])

        // Only phones the Mac can't reach now: the card, which leaves them out, says they are there.
        try sheet("unreachable", Snapshot(
            phones: [Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .off)],
            servers: [server], sessions: [session("s1", branch: "develop")], macName: "m.local", checkedAt: now
        ))

        // No phone at all, a failed build and a server: the empty state beside the build's row and the servers.
        let noDevice = SessionFile.Build(
            platform: .iOS, target: "Test iPhone with a rather long name for its owner", phase: "Failed", status: .failed,
            startedAt: ms(now) - 60_000, endedAt: ms(now) - 5_000, error: "error: no device", errorKind: .noDevice, port: 8081
        )
        try sheet("empty-failed-build", Snapshot(
            servers: [server], sessions: [session("s1", branch: "develop", build: noDevice)], macName: "m.local", checkedAt: now
        ))
        // The build's target is out of reach, under a long name.
        try sheet("unreachable-build", Snapshot(
            phones: [Phone(name: "Test iPhone with a rather long name for its owner", kind: .iPhone, id: "U1", link: .off)],
            servers: [server], sessions: [session("s1", branch: "develop", build: noDevice)], macName: "m.local", checkedAt: now
        ))

        // A failed build.
        let failed = SessionFile.Build(
            platform: .iOS, phase: "Failed", status: .failed, startedAt: ms(now) - 151_000, endedAt: ms(now) - 20_000,
            error: "error: No profiles for 'harbourApp' were found", errorKind: .signing, port: 8081
        )
        try sheet("failed-build", Snapshot(
            phones: [
                Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .cable, livePort: 8081),
                Phone(name: "Pixel 8", kind: .android, id: "P1", link: .wifi),
            ],
            servers: [server], sessions: [session("s1", branch: "develop", build: failed)], macName: "m.local", checkedAt: now
        ))

        // No build-watch plugin: phones and a server, but no session files.
        try sheet("no-plugin", Snapshot(
            phones: [
                Phone(name: "Test iPhone", kind: .iPhone, id: "U1", link: .wifi, livePort: 8081),
                Phone(name: "SM S911B", kind: .android, id: "R1", link: .cable),
            ],
            servers: [AppServer(port: 8081, pid: 1, folder: "/w/harbour-app", branch: "main", projectName: "harbour-app")],
            checkedAt: now
        ))
        print("snapshots in \(Self.dir.path)")
    }
}
