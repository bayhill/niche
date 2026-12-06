@testable import ConvertModule
import Foundation
import NotchCore
import NotchCoreTesting
import Testing

/// The sizes Convert offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil)) func sizes() throws {
        let module = ConvertModule.sample()
        #expect(module.homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
        let url = try ViewSnapshot.writeSizes(module: module, to: Self.dir.appending(path: "home-sizes-convert.png"))
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }
}
