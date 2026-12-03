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
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func sizes() throws {
        let module = ColourModule.sample()
        #expect(module.homeSizes == [.full, .small, .wide, .tall])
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
        #expect(ColourBoxFit.small.emptyTitle == "Pick a colour" && ColourBoxFit.strip.emptyTitle == "Pick a colour anywhere on screen")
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

    /// Each compact layout with no pick, and with the sample in every format (OKLCH and Display P3 are the widest),
    /// one PNG per layout and state.
    @Test func compactLayouts() throws {
        let picks = ColourSamples.picks(now: Date())
        let cases: [(String, [ColourPick], ColourFormat)] = [("empty", [], .hex)]
            + ColourFormat.allCases.map { ("\($0)", picks, $0) }
        for (fit, size) in [(ColourBoxFit.small, HomeSize.small), (.strip, .wide), (.column, .tall)] {
            for (name, picks, format) in cases {
                try ViewSnapshot.write(
                    ColourBoxContentView(picks: picks, format: format, copiedID: nil, fit: fit, pick: {}, copy: { _ in }),
                    size: PanelLayout.boxSize(for: size), to: Self.dir.appending(path: "colour-\(fit)-\(name).png")
                )
            }
        }
    }
}
