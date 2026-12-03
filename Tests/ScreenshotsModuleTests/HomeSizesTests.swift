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
    /// $TMPDIR as the run was given it: Foundation's `temporaryDirectory` ignores it, and runs side by side must not
    /// overwrite each other's sheets.
    static let dir = (ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory).appending(path: "niche-snapshots", directoryHint: .isDirectory)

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

    /// One sheet per state, every size and the page: off, folder access denied, unreadable previews, empty, one, the
    /// sample's five. Started with a context that offers converting and shelving, so tiles show all four actions.
    /// Then the 2×2 and 1×2 boxes again at 2×.
    /// Drawn only with `NICHE_SNAPSHOT_STATES=1`: the sheets hold the main actor long enough, run beside the whole
    /// suite, to trip its wall-clock tests.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NICHE_SNAPSHOT_STATES"] != nil))
    func states() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let off = try Rig(); defer { off.cleanUp() }
        await off.start()

        let empty = try Rig(enabled: true); defer { empty.cleanUp() }
        await empty.start()
        empty.source.send([], initial: true)

        let denied = try Rig(); defer { denied.cleanUp() }
        denied.source.access = .denied
        await denied.start()
        denied.module.enable()
        try await eventually { denied.source.isRunning }
        denied.source.send([], initial: true)

        let locked = try Rig(enabled: true); defer { locked.cleanUp() }
        await locked.start()
        let lockedShots = [locked.shot("a", minutesAgo: 1), locked.shot("b", minutesAgo: 14), locked.shot("c", minutesAgo: 50)]
        for shot in lockedShots { await locked.thumbnails.set(.unreadable, for: shot.url) }
        locked.source.send(lockedShots, initial: true)
        for shot in lockedShots { await locked.module.loadThumbnail(for: shot) }
        #expect(locked.module.needsAccess && denied.module.folderAccess == .denied && off.module.status == .off)

        let now = Date()
        let (samples, thumbnails) = ScreenshotSamples.make(now: now)
        let one = ScreenshotsModule(fixture: [samples[0]], thumbnails: thumbnails, now: now)
        let many = ScreenshotsModule(fixture: samples, thumbnails: thumbnails, now: now)
        for module in [one, many] { await module.start(env.context(for: .screenshots)) }
        defer { one.stop(); many.stop() }
        #expect(many.canConvert && many.canShelve)

        let states: [(String, ScreenshotsModule)] = [
            ("off", off.module), ("denied", denied.module), ("unreadable", locked.module), ("empty", empty.module),
            ("one", one), ("many", many),
        ]
        for (name, module) in states {
            try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "screenshots-state-\(name).png")) {
                AnyView(ScreenshotsPanel(module: module, scrolls: false))
            }
            for size in [HomeSize.large, .tall] {
                try ViewSnapshot.write(
                    ScreenshotsPanel(module: module, scrolls: false).environment(\.homeBoxSize, size), size: PanelLayout.boxSize(for: size),
                    to: Self.dir.appending(path: "screenshots-state-\(name)-\(size.description).png")
                )
            }
        }
    }

    /// Whole tiles only: four on the page and at 3×2, three at 2×2, each at least the minimum and none past the edge.
    @Test func tileFit() {
        for size in [HomeSize?.none, .full, .large] {
            let fit = ScreenshotsTileFit(size)
            let width = size.map { PanelLayout.boxSize(for: $0).width } ?? PanelLayout.pageSize.width
            #expect(fit.width >= ScreenshotsTileFit.minimumWidth)
            #expect(CGFloat(fit.count) * fit.width + CGFloat(fit.count - 1) * Tokens.Spacing.s + 2 * ScreenshotsTileFit.margin <= width)
        }
        #expect(ScreenshotsTileFit(nil).count == 4 && ScreenshotsTileFit(.full).count == 4 && ScreenshotsTileFit(.large).count == 3)
        #expect(ScreenshotsTileFit(nil).showsFileSize && ScreenshotsTileFit(.full).showsFileSize && !ScreenshotsTileFit(.large).showsFileSize)
    }

    /// The page's lines, and what a tall box says under a notice's title.
    @Test func copy() {
        #expect(ScreenshotsCompactNotice(status: .off, isEmpty: true, folderAccess: nil)?.message == "macOS may ask for access to the folder they are saved in.")
        #expect(ScreenshotsCompactNotice(status: .watching, isEmpty: true, folderAccess: .denied)?.message == "Privacy & Security › Files and Folders lists Niche.")
        #expect(ScreenshotsCompactNotice(status: .watching, isEmpty: true, folderAccess: .granted)?.message == "Screenshots from the last 24 hours collect here.")
        #expect(ScreenshotsCopy.previewsCaption == "Allow folder access to show previews")
        #expect(ScreenshotsCopy.offTitle == "Recent screenshots, ready to drag out, convert or shelve")
    }

    @Test func compactFit() throws {
        #expect(ScreenshotsCompactFit(nil) == nil && ScreenshotsCompactFit(.large) == nil && ScreenshotsCompactFit(.full) == nil)
        let small = try #require(ScreenshotsCompactFit(.small)), tall = try #require(ScreenshotsCompactFit(.tall))
        let wide = try #require(ScreenshotsCompactFit(.wide))
        #expect(small.count == 1 && tall.count == 3 && wide.count == 2)
        #expect(small.rowSpacing == 0 && wide.rowSpacing == 0 && tall.rowSpacing == Tokens.Spacing.s)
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
