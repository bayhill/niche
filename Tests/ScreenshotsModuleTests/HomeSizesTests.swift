@testable import ScreenshotsModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Screenshots offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    /// $TMPDIR as the run was given it: Foundation's `temporaryDirectory` ignores it, and runs side by side must not
    /// overwrite each other's sheets.
    static let dir = (ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory).appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func theSmallestSizeIsSmall() {
        #expect(ScreenshotsModule.sample().homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
    }

    /// The sheet, for a person to look at: written only with NICHE_SNAPSHOTS set (`ViewSnapshot.enabled`).
    @Test(.enabled(if: ViewSnapshot.enabled)) func sizes() throws {
        let module = ScreenshotsModule.sample()
        let url = try ViewSnapshot.writeSizes(allowed: module.homeSizes, to: Self.dir.appending(path: "home-sizes-screenshots.png")) {
            AnyView(ScreenshotsPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    /// Whole tiles only: four on the page and at 3×2, three at 2×2, more on a larger tab, each at least the minimum and none past the edge.
    @Test func tileFit() {
        for size in [HomeSize?.none, .full, .large] {
            let fit = ScreenshotsTileFit(size)
            let width = size.map { PanelLayout.boxSize(for: $0).width } ?? PanelLayout.pageSize.width
            #expect(fit.width >= ScreenshotsTileFit.minimumWidth)
            #expect(CGFloat(fit.count) * fit.width + CGFloat(fit.count - 1) * Tokens.Spacing.s + 2 * CardRow<EmptyView>.margin <= width)
        }
        #expect(ScreenshotsTileFit(nil).count == 4 && ScreenshotsTileFit(.full).count == 4 && ScreenshotsTileFit(.large).count == 3)
        // A larger tab: more across a wider page; three rows tall, as many as columns, wider, so they keep their shape.
        #expect(ScreenshotsTileFit(nil, tabGrid: HomeSize(columns: 4, rows: 2)).count == 5)
        #expect(ScreenshotsTileFit(nil, tabGrid: HomeSize(columns: 3, rows: 3)).count == 3)
        #expect(ScreenshotsTileFit(nil, tabGrid: HomeGrid.maximum).count == 4)
        #expect(ScreenshotsTileFit(nil, tabGrid: HomeGrid.maximum).width > ScreenshotsTileFit(nil).width)
        #expect(ScreenshotsTileFit(nil, tabGrid: HomeGrid.standard) == ScreenshotsTileFit(nil))
        // Every tab keeps today's file size on each tile.
        for grid in [HomeGrid.standard, HomeSize(columns: 4, rows: 2), HomeSize(columns: 3, rows: 3), HomeGrid.maximum] {
            #expect(ScreenshotsTileFit(nil, tabGrid: grid).showsFileSize, "\(grid)")
        }
        #expect(ScreenshotsTileFit(nil).showsFileSize && ScreenshotsTileFit(.full).showsFileSize && !ScreenshotsTileFit(.large).showsFileSize)
    }

    @Test func compactFit() throws {
        #expect(ScreenshotsCompactFit(nil) == nil && ScreenshotsCompactFit(.large) == nil && ScreenshotsCompactFit(.full) == nil)
        let small = try #require(ScreenshotsCompactFit(.small)), tall = try #require(ScreenshotsCompactFit(.tall))
        let wide = try #require(ScreenshotsCompactFit(.wide))
        let items = Array(1...7)
        #expect(small.split(items) == [[1]] && tall.split(items) == [[1, 2, 3]] && wide.split(items) == [[1], [2]])
        #expect(tall.split([1, 2]) == [[1, 2]] && wide.split([1]) == [[1]] && small.split([Int]()) == [])
        // Taller and wider: more whole rows down, a column of them per cell across.
        let tower = try #require(ScreenshotsCompactFit(.tower)), strip = try #require(ScreenshotsCompactFit(HomeSize(columns: 4, rows: 1)))
        #expect(tower.rows == 5 && tower.columns == 1 && strip.rows == 1 && strip.columns == 4)
        #expect(ScreenshotsCompactFit(HomeSize(columns: 2, rows: 3)) == nil)

        let shot = Screenshot(url: URL(fileURLWithPath: "/tmp/a.png"), createdAt: Date(), pixelSize: PixelSize(width: 1640, height: 1080), bytes: 412_000)
        #expect(ScreenshotsCompactFit.title(shot) == "1640 × 1080" && ScreenshotsCompactFit.detail(shot, age: 420) == "412 KB · 7m")
        let bare = Screenshot(url: URL(fileURLWithPath: "/tmp/b.png"), createdAt: Date())
        #expect(ScreenshotsCompactFit.title(bare) == "Screenshot" && ScreenshotsCompactFit.detail(bare, age: 0) == "now")
    }

    /// One state for the tab and every widget: nothing while starting, a prompt while empty (the denied one with
    /// the only button), the screenshots otherwise, with a line while some previews cannot be read.
    @Test func states() {
        typealias State = ScreenshotsState
        #expect(State(status: .off, isEmpty: true, folderAccess: nil, needsAccess: false) == .starting)
        #expect(State(status: .off, isEmpty: true, folderAccess: .denied, needsAccess: false) == .starting)
        #expect(State(status: .watching, isEmpty: true, folderAccess: .denied, needsAccess: false) == .prompt(.denied))
        for access in [FolderAccess?.none, .granted, .unknown] {
            #expect(State(status: .watching, isEmpty: true, folderAccess: access, needsAccess: false) == .prompt(.empty))
        }
        #expect(State(status: .watching, isEmpty: false, folderAccess: .denied, needsAccess: false) == .shots(previews: nil))
        #expect(State(status: .watching, isEmpty: false, folderAccess: nil, needsAccess: true) == .shots(previews: .previews))
        #expect(ScreenshotsPrompt.denied.action == .openSystemSettings && ScreenshotsPrompt.empty.action == nil)
        #expect(ScreenshotsPrompt.previews.action == .openSystemSettings)
    }
}
