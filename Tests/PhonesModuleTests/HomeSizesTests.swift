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

    @Test func sizes() throws {
        let module = PhonesModule.sample()
        #expect(module.homeSizes.contains { $0.area <= 2 }, "every module fits beside others on Home")
        let url = try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "home-sizes-phones.png")) {
            AnyView(PhonesPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    /// No size offered gets the 1×1 layout, which the card does not have.
    @Test func noSizeIsOneCell() {
        #expect(PhonesModule.sample().homeSizes.allSatisfy { HomeFit($0, fullIsPage: true) != .small })
    }
}
