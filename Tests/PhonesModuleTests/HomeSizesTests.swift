@testable import PhonesModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Phones offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    static let dir = snapshotTemp.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func theSmallestSizeIsSmall() {
        #expect(PhonesModule.sample().homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
    }

    /// The sheet, for a person to look at: written only with NICHE_SNAPSHOTS set (`ViewSnapshot.enabled`).
    @Test(.enabled(if: ViewSnapshot.enabled)) func sizes() throws {
        let module = PhonesModule.sample()
        let url = try ViewSnapshot.writeSizes(allowed: module.homeSizes, to: Self.dir.appending(path: "home-sizes-phones.png")) {
            AnyView(PhonesPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    /// Never 1×1, which the card has no layout for; from one column two rows tall or one row two columns wide, every
    /// span up.
    @Test func noSizeIsOneCell() {
        let sizes = PhonesModule.sample().homeSizes
        #expect(sizes.minimums == [.wide, .tall])
        #expect(!sizes.allows(.small) && sizes.allows(.tower) && sizes.allows(HomeSize(columns: 4, rows: 1)))
        #expect(sizes.spans(upTo: HomeGrid.maximum).allSatisfy { HomeFit($0, fullIsPage: true) != .small })
    }

    /// One stacked phone for each row of cells in a column, never more than the card's model holds.
    @Test func aColumnShowsAPhonePerRowOfCells() {
        #expect(PhonesColumnContent.maxRows(rows: 2) == 2 && PhonesColumnContent.maxRows(rows: 3) == 3)
        #expect(PhonesColumnContent.maxRows(rows: 9) == PhonesCardModel.maxRows)
    }
}
