@testable import ColourModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Colour offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    /// $TMPDIR as set, which Foundation's `temporaryDirectory` no longer follows on macOS 26.
    static let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory(), isDirectory: true)
        .appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func theSmallestSizeIsSmall() {
        #expect(ColourModule.sample().homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
    }

    /// The sheet, for a person to look at: written only with NICHE_SNAPSHOTS set (`ViewSnapshot.enabled`).
    @Test(.enabled(if: ViewSnapshot.enabled)) func sizes() throws {
        let module = ColourModule.sample()
        let url = try ViewSnapshot.writeSizes(allowed: module.homeSizes, to: Self.dir.appending(path: "home-sizes-colour.png")) {
            AnyView(ColourPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    @Test func theWholeGridAndTheTabGetThePageAndEveryOtherSizeABox() {
        #expect(ColourPanel.fit(for: nil) == .page && ColourPanel.fit(for: .full) == .page)
        #expect(ColourPanel.fit(for: HomeSize(columns: 4, rows: 3)) == .page && ColourPanel.fit(for: HomeSize(columns: 2, rows: 3)) == .large)
        #expect(ColourPanel.fit(for: .small) == .small)
        #expect(ColourPanel.fit(for: .wide) == .strip && ColourPanel.fit(for: .banner) == .strip)
        #expect(ColourPanel.fit(for: .tall) == .column && ColourPanel.fit(for: .large) == .large)
        // Two rows or more draw the newest as a wide swatch; one row beside its value.
        #expect(HomeFit.column.showsWideSwatch && HomeFit.large.showsWideSwatch)
        #expect(!HomeFit.small.showsWideSwatch && !HomeFit.strip.showsWideSwatch)
    }

    /// At every span below the page the earlier swatches fit the box inside its widget margins: in a row beside the
    /// newest pick's room, else across the box.
    @Test func theEarlierSwatchesFitEveryBox() {
        for size in HomeSize.spans(upTo: HomeGrid.maximum) where ColourPanel.fit(for: size) != .page {
            let layout = ColourBoxLayout(size)
            var inner = PanelLayout.boxSize(for: size).width - 2 * Tokens.Spacing.widget
            if layout.fit == .strip { inner -= ColourBoxLayout.newestRowWidth + ColourBoxLayout.rowGap }
            #expect(EarlierSwatches.width(count: layout.earlierCount) <= inner, "\(size)")
        }
        // A row shows five at 2×1 and more as it widens; from 2×2 up, every earlier pick the history keeps.
        #expect(ColourBoxLayout(.wide).earlierCount == 5)
        #expect(ColourBoxLayout(.banner).earlierCount > 5)
        #expect(ColourBoxLayout(.tall).earlierCount == 5 && ColourBoxLayout(.tower).earlierCount == 5)
        #expect(ColourBoxLayout(.large).earlierCount == ColourHistory.defaultCapacity - 1)
        #expect(ColourBoxLayout(.small).earlierCount == 0)
    }

    @Test func aBoxShowsTheNewestPickAndAsManyEarlierOnesAsFit() {
        let picks = (0..<3).flatMap { _ in ColourSamples.picks(now: Date()) }
        let small = ColourBoxContent(picks: picks, earlierCount: 0)
        #expect(small.newest == picks[0] && small.earlier.isEmpty)
        let strip = ColourBoxContent(picks: picks, earlierCount: 5)
        #expect(strip.newest == picks[0] && strip.earlier == Array(picks[1...5]))
        let two = ColourBoxContent(picks: Array(picks.prefix(2)), earlierCount: 5)
        #expect(two.earlier == [picks[1]])
        let large = ColourBoxContent(picks: picks, earlierCount: 11)
        #expect(large.earlier == Array(picks[1...11]))
        let none = ColourBoxContent(picks: [], earlierCount: 5)
        #expect(none.newest == nil && none.earlier.isEmpty)
    }

    /// The page's picks: two to a row on today's page and in a 3×2 box, three on a page or in a box four columns wide.
    @Test func thePageHasAColumnOfPicksForEachTheWidthHolds() {
        #expect(ColourPage.swatchColumns(forWidth: PanelLayout.pageSize.width) == 2)
        #expect(ColourPage.swatchColumns(forWidth: PanelLayout.boxSize(for: .full).width) == 2)
        #expect(ColourPage.swatchColumns(forWidth: PanelLayout.pageSize(for: HomeGrid.maximum).width) == 3)
        #expect(ColourPage.swatchColumns(forWidth: PanelLayout.boxSize(for: HomeGrid.maximum).width) == 3)
        #expect(ColourPage.swatchColumns(forWidth: 0) == 1, "always at least one")
    }
}
