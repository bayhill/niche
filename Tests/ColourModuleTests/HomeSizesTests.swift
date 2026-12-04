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

    @Test func sizes() throws {
        let module = ColourModule.sample()
        #expect(module.homeSizes.contains { $0.area <= 2 })
        let url = try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "home-sizes-colour.png")) {
            AnyView(ColourPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    @Test func theWholeGridAndTheTabGetThePageAndEveryOtherSizeABox() {
        #expect(ColourPanel.fit(for: nil) == .page && ColourPanel.fit(for: .full) == .page)
        #expect(ColourPanel.fit(for: .small) == .small)
        #expect(ColourPanel.fit(for: .wide) == .strip && ColourPanel.fit(for: .banner) == .strip)
        #expect(ColourPanel.fit(for: .tall) == .column && ColourPanel.fit(for: .large) == .large)
        // Two rows or more draw the newest as a wide swatch; one row beside its value.
        #expect(HomeFit.column.showsWideSwatch && HomeFit.large.showsWideSwatch)
        #expect(!HomeFit.small.showsWideSwatch && !HomeFit.strip.showsWideSwatch)
    }

    @Test func theEarlierSwatchesFitTheNarrowestBoxOfTheirFit() {
        for size in [HomeSize.tall, .large] {
            let inner = PanelLayout.boxSize(for: size).width - 2 * Tokens.Spacing.m
            #expect(EarlierSwatches.width(count: HomeFit(size).earlierCount) <= inner, "\(size)")
        }
        // 2×2 has room for every earlier pick the history keeps.
        #expect(HomeFit.large.earlierCount == ColourHistory.defaultCapacity - 1)
    }

    @Test func aBoxShowsTheNewestPickAndAsManyEarlierOnesAsFit() {
        let picks = (0..<3).flatMap { _ in ColourSamples.picks(now: Date()) }
        let small = ColourBoxContent(picks: picks, fit: .small)
        #expect(small.newest == picks[0] && small.earlier.isEmpty)
        let strip = ColourBoxContent(picks: picks, fit: .strip)
        #expect(strip.newest == picks[0] && strip.earlier == Array(picks[1...5]))
        let two = ColourBoxContent(picks: Array(picks.prefix(2)), fit: .column)
        #expect(two.earlier == [picks[1]])
        let large = ColourBoxContent(picks: picks, fit: .large)
        #expect(large.earlier == Array(picks[1...11]))
        let none = ColourBoxContent(picks: [], fit: .column)
        #expect(none.newest == nil && none.earlier.isEmpty)
    }
}
