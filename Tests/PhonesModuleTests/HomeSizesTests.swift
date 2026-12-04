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

    /// Each size offered gets its own layout: the page on the tab and at 3×2, the card's three shapes below it.
    @Test func eachSizeGetsItsLayout() {
        #expect(HomeFit.phones(nil) == .page && HomeFit.phones(.full) == .page)
        #expect(HomeFit.phones(.large) == .large && HomeFit.phones(.tall) == .column && HomeFit.phones(.wide) == .strip)
        #expect(PhonesModule.sample().homeSizes.allSatisfy { HomeFit.phones($0) != .small })
    }
}
