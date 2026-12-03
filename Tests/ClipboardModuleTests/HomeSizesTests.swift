@testable import ClipboardModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Clipboard offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func sizes() throws {
        let module = ClipboardModule.sample()
        #expect(module.homeSizes == [.full, .large, .tall, .wide, .small])
        #expect(module.homeSizes.contains { $0.area <= 2 })
        let url = try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "home-sizes-clipboard.png")) {
            AnyView(ClipboardPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    /// Each compact layout at 2×: the sample's clips, history turned off, and every notice in the smallest box.
    @Test func compactLayouts() throws {
        let sample = ClipboardModule.sample()
        let off = ClipboardModule(pasteboard: InMemoryPasteboard(), openPrivacySettings: {})
        for size in [HomeSize.small, .tall, .wide] {
            let fit = try #require(ClipboardCompactFit(size))
            for (name, module) in [("sample", sample), ("off", off)] {
                try ViewSnapshot.write(
                    ClipboardCompactCard(module: module, fit: fit), size: PanelLayout.boxSize(for: size),
                    to: Self.dir.appending(path: "clipboard-compact-\(size.description)-\(name).png")
                )
            }
        }
        for (name, status, isEmpty) in [("paused", ClipboardStatus.paused, false), ("denied", .denied, false), ("empty", .monitoring, true)] {
            let notice = try #require(ClipboardCompactNotice(status: status, isEmpty: isEmpty))
            let card = GlassCard(spacing: Tokens.Spacing.xs) {
                SectionHeader("Clipboard", symbol: "doc.on.clipboard")
                ClipboardNoticeLine(notice: notice) { _ in }
            }
            try ViewSnapshot.write(card, size: PanelLayout.boxSize(for: .small), to: Self.dir.appending(path: "clipboard-compact-1×1-\(name).png"))
        }
    }

    @Test func compactFit() throws {
        #expect(ClipboardCompactFit(nil) == nil && ClipboardCompactFit(.large) == nil && ClipboardCompactFit(.full) == nil)
        let small = try #require(ClipboardCompactFit(.small)), tall = try #require(ClipboardCompactFit(.tall))
        let wide = try #require(ClipboardCompactFit(.wide))
        #expect(small.count == 1 && tall.count == 3 && wide.count == 2)
        let items = Array(1...7)
        #expect(small.split(items) == [[1]] && tall.split(items) == [[1, 2, 3]] && wide.split(items) == [[1], [2]])
        #expect(tall.split([1, 2]) == [[1, 2]] && wide.split([1]) == [[1]] && small.split([Int]()) == [])

        let now = Date()
        let link = ClipboardEntry(content: .text("https://www.apple.com/mac/"), copiedAt: now, sourceApp: "Safari")
        #expect(ClipboardCompactFit.title(link) == "apple.com/mac" && ClipboardCompactFit.detail(link, age: 300) == "Safari · 5m")
        let colour = ClipboardEntry(content: .text("rgb(64, 158, 255)"), copiedAt: now)
        #expect(ClipboardCompactFit.title(colour) == "#409EFF" && ClipboardCompactFit.detail(colour, age: 0) == "now")
    }

    @Test func compactNotices() {
        #expect(ClipboardCompactNotice(status: .monitoring, isEmpty: false) == nil)
        #expect(ClipboardCompactNotice(status: .monitoring, isEmpty: true)?.action == nil)
        #expect(ClipboardCompactNotice(status: .off, isEmpty: true)?.actionTitle == "Turn on")
        #expect(ClipboardCompactNotice(status: .paused, isEmpty: false)?.actionTitle == "Resume")
        #expect(ClipboardCompactNotice(status: .denied, isEmpty: true)?.action == .openSettings)
    }
}
