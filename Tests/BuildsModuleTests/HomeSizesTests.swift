@testable import BuildsModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Builds offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    /// $TMPDIR as set, which Foundation's `temporaryDirectory` no longer follows on macOS 26.
    static let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory(), isDirectory: true)
        .appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func sizes() throws {
        let module = BuildsModule.sample()
        #expect(module.homeSizes == [.full, .small, .wide, .tall])
        #expect(module.homeSizes.contains { $0.area <= 2 })
        let url = try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "home-sizes-builds.png")) {
            AnyView(BuildsPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    @Test func aBoxLeadsWithTheRunThatMatters() {
        #expect(BuildsBoxFit(.small) == .small && BuildsBoxFit(.wide) == .strip && BuildsBoxFit(.tall) == .column)
        let rows = Self.sampleRows()
        // Running first, then the failure, then by recency.
        #expect(BuildsBoxFit.small.rows(rows).map(\.repository.name) == ["api"])
        #expect(BuildsBoxFit.strip.rows(rows).map(\.repository.name) == ["api"])
        #expect(BuildsBoxFit.column.rows(rows).map(\.repository.name) == ["api", "docs", "storefront"])
        #expect(BuildsBoxFit.column.rows([]).isEmpty)
    }

    @Test func detailsAndCountFollowTheFitAndTheListsLength() {
        #expect(BuildsBoxFit.small.details(total: 1) == BuildBoxDetails.none)
        #expect(BuildsBoxFit.strip.details(total: 4) == .trailing)
        #expect(BuildsBoxFit.column.details(total: 1) == .below && BuildsBoxFit.column.details(total: 2) == .belowJoined)
        #expect(BuildsBoxFit.column.details(total: 3) == BuildBoxDetails.none)
        // The rest of the repositories are counted only when some are left out.
        #expect(BuildsBoxFit.small.countText(total: 1) == nil && BuildsBoxFit.small.countText(total: 4) == "1 of 4")
        #expect(BuildsBoxFit.column.countText(total: 3) == nil && BuildsBoxFit.column.countText(total: 4) == "3 of 4")
        #expect(BuildsBoxFit.column.showsMessage && !BuildsBoxFit.small.showsMessage && !BuildsBoxFit.strip.showsMessage)
    }

    /// A run that just finished sorts below one in flight; the glyph flies into it only when the box shows it.
    @Test func theHeroIsAShownRow() throws {
        let shown = BuildsBoxFit.small.rows(Self.sampleRows())
        let api = shown[0].id
        let storefront = try #require(Self.sampleRows().first { $0.repository.name == "storefront" }).id
        #expect(BuildsBoxFit.heroID(shown: shown, announced: nil) == api)
        #expect(BuildsBoxFit.heroID(shown: shown, announced: storefront) == api)
        let column = BuildsBoxFit.column.rows(Self.sampleRows())
        #expect(BuildsBoxFit.heroID(shown: column, announced: storefront) == storefront)
        #expect(BuildsBoxFit.heroID(shown: [], announced: storefront) == nil)
    }

    @Test func messages() {
        #expect(BuildsBoxMessage(.ready) == nil)
        #expect(BuildsBoxMessage(.noRepositories)?.title == "Add a repository in Settings")
        #expect(BuildsBoxMessage(.ghMissing)?.title == "Install the GitHub CLI")
        #expect(BuildsBoxMessage(.signedOut)?.title == "Sign in to the GitHub CLI")
        #expect(BuildsBoxMessage(.noRepositories)?.message == "CI runs for the checked-out branch show here.")
        #expect(BuildsBoxMessage(.ghMissing)?.message == "Homebrew installs it with brew install gh.")
        #expect(BuildsBoxMessage(.signedOut)?.message == "Run gh auth login in Terminal.")
    }

    /// Each compact layout in each state, one PNG per layout and state.
    @Test func compactLayouts() throws {
        let now = Date()
        let repository = BuildRepository(
            folderPath: "/Users/example/Developer/x", host: "github.com", owner: "acme", name: "a-repository-with-a-long-name"
        )
        let long = BuildRun(
            id: 9, workflow: "Continuous integration and deployment", branch: "feature/PH-1234-a-rather-long-branch-name",
            status: "completed", conclusion: "action_required", createdAt: now.addingTimeInterval(-600),
            url: URL(string: "https://github.com/acme/x/actions/runs/9")
        )
        func other(_ name: String) -> BuildRepository {
            BuildRepository(folderPath: "/Users/example/Developer/\(name)", host: "github.com", owner: "acme", name: name)
        }
        let quiet = [
            BuildRow(repository: other("fresh"), content: .loading),
            BuildRow(repository: other("empty"), content: .noRuns),
            BuildRow(repository: other("gone"), content: .problem(.notFound)),
        ]
        func run(_ id: Int, _ workflow: String, _ branch: String, _ status: String, _ conclusion: String = "") -> BuildRun {
            BuildRun(
                id: id, workflow: workflow, branch: branch, status: status, conclusion: conclusion,
                createdAt: now.addingTimeInterval(-Double(id) * 60), url: URL(string: "https://github.com/acme/x/actions/runs/\(id)")
            )
        }
        let passed = BuildRow(repository: other("storefront"), content: .run(run(18, "CI", "main", "completed", "success")))
        let failed = BuildRow(repository: other("docs"), content: .run(run(47, "Deploy", "main", "completed", "failure")))
        let running = BuildRow(repository: other("api"), content: .run(run(3, "Test", "feature/checkout", "in_progress")))
        let states: [(String, BuildsModule.Status, [BuildRow])] = [
            ("one", .ready, [passed]), ("failed", .ready, [failed]), ("inProgress", .ready, [running]),
            ("two", .ready, [running, failed]),
            ("twoLong", .ready, [BuildRow(repository: repository, content: .run(long)), failed]),
            ("noRepositories", .noRepositories, []), ("ghMissing", .ghMissing, []), ("signedOut", .signedOut, []),
            ("sample", .ready, Self.sampleRows()), ("long", .ready, [BuildRow(repository: repository, content: .run(long))]),
            ("loading", .ready, [quiet[0]]), ("noRuns", .ready, [quiet[1]]), ("problem", .ready, [quiet[2]]), ("quiet", .ready, quiet),
        ]
        for (fit, size) in [(BuildsBoxFit.small, HomeSize.small), (.strip, .wide), (.column, .tall)] {
            for (name, status, rows) in states {
                try ViewSnapshot.write(
                    BuildsBoxContent(status: status, rows: rows, fit: fit, open: { _ in }),
                    size: PanelLayout.boxSize(for: size), to: Self.dir.appending(path: "builds-\(fit)-\(name).png")
                )
            }
        }
    }

    private static func sampleRows() -> [BuildRow] {
        let (repositories, outcomes) = BuildsSamples.make(now: Date())
        return BuildBoard.rows(repositories: repositories, outcomes: outcomes)
    }
}
