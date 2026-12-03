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

    @Test func sizes() throws {
        let module = ShelfModule.sample()
        #expect(module.homeSizes == [.full, .large, .tall, .wide, .small])
        #expect(module.homeSizes.contains { $0.area <= 2 })
        let url = try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "home-sizes-shelf.png")) {
            AnyView(ShelfPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    /// Each compact layout at 2×, with the sample's items and with none.
    @Test func compactLayouts() throws {
        let full = ShelfModule.sample()
        let empty = ShelfModule(thumbnails: NoThumbnails())
        for size in [HomeSize.small, .tall, .wide] {
            let fit = try #require(ShelfCompactFit(size))
            for (name, module) in [("sample", full), ("empty", empty)] {
                try ViewSnapshot.write(
                    ShelfCompactCard(module: module, fit: fit), size: PanelLayout.boxSize(for: size),
                    to: Self.dir.appending(path: "shelf-compact-\(size.description)-\(name).png")
                )
            }
        }
    }

    /// One sheet per state, every size and the page: nothing, one file, a folder, the sample's seven, a 40-character
    /// name. Then the 2×2 and 1×2 boxes again at 2×.
    /// Drawn only with `NICHE_SNAPSHOT_STATES=1`: the sheets hold the main actor long enough, run beside the whole
    /// suite, to trip its wall-clock tests.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NICHE_SNAPSHOT_STATES"] != nil))
    func states() async throws {
        let (samples, thumbnails) = ShelfSamples.make()
        let now = Date()
        let folder = ShelfItem(path: "/Users/Shared/Niche Samples/Client assets", origin: .dropped, addedAt: now.addingTimeInterval(-300))
        let long = ShelfItem(
            path: "/Users/Shared/Niche Samples/Brand guidelines 2026 – approved v12.pdf", origin: .dropped,
            addedAt: now.addingTimeInterval(-90), size: 12_400_000
        )
        let states: [(String, ShelfModule)] = [
            ("empty", ShelfModule(thumbnails: NoThumbnails())),
            ("one", ShelfModule(fixtureItems: [samples[0]], thumbnails: thumbnails)),
            ("folder", ShelfModule(fixtureItems: [folder], thumbnails: [:])),
            ("many", ShelfModule(fixtureItems: samples, thumbnails: thumbnails)),
            ("long-name", ShelfModule(fixtureItems: [long] + samples.prefix(3), thumbnails: thumbnails)),
        ]
        for (name, module) in states {
            try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "shelf-state-\(name).png")) {
                AnyView(ShelfPanel(module: module, scrolls: false))
            }
            for size in [HomeSize.large, .tall] {
                try ViewSnapshot.write(
                    ShelfPanel(module: module, scrolls: false).environment(\.homeBoxSize, size), size: PanelLayout.boxSize(for: size),
                    to: Self.dir.appending(path: "shelf-state-\(name)-\(size.description).png")
                )
            }
        }
    }

    /// Whole cards only: four on the page and at 3×2, three at 2×2, each at least the minimum and none past the edge.
    @Test func cardFit() {
        for size in [HomeSize?.none, .full, .large] {
            let fit = ShelfCardFit(size)
            let width = size.map { PanelLayout.boxSize(for: $0).width } ?? PanelLayout.pageSize.width
            #expect(fit.width >= ShelfCardFit.minimumWidth)
            #expect(CGFloat(fit.count) * fit.width + CGFloat(fit.count - 1) * Tokens.Spacing.s + 2 * ShelfCardFit.margin <= width)
        }
        #expect(ShelfCardFit(nil).count == 4 && ShelfCardFit(.full).count == 4 && ShelfCardFit(.large).count == 3)
        #expect(ShelfCardFit(width: 100).count == 1)
    }

    @Test func emptyCopy() {
        #expect(ShelfCopy.emptyTitle == "Drop files on the notch")
        #expect(ShelfCopy.emptyMessage == "Hold ⌥ to shelve images instead of converting them.")
    }

    @Test func compactFit() throws {
        #expect(ShelfCompactFit(nil) == nil && ShelfCompactFit(.large) == nil && ShelfCompactFit(.full) == nil)
        let small = try #require(ShelfCompactFit(.small)), tall = try #require(ShelfCompactFit(.tall))
        let wide = try #require(ShelfCompactFit(.wide))
        #expect(small.count == 1 && tall.count == 3 && wide.count == 2)
        #expect(small.rowSpacing == 0 && wide.rowSpacing == 0 && tall.rowSpacing == Tokens.Spacing.s)
        let items = Array(1...7)
        #expect(small.split(items) == [[1]])
        #expect(tall.split(items) == [[1, 2, 3]])
        #expect(wide.split(items) == [[1], [2]])
        #expect(tall.split([1, 2]) == [[1, 2]] && wide.split([1]) == [[1]] && small.split([Int]()) == [])
        #expect(ShelfCompactFit.detail(size: 264_000, kind: "Image", age: 10) == "264 KB · now")
        #expect(ShelfCompactFit.detail(size: nil, kind: "Folder", age: 3 * 3600) == "Folder · 3h")
    }
}
