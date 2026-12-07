@testable import ShelfModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Shelf offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    /// $TMPDIR as the run was given it: Foundation's `temporaryDirectory` ignores it, and runs side by side must not
    /// overwrite each other's sheets.
    static let dir = (ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory).appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func theSmallestSizeIsSmall() {
        #expect(ShelfModule.sample().homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
    }

    /// The sheet, for a person to look at: written only with NICHE_SNAPSHOTS set (`ViewSnapshot.enabled`).
    @Test(.enabled(if: ViewSnapshot.enabled)) func sizes() throws {
        let module = ShelfModule.sample()
        let url = try ViewSnapshot.writeSizes(allowed: module.homeSizes, to: Self.dir.appending(path: "home-sizes-shelf.png")) {
            AnyView(ShelfPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    /// Whole cards only: four on the page and at 3×2, three at 2×2, more on a larger tab, each at least the minimum and none past the edge.
    @Test func cardFit() {
        for size in [HomeSize?.none, .full, .large] {
            let fit = ShelfCardFit(size)
            let width = size.map { PanelLayout.boxSize(for: $0).width } ?? PanelLayout.pageSize.width
            #expect(fit.width >= ShelfCardFit.minimumWidth)
            #expect(CGFloat(fit.count) * fit.width + CGFloat(fit.count - 1) * Tokens.Spacing.s + 2 * CardRow<EmptyView>.margin <= width)
        }
        #expect(ShelfCardFit(nil).count == 4 && ShelfCardFit(.full).count == 4 && ShelfCardFit(.large).count == 3)
        // A larger tab: more across a wider page; three rows tall, as many as columns, wider, so they keep their shape.
        #expect(ShelfCardFit(nil, tabGrid: HomeSize(columns: 4, rows: 2)).count == 6)
        #expect(ShelfCardFit(nil, tabGrid: HomeSize(columns: 3, rows: 3)).count == 3)
        #expect(ShelfCardFit(nil, tabGrid: HomeGrid.maximum).count == 4)
        #expect(ShelfCardFit(nil, tabGrid: HomeGrid.maximum).width > ShelfCardFit(nil).width)
        #expect(ShelfCardFit(nil, tabGrid: HomeGrid.standard) == ShelfCardFit(nil))
        #expect(ShelfCardFit(width: 100).count == 1)
    }

    @Test func compactFit() throws {
        #expect(ShelfCompactFit(nil) == nil && ShelfCompactFit(.large) == nil && ShelfCompactFit(.full) == nil)
        let small = try #require(ShelfCompactFit(.small)), tall = try #require(ShelfCompactFit(.tall))
        let wide = try #require(ShelfCompactFit(.wide)), tower = try #require(ShelfCompactFit(.tower))
        let items = Array(1...7)
        #expect(small.split(items) == [[1]])
        #expect(tall.split(items) == [[1, 2, 3]])
        #expect(tower.split(items) == [[1, 2, 3, 4, 5]])
        #expect(wide.split(items) == [[1], [2]])
        #expect(tall.split([1, 2]) == [[1, 2]] && wide.split([1]) == [[1]] && small.split([Int]()) == [])
        // The rows fit under the header in every compact size, and one more would not.
        for size in [HomeSize.small, .wide, .tall, .tower] {
            let fit = try #require(ShelfCompactFit(size))
            func height(_ rows: Int) -> CGFloat {
                2 * Tokens.Spacing.m + ShelfCompactFit.headerHeight + Tokens.Spacing.xs
                    + CGFloat(rows) * ShelfCompactFit.rowHeight + CGFloat(rows - 1) * Tokens.Spacing.s
            }
            let box = PanelLayout.boxSize(for: size).height
            #expect(height(fit.rows) <= box && height(fit.rows + 1) > box)
        }
        #expect(ShelfCompactFit.detail(size: 264_000, kind: "Image", age: 10) == "264 KB · now")
        #expect(ShelfCompactFit.detail(size: nil, kind: "Folder", age: 3 * 3600) == "Folder · 3h")
    }
}
