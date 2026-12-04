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

    /// Only the next step that fits is offered: no Settings button in a single cell or when Settings cannot open.
    @Test func thePromptOffersItsButtonWhereItFits() throws {
        #expect(BuildsPrompt(.ready, hosts: []) == nil)
        let settings = try #require(BuildsPrompt(.noRepositories, hosts: []))
        #expect(settings.action(in: nil, canOpenSettings: true) == .openNicheSettings)
        #expect(settings.action(in: .wide, canOpenSettings: true) == .openNicheSettings)
        #expect(settings.action(in: .small, canOpenSettings: true) == nil)
        #expect(settings.action(in: nil, canOpenSettings: false) == nil)
        let install = try #require(BuildsPrompt(.ghMissing, hosts: []))
        #expect(install.action(in: .small, canOpenSettings: false) == .copy(command: "brew install gh"))
        let signIn = try #require(BuildsPrompt(.signedOut, hosts: ["github.com"]))
        #expect(signIn.action(in: .small, canOpenSettings: false) == .copy(command: "gh auth login"))
    }

    private static func sampleRows() -> [BuildRow] {
        let (repositories, outcomes) = BuildsSamples.make(now: Date())
        return BuildBoard.rows(repositories: repositories, outcomes: outcomes)
    }
}
