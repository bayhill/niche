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
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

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

    @Test func compactFit() throws {
        #expect(ShelfCompactFit(nil) == nil && ShelfCompactFit(.large) == nil && ShelfCompactFit(.full) == nil)
        let small = try #require(ShelfCompactFit(.small)), tall = try #require(ShelfCompactFit(.tall))
        let wide = try #require(ShelfCompactFit(.wide))
        #expect(small.count == 1 && tall.count == 3 && wide.count == 2)
        let items = Array(1...7)
        #expect(small.split(items) == [[1]])
        #expect(tall.split(items) == [[1, 2, 3]])
        #expect(wide.split(items) == [[1], [2]])
        #expect(tall.split([1, 2]) == [[1, 2]] && wide.split([1]) == [[1]] && small.split([Int]()) == [])
        #expect(ShelfCompactFit.detail(size: 264_000, kind: "Image", age: 10) == "264 KB · now")
        #expect(ShelfCompactFit.detail(size: nil, kind: "Folder", age: 3 * 3600) == "Folder · 3h")
    }
}
