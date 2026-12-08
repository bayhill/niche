@testable import ClipboardModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Clipboard offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    /// $TMPDIR as the run was given it: Foundation's `temporaryDirectory` ignores it, and runs side by side must not
    /// overwrite each other's sheets.
    static let dir = (ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory).appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func theSmallestSizeIsSmall() {
        #expect(ClipboardModule.sample().homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
    }

    /// The sheet, for a person to look at: written only with NICHE_SNAPSHOTS set (`ViewSnapshot.enabled`).
    @Test(.enabled(if: ViewSnapshot.enabled)) func sizes() throws {
        let module = ClipboardModule.sample()
        let url = try ViewSnapshot.writeSizes(allowed: module.homeSizes, to: Self.dir.appending(path: "home-sizes-clipboard.png")) {
            AnyView(ClipboardPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    /// Whole cards only: four on the page and at 3×2, three at 2×2, more on a larger tab, each at least the minimum and none past the edge.
    @Test func cardFit() {
        for size in [HomeSize?.none, .full, .large] {
            let fit = ClipboardCardFit(size)
            let width = size.map { PanelLayout.boxSize(for: $0).width } ?? PanelLayout.pageSize.width
            #expect(fit.width >= ClipboardCardFit.minimumWidth)
            #expect(CGFloat(fit.count) * fit.width + CGFloat(fit.count - 1) * Tokens.Spacing.s + 2 * CardRow<EmptyView>.margin <= width)
        }
        #expect(ClipboardCardFit(nil).count == 4 && ClipboardCardFit(.full).count == 4 && ClipboardCardFit(.large).count == 3)
        // A larger tab: more across a wider page; three rows tall, as many as columns, wider, so they keep their shape.
        #expect(ClipboardCardFit(nil, tabGrid: HomeSize(columns: 4, rows: 2)).count == 6)
        #expect(ClipboardCardFit(nil, tabGrid: HomeSize(columns: 3, rows: 3)).count == 3)
        #expect(ClipboardCardFit(nil, tabGrid: HomeGrid.maximum).count == 4)
        #expect(ClipboardCardFit(nil, tabGrid: HomeGrid.maximum).width > ClipboardCardFit(nil).width)
        #expect(ClipboardCardFit(nil, tabGrid: HomeGrid.standard) == ClipboardCardFit(nil))
    }

    @Test func linksWrapBetweenTheirParts() {
        #expect(ClipCardText.wrappable("apple.com/mac") == "apple.\u{200B}com/\u{200B}mac")
        #expect(ClipCardText.wrappable("plain") == "plain")
    }

    @Test func compactFit() throws {
        #expect(ClipboardCompactFit(nil) == nil && ClipboardCompactFit(.large) == nil && ClipboardCompactFit(.full) == nil)
        let small = try #require(ClipboardCompactFit(.small)), tall = try #require(ClipboardCompactFit(.tall))
        let wide = try #require(ClipboardCompactFit(.wide)), tower = try #require(ClipboardCompactFit(.tower))
        let items = Array(1...7)
        #expect(small.split(items) == [[1]] && tall.split(items) == [[1, 2, 3]] && wide.split(items) == [[1], [2]])
        #expect(tower.split(items) == [Array(1...5)])
        #expect(tall.split([1, 2]) == [[1, 2]] && wide.split([1]) == [[1]] && small.split([Int]()) == [])

        let now = Date()
        let link = ClipboardEntry(content: .text("https://www.apple.com/mac/"), copiedAt: now, sourceApp: "Safari")
        #expect(ClipboardCompactFit.title(link) == "apple.com/mac" && ClipboardCompactFit.detail(link, age: 300) == "Safari · 5m")
        let colour = ClipboardEntry(content: .text("rgb(64, 158, 255)"), copiedAt: now)
        #expect(ClipboardCompactFit.title(colour) == "#409EFF" && ClipboardCompactFit.detail(colour, age: 0) == "now")
    }

    /// Every size the widget offers either gets the page or rows that fit under the header with room for no more,
    /// one row high where the box is one cell high; 1×2 keeps the brief's three rows.
    @Test func compactRowsFitTheirBox() {
        for size in ClipboardModule.sample().homeSizes.spans(upTo: HomeGrid.maximum) {
            guard let fit = ClipboardCompactFit(size) else {
                #expect(size.columns > 1 && size.rows > 1)
                continue
            }
            let height = ClipboardCompactFit.listHeight(for: size)
            let used = { (rows: Int) in CGFloat(rows) * ClipboardCompactFit.rowHeight + CGFloat(rows - 1) * Tokens.Spacing.s }
            #expect(used(fit.rows) <= height, "\(size)")
            #expect(size.rows == 1 ? fit.rows == 1 : used(fit.rows + 1) > height, "\(size)")
        }
        #expect(ClipboardCompactFit(.tall)?.rows == 3)
    }

    /// One prompt per state, the same at every size: refused access has exactly one way out, System Settings;
    /// off and empty ask for nothing.
    @Test func prompts() {
        #expect(ClipboardPrompt(status: .monitoring, isEmpty: false) == nil)
        #expect(ClipboardPrompt(status: .monitoring, isEmpty: true)?.action == nil)
        #expect(ClipboardPrompt(status: .off, isEmpty: true)?.action == nil)
        #expect(ClipboardPrompt(status: .paused, isEmpty: false)?.action == .resume)
        #expect(ClipboardPrompt(status: .denied, isEmpty: true)?.action == .openSystemSettings)
        #expect(ClipboardPrompt(status: .denied, isEmpty: false) == ClipboardPrompt(status: .denied, isEmpty: true))
    }
}
