@testable import ScreenshotsModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Screenshots offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func sizes() throws {
        let module = ScreenshotsModule.sample()
        #expect(module.homeSizes == [.full, .large, .tall, .wide, .small])
        #expect(module.homeSizes.contains { $0.area <= 2 })
        let url = try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "home-sizes-screenshots.png")) {
            AnyView(ScreenshotsPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    /// Each compact layout at 2×: the sample's screenshots, the dormant module, and every notice in the smallest box.
    @Test func compactLayouts() throws {
        let sample = ScreenshotsModule.sample()
        let off = ScreenshotsModule(source: NoScreenshotSource(), openPrivacySettings: {})
        for size in [HomeSize.small, .tall, .wide] {
            let fit = try #require(ScreenshotsCompactFit(size))
            for (name, module) in [("sample", sample), ("off", off)] {
                try ViewSnapshot.write(
                    ScreenshotsCompactCard(module: module, fit: fit), size: PanelLayout.boxSize(for: size),
                    to: Self.dir.appending(path: "screenshots-compact-\(size.description)-\(name).png")
                )
            }
        }
        for (name, access) in [("denied", FolderAccess.denied), ("empty", .granted)] {
            let notice = try #require(ScreenshotsCompactNotice(status: .watching, isEmpty: true, folderAccess: access))
            let card = GlassCard(spacing: Tokens.Spacing.xs) {
                SectionHeader("Screenshots", symbol: "camera.viewfinder")
                ScreenshotsNoticeLine(notice: notice) { _ in }
            }
            try ViewSnapshot.write(card, size: PanelLayout.boxSize(for: .small), to: Self.dir.appending(path: "screenshots-compact-1×1-\(name).png"))
        }
    }

    @Test func compactFit() throws {
        #expect(ScreenshotsCompactFit(nil) == nil && ScreenshotsCompactFit(.large) == nil && ScreenshotsCompactFit(.full) == nil)
        let small = try #require(ScreenshotsCompactFit(.small)), tall = try #require(ScreenshotsCompactFit(.tall))
        let wide = try #require(ScreenshotsCompactFit(.wide))
        #expect(small.count == 1 && tall.count == 3 && wide.count == 2)
        let items = Array(1...7)
        #expect(small.split(items) == [[1]] && tall.split(items) == [[1, 2, 3]] && wide.split(items) == [[1], [2]])
        #expect(tall.split([1, 2]) == [[1, 2]] && wide.split([1]) == [[1]] && small.split([Int]()) == [])

        let shot = Screenshot(url: URL(fileURLWithPath: "/tmp/a.png"), createdAt: Date(), pixelSize: PixelSize(width: 1640, height: 1080), bytes: 412_000)
        #expect(ScreenshotsCompactFit.title(shot) == "1640 × 1080" && ScreenshotsCompactFit.detail(shot, age: 420) == "412 KB · 7m")
        let bare = Screenshot(url: URL(fileURLWithPath: "/tmp/b.png"), createdAt: Date())
        #expect(ScreenshotsCompactFit.title(bare) == "Screenshot" && ScreenshotsCompactFit.detail(bare, age: 0) == "now")
    }

    @Test func compactNotices() {
        #expect(ScreenshotsCompactNotice(status: .watching, isEmpty: false, folderAccess: .denied) == nil)
        #expect(ScreenshotsCompactNotice(status: .off, isEmpty: true, folderAccess: nil)?.actionTitle == "Show screenshots")
        #expect(ScreenshotsCompactNotice(status: .watching, isEmpty: true, folderAccess: .denied)?.action == .openSettings)
        #expect(ScreenshotsCompactNotice(status: .watching, isEmpty: true, folderAccess: .granted)?.action == nil)
    }
}
