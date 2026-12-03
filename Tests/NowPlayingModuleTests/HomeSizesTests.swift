@testable import NowPlayingModule
import Foundation
import NotchCore
import NotchCoreTesting
import Testing

/// The sizes NowPlaying offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func sizes() throws {
        let module = NowPlayingModule.sample()
        #expect(module.homeSizes == [.tall, .large, .full])
        #expect(module.homeSizes.contains { $0.area <= 2 }, "every module fits beside others on Home")
        let url = try ViewSnapshot.writeSizes(module: module, to: Self.dir.appending(path: "home-sizes-nowPlaying.png"))
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    @Test func pageOnItsOwnTabCardOnHome() {
        #expect(NowPlayingLayout(nil) == .page)
        for size in HomeSize.all { #expect(NowPlayingLayout(size) == .card, "\(size)") }
    }
}
