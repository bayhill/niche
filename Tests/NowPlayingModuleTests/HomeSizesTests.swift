@testable import NowPlayingModule
import AppKit
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes NowPlaying offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func sizes() throws {
        let module = NowPlayingModule.sample()
        #expect(module.homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
        let url = try ViewSnapshot.writeSizes(module: module, to: Self.dir.appending(path: "home-sizes-nowPlaying.png"))
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    @Test func startingHomeKeepsTheCard() {
        #expect(NowPlayingModule.sample().homeSizes.allows(.tall))
    }

    @Test func layoutForEachSize() {
        #expect(NowPlayingLayout(nil) == .page)
        #expect(NowPlayingLayout(.small) == .small)
        #expect(NowPlayingLayout(.wide) == .strip)
        #expect(NowPlayingLayout(.banner) == .strip)
        #expect(NowPlayingLayout(.tall) == .card)
        #expect(NowPlayingLayout(.tower) == .card)
        // 2×2 and 3×2 are as tall as the page, so they draw it rather than stretch the 64 pt card.
        #expect(NowPlayingLayout(.large) == .page)
        #expect(NowPlayingLayout(.full) == .page)
    }

    /// The fixed layouts (one row, and the card with its 12 pt position bar), playing, not playing and prompting, need no more height
    /// than their box gives. The page is left out: its title picks one line or two by `ViewThatFits`, which an
    /// unbounded measurement always answers with two.
    @Test func fixedLayoutsFitTheirBox() {
        var noPosition = SampleProvider.track
        noPosition.elapsed = nil
        let connect = NowPlayingModule(adapter: nil, adapterSelfTest: { .failed }, fallback: FakeProvider(.appleScript))
        connect.select(adapterPassed: false)
        let deniedFallback = FakeProvider(.appleScript)
        let denied = NowPlayingModule(adapter: nil, adapterSelfTest: { .failed }, fallback: deniedFallback)
        denied.connect()
        deniedFallback.onFailure?(.notAuthorized(bundleID: "com.spotify.client"))
        let modules = [NowPlayingModule.sample(), .sample(noPosition), .sample(SampleProvider.longTrack), .sample(nil), connect, denied]
        for module in modules {
            for size in module.homeSizes.spans(upTo: HomeGrid.maximum) where NowPlayingLayout(size) != .page {
                let box = PanelLayout.boxSize(for: size)
                let view = module.panelView().environment(\.homeBoxSize, size).frame(width: box.width)
                let needed = NSHostingView(rootView: view).fittingSize.height
                #expect(needed <= box.height, "\(size): needs \(needed) of \(box.height), \(NowPlayingShown(module).content)")
            }
        }
    }
}
