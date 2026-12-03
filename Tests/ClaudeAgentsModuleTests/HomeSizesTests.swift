@testable import ClaudeAgentsModule
import Foundation
import NotchCore
import NotchCoreTesting
import Testing

/// The sizes ClaudeAgents offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func sizes() throws {
        let module = ClaudeAgentsModule.sample()
        #expect(module.homeSizes == [.small, .tall, .wide, .large])
        let url = try ViewSnapshot.writeSizes(module: module, to: Self.dir.appending(path: "home-sizes-claudeAgents.png"))
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }
}
