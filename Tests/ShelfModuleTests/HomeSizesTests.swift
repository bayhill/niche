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
        #expect(module.homeSizes == [.full, .large])
        let url = try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "home-sizes-shelf.png")) {
            AnyView(ShelfPage(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }
}
