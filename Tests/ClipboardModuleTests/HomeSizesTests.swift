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
    /// $TMPDIR as the run was given it: Foundation's `temporaryDirectory` ignores it, and runs side by side must not
    /// overwrite each other's sheets.
    static let dir = (ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory).appending(path: "niche-snapshots", directoryHint: .isDirectory)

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

    /// One sheet per state, every size and the page: off, paused, access denied, empty, one text, one image, one colour,
    /// one long line, the sample's seven. Started with a context that offers a converter, so image cards show their
    /// convert button. Then the 2×2 and 1×2 boxes again at 2×.
    /// Drawn only with `NICHE_SNAPSHOT_STATES=1`: the sheets hold the main actor long enough, run beside the whole
    /// suite, to trip its wall-clock tests.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NICHE_SNAPSHOT_STATES"] != nil))
    func states() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let (samples, thumbnails) = ClipboardSamples.make(now: Date())
        func only(_ match: (ClipboardEntry) -> Bool) -> ClipboardModule {
            ClipboardModule(fixture: samples.filter(match).prefix(1).map { $0 }, thumbnails: thumbnails)
        }
        let long = ClipboardEntry(
            content: .text("Run the migration on staging first, then check the row counts match production before switching traffic at 18:00"),
            copiedAt: Date().addingTimeInterval(-40), sourceApp: "Slack"
        )

        let off = ClipboardModule(pasteboard: InMemoryPasteboard(), openPrivacySettings: {})
        let paused = ClipboardModule(pasteboard: InMemoryPasteboard(access: .ask), openPrivacySettings: {})
        env.settings.set(ClipboardModule.enabledKey, true)
        await paused.start(env.context(for: .clipboard, mayPrompt: false))
        let denied = ClipboardModule(pasteboard: InMemoryPasteboard(access: .denied), openPrivacySettings: {})
        await denied.start(env.context(for: .clipboard))
        denied.turnOn()
        #expect(off.status == .off && paused.status == .paused && denied.status == .denied)

        let states: [(String, ClipboardModule)] = [
            ("off", off), ("paused", paused), ("denied", denied),
            ("empty", ClipboardModule(fixture: [], thumbnails: [:])),
            ("text", only { if case .text = $0.kind { true } else { false } }),
            ("image", only(\.isImage)),
            ("colour", only { if case .colour = $0.kind { true } else { false } }),
            ("long-line", ClipboardModule(fixture: [long], thumbnails: [:])),
            ("many", ClipboardModule(fixture: samples, thumbnails: thumbnails)),
        ]
        for (name, module) in states {
            // Fixtures only: starting the off module would turn it on, as the setting now says.
            if module.status == .monitoring { await module.start(env.context(for: .clipboard)) }
            try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "clipboard-state-\(name).png")) {
                AnyView(ClipboardPanel(module: module, scrolls: false))
            }
            for size in [HomeSize.large, .tall] {
                try ViewSnapshot.write(
                    ClipboardPanel(module: module, scrolls: false).environment(\.homeBoxSize, size), size: PanelLayout.boxSize(for: size),
                    to: Self.dir.appending(path: "clipboard-state-\(name)-\(size.description).png")
                )
            }
            module.stop()
        }
    }

    /// Whole cards only: four on the page and at 3×2, three at 2×2, each at least the minimum and none past the edge.
    @Test func cardFit() {
        for size in [HomeSize?.none, .full, .large] {
            let fit = ClipboardCardFit(size)
            let width = size.map { PanelLayout.boxSize(for: $0).width } ?? PanelLayout.pageSize.width
            #expect(fit.width >= ClipboardCardFit.minimumWidth)
            #expect(CGFloat(fit.count) * fit.width + CGFloat(fit.count - 1) * Tokens.Spacing.s + 2 * ClipboardCardFit.margin <= width)
        }
        #expect(ClipboardCardFit(nil).count == 4 && ClipboardCardFit(.full).count == 4 && ClipboardCardFit(.large).count == 3)
    }

    @Test func linksWrapBetweenTheirParts() {
        #expect(ClipCardText.wrappable("apple.com/mac") == "apple.\u{200B}com/\u{200B}mac")
        #expect(ClipCardText.wrappable("plain") == "plain")
    }

    @Test func compactFit() throws {
        #expect(ClipboardCompactFit(nil) == nil && ClipboardCompactFit(.large) == nil && ClipboardCompactFit(.full) == nil)
        let small = try #require(ClipboardCompactFit(.small)), tall = try #require(ClipboardCompactFit(.tall))
        let wide = try #require(ClipboardCompactFit(.wide))
        #expect(small.count == 1 && tall.count == 3 && wide.count == 2)
        #expect(small.rowSpacing == 0 && wide.rowSpacing == 0 && tall.rowSpacing == Tokens.Spacing.s)
        let items = Array(1...7)
        #expect(small.split(items) == [[1]] && tall.split(items) == [[1, 2, 3]] && wide.split(items) == [[1], [2]])
        #expect(tall.split([1, 2]) == [[1, 2]] && wide.split([1]) == [[1]] && small.split([Int]()) == [])

        let now = Date()
        let link = ClipboardEntry(content: .text("https://www.apple.com/mac/"), copiedAt: now, sourceApp: "Safari")
        #expect(ClipboardCompactFit.title(link) == "apple.com/mac" && ClipboardCompactFit.detail(link, age: 300) == "Safari · 5m")
        let colour = ClipboardEntry(content: .text("rgb(64, 158, 255)"), copiedAt: now)
        #expect(ClipboardCompactFit.title(colour) == "#409EFF" && ClipboardCompactFit.detail(colour, age: 0) == "now")
    }

    /// A tall box says what the page says under the notice's title.
    @Test func noticeMessages() {
        #expect(ClipboardCompactNotice(status: .off, isEmpty: true)?.message == "Recent text and images stay in memory only. Passwords are skipped.")
        #expect(ClipboardCompactNotice(status: .paused, isEmpty: true)?.message == ClipboardCopy.pausedMessage)
        #expect(ClipboardCompactNotice(status: .denied, isEmpty: true)?.message == "Privacy & Security lists Niche under pasting from other apps.")
        #expect(ClipboardCompactNotice(status: .monitoring, isEmpty: true)?.message == "Recent copies collect here.")
    }

    @Test func compactNotices() {
        #expect(ClipboardCompactNotice(status: .monitoring, isEmpty: false) == nil)
        #expect(ClipboardCompactNotice(status: .monitoring, isEmpty: true)?.action == nil)
        #expect(ClipboardCompactNotice(status: .off, isEmpty: true)?.actionTitle == "Turn on")
        #expect(ClipboardCompactNotice(status: .paused, isEmpty: false)?.actionTitle == "Resume")
        #expect(ClipboardCompactNotice(status: .denied, isEmpty: true)?.action == .openSettings)
    }
}
