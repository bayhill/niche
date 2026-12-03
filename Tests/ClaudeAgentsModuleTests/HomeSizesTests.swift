@testable import ClaudeAgentsModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes ClaudeAgents offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func sizes() throws {
        let module = ClaudeAgentsModule.sample()
        #expect(module.homeSizes == [.small, .tall, .wide, .large])
        #expect(module.homeSizes.contains { $0.area <= 2 }, "every module fits beside others on Home")
        // The page without its scroll view, which draws nothing off-screen.
        let url = try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "home-sizes-claudeAgents.png")) {
            AnyView(ClaudePanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }
}
