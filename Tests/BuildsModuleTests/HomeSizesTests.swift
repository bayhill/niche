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
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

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

    @Test func messages() {
        #expect(BuildsBoxMessage(.ready) == nil)
        #expect(BuildsBoxMessage(.noRepositories)?.title == "Add a repository in Settings")
        #expect(BuildsBoxMessage(.ghMissing)?.title == "Install the GitHub CLI")
        #expect(BuildsBoxMessage(.signedOut)?.title == "Sign in to the GitHub CLI")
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
        let states: [(String, BuildsModule.Status, [BuildRow])] = [
            ("noRepositories", .noRepositories, []), ("ghMissing", .ghMissing, []), ("signedOut", .signedOut, []),
            ("sample", .ready, Self.sampleRows()), ("long", .ready, [BuildRow(repository: repository, content: .run(long))]),
            ("loading", .ready, [quiet[0]]), ("noRuns", .ready, [quiet[1]]), ("problem", .ready, [quiet[2]]), ("quiet", .ready, quiet),
        ]
        for (fit, size) in [(BuildsBoxFit.small, HomeSize.small), (.strip, .wide), (.column, .tall)] {
            for (name, status, rows) in states {
                try ViewSnapshot.write(
                    BuildsBoxContent(status: status, rows: rows, heroID: rows.first?.id, fit: fit, open: { _ in }),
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
