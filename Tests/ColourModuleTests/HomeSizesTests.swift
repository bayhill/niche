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

    @Test func fits() {
        #expect(ColourBoxFit(.small) == .small)
        #expect(ColourBoxFit(.wide) == .strip && ColourBoxFit(.banner) == .strip)
        #expect(ColourBoxFit(.tall) == .column && ColourBoxFit(.large) == .column)
        // Only the column has room for a line under the empty title.
        #expect(ColourBoxFit.column.emptyMessage != nil)
        #expect(ColourBoxFit.small.emptyMessage == nil && ColourBoxFit.strip.emptyMessage == nil)
    }

    @Test func aBoxShowsTheNewestPickAndAsManyEarlierOnesAsFit() {
        let picks = ColourSamples.picks(now: Date()) + ColourSamples.picks(now: Date())
        let small = ColourBoxContent(picks: picks, fit: .small)
        #expect(small.newest == picks[0] && small.earlier.isEmpty)
        let strip = ColourBoxContent(picks: picks, fit: .strip)
        #expect(strip.newest == picks[0] && strip.earlier == Array(picks[1...5]))
        let two = ColourBoxContent(picks: Array(picks.prefix(2)), fit: .column)
        #expect(two.earlier == [picks[1]])
        let none = ColourBoxContent(picks: [], fit: .column)
        #expect(none.newest == nil && none.earlier.isEmpty)
    }
}
