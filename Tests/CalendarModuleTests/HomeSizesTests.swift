@testable import CalendarModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Calendar offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil)) func sizes() throws {
        let module = CalendarModule.sample()
        #expect(module.homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
        // The page without its scroll views, which draw nothing off-screen.
        let url = try ViewSnapshot.writeSizes(allowed: module.homeSizes, to: Self.dir.appending(path: "home-sizes-calendar.png")) {
            AnyView(CalendarPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }
}
