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

    @Test func theSmallestSizeIsSmall() {
        #expect(BuildsModule.sample().homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
    }

    /// The sheet, for a person to look at: written only with NICHE_SNAPSHOTS set (`ViewSnapshot.enabled`).
    @Test(.enabled(if: ViewSnapshot.enabled)) func sizes() throws {
        let module = BuildsModule.sample()
        let url = try ViewSnapshot.writeSizes(allowed: module.homeSizes, to: Self.dir.appending(path: "home-sizes-builds.png")) {
            AnyView(BuildsPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    @Test func aWidgetLeadsWithTheRunThatMatters() {
        let rows = Self.sampleRows()
        // Running first, then the failure, then by recency.
        #expect(BuildsBoxLayout(.small).rows(rows).map(\.repository.name) == ["api"])
        #expect(BuildsBoxLayout(.wide).rows(rows).map(\.repository.name) == ["api"])
        #expect(BuildsBoxLayout(.tall).rows(rows).map(\.repository.name) == ["api", "docs", "storefront"])
        #expect(BuildsBoxLayout(.tower).rows(rows).map(\.repository.name) == ["api", "docs", "storefront", "mobile"])
        #expect(BuildsBoxLayout(.tall).rows([]).isEmpty)
    }

    /// Each size shows as many rows as its height holds, and the 2×2 is the 1×2's list with the 2×1's details.
    @Test func rowsFollowTheHeight() {
        #expect(BuildsBoxLayout(.small).rowCount == 1 && BuildsBoxLayout(.wide).rowCount == 1)
        #expect(BuildsBoxLayout(.tall).rowCount == 3 && BuildsBoxLayout(.large).rowCount == 3)
        #expect(BuildsBoxLayout(.tower).rowCount > BuildsBoxLayout(.tall).rowCount)
        #expect(BuildsBoxLayout(.small).details(total: 4) == BuildBoxDetails.none)
        #expect(BuildsBoxLayout(.wide).details(total: 4) == .trailing && BuildsBoxLayout(.large).details(total: 4) == .trailing)
        // One column puts the details under the state while the shown rows have the height for them.
        #expect(BuildsBoxLayout(.tall).details(total: 1) == .below && BuildsBoxLayout(.tall).details(total: 3) == BuildBoxDetails.none)
        #expect(BuildsBoxLayout(.tower).details(total: 3) == .below && BuildsBoxLayout(.tower).details(total: 4) == .belowJoined)
        // The rest of the repositories are counted only when some are left out.
        #expect(BuildsBoxLayout(.small).countText(total: 1) == nil && BuildsBoxLayout(.small).countText(total: 4) == "1 of 4")
        #expect(BuildsBoxLayout(.tall).countText(total: 3) == nil && BuildsBoxLayout(.tall).countText(total: 4) == "3 of 4")
    }

    /// Whatever the list's length, the rows a widget shows, with their details, fit under its header.
    @Test func everyOfferedSizeHoldsItsRows() {
        let module = BuildsModule.sample()
        for size in module.homeSizes.spans(upTo: HomeGrid.maximum) where HomeFit(size, fullIsPage: true) != .page {
            let layout = BuildsBoxLayout(size)
            for total in 0...10 {
                let shown = CGFloat(min(total, layout.rowCount))
                #expect(shown * BuildsBoxLayout.rowHeight(layout.details(total: total)) <= layout.rowSpace, "\(size), \(total) rows")
            }
        }
    }

    /// A run that just finished sorts below one in flight; the glyph flies into it only when the widget shows it.
    @Test func theHeroIsAShownRow() throws {
        let shown = BuildsBoxLayout(.small).rows(Self.sampleRows())
        let api = shown[0].id
        let storefront = try #require(Self.sampleRows().first { $0.repository.name == "storefront" }).id
        #expect(BuildsBoxLayout.heroID(shown: shown, announced: nil) == api)
        #expect(BuildsBoxLayout.heroID(shown: shown, announced: storefront) == api)
        let column = BuildsBoxLayout(.tall).rows(Self.sampleRows())
        #expect(BuildsBoxLayout.heroID(shown: column, announced: storefront) == storefront)
        #expect(BuildsBoxLayout.heroID(shown: [], announced: storefront) == nil)
    }

    /// Every size offers the next step, but Settings only where the app can open them.
    @Test func thePromptOffersItsButtonWhereItCanRun() throws {
        #expect(BuildsPrompt(.ready, hosts: []) == nil)
        let settings = try #require(BuildsPrompt(.noRepositories, hosts: []))
        #expect(settings.action(canOpenSettings: true) == .openNicheSettings)
        #expect(settings.action(canOpenSettings: false) == nil)
        let install = try #require(BuildsPrompt(.ghMissing, hosts: []))
        #expect(install.action(canOpenSettings: false) == .copy(command: "brew install gh"))
        let signIn = try #require(BuildsPrompt(.signedOut, hosts: ["github.com"]))
        #expect(signIn.action(canOpenSettings: false) == .copy(command: "gh auth login"))
    }

    private static func sampleRows() -> [BuildRow] {
        let (repositories, outcomes) = BuildsSamples.make(now: Date())
        return BuildBoard.rows(repositories: repositories, outcomes: outcomes)
    }
}
