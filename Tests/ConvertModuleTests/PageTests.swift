@testable import ConvertModule
import Foundation
import NotchCore
import NotchCoreTesting
import Testing

/// The page on Convert's own tab: when it is chosen, which rows it lists, and its look in
/// $TMPDIR/niche-snapshots (`convert-page-*.png`).
@MainActor
@Suite struct PageTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func pageOnItsOwnTabCardOnHome() {
        #expect(ConvertLayout(nil) == .page)
        for size in HomeSize.all { #expect(ConvertLayout(size) == .card, "\(size)") }
    }

    private static func row(_ name: String, batch: Int, _ state: ConvertRow.State = .failed("x")) -> ConvertRow {
        ConvertRow(batch: batch, name: name, state: state)
    }

    @Test func windowShowsEverythingThatFits() {
        let rows = [Self.row("a", batch: 2), Self.row("b", batch: 1)]
        #expect(ConvertRowWindow.rows(rows, limit: 4).map(\.name) == ["a", "b"])
        #expect(ConvertRowWindow.rows(rows, limit: 0).isEmpty)
        #expect(ConvertRowWindow.rows([], limit: 4).isEmpty)
    }

    @Test func windowAtRestShowsTheEndOfTheNewestBatch() {
        let rows = ["n1", "n2", "n3", "n4", "n5"].map { Self.row($0, batch: 2) } + [Self.row("o1", batch: 1)]
        #expect(ConvertRowWindow.rows(rows, limit: 4).map(\.name) == ["n2", "n3", "n4", "n5"])
        let short = [Self.row("n1", batch: 2)] + ["o1", "o2", "o3"].map { Self.row($0, batch: 1) }
        #expect(ConvertRowWindow.rows(short, limit: 3).map(\.name) == ["n1", "o1", "o2"])
        #expect(ConvertRowWindow.rows(short, limit: 4).map(\.name) == ["n1", "o1", "o2", "o3"])
    }

    @Test func windowFollowsTheWork() {
        let rows = [
            Self.row("d1", batch: 1), Self.row("d2", batch: 1), Self.row("d3", batch: 1),
            Self.row("c", batch: 1, .converting(0.5)), Self.row("w1", batch: 1, .waiting), Self.row("w2", batch: 1, .waiting),
        ]
        #expect(ConvertRowWindow.rows(rows, limit: 4).map(\.name) == ["d3", "c", "w1", "w2"])
        #expect(ConvertRowWindow.rows(rows, limit: 3).map(\.name) == ["d3", "c", "w1"])
    }

    @Test func headerNamesTheNewestBatchsFailures() {
        #expect(ConvertFailures(rows: []) == nil)
        let ok = Self.row("ok.png", batch: 2, .waiting)
        #expect(ConvertFailures(rows: [ok, Self.row("old.png", batch: 1, .failed("Not an image"))]) == nil)
        let failures = ConvertFailures(rows: [
            Self.row("a.png", batch: 2, .failed("Not an image")), ok, Self.row("b.heic", batch: 2, .failed("Damaged")),
            Self.row("old.png", batch: 1, .failed("Not an image")),
        ])
        #expect(failures?.title == "2 failed")
        #expect(failures?.help == "a.png: Not an image\nb.heic: Damaged")
        #expect(ConvertFailures(rows: [Self.row("a.png", batch: 1, .failed("x"))])?.title == "1 failed")
    }

    @Test func pages() throws {
        func write(_ module: ConvertModule, _ name: String) throws {
            let url = try ViewSnapshot.write(
                module.panelView().environment(\.homeBoxSize, nil), size: PanelLayout.pageSize,
                to: Self.dir.appending(path: "convert-page-\(name).png")
            )
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
        try write(.sample(.empty), "empty")
        try write(.sample(.converting), "converting")
        try write(.sample(.done), "done")
        let history = ConvertModule.sample(.done)
        let older = ["a-very-long-file-name-from-the-design-review-final-v2.png", "logo.png", "map.heic", "night.jpeg"]
            .map { ConvertRow(batch: 1, name: $0, state: .done(output: URL(fileURLWithPath: "/Sample/x.webp"), inputBytes: 900_000, outputBytes: 210_000)) }
        let newest = ConvertRow(batch: 2, name: "broken.png", state: .failed("Not an image"))
        history.load(rows: [newest] + older + history.rows.prefix(2), batch: nil)
        try write(history, "history")
        // Several files in flight with long names, one of them failed mid-batch with a long reason.
        let busy = ConvertModule.sample(.empty)
        let done = ConvertRow.State.done(output: URL(fileURLWithPath: "/Sample/x.webp"), inputBytes: 4_200_000, outputBytes: 610_000)
        let inFlight: [ConvertRow] = [
            ConvertRow(batch: 1, name: "product-shot-kitchen-island-oak-finish-front.png", state: done),
            ConvertRow(batch: 1, name: "IMG_20251203_142233_HDR_portrait_mode.heic",
                       state: .failed("The file is damaged or is not in a format that can be read")),
            ConvertRow(batch: 1, name: "landing-page-hero-background-desktop@2x.png", state: done),
            ConvertRow(batch: 1, name: "team-photo-stockholm-office-winter-2025.jpeg", state: .converting(0.4)),
            ConvertRow(batch: 1, name: "newsletter-header-december-campaign-final.png", state: .waiting),
            ConvertRow(batch: 1, name: "screenshot-settings-panel-dark-mode.png", state: .waiting),
            ConvertRow(batch: 1, name: "a.png", state: .waiting),
            ConvertRow(batch: 1, name: "b.png", state: .waiting),
        ]
        var batch = BatchProgress(id: 1, total: inFlight.count)
        batch.succeeded = 2
        batch.failed = 1
        busy.load(rows: inFlight, batch: batch)
        try write(busy, "inflight-long")
        let failed = ConvertModule.sample(.empty)
        failed.load(rows: [
            ConvertRow(batch: 1, name: "IMG_20251203_142233_HDR_portrait_mode.heic",
                       state: .failed("The file is damaged or is not in a format that can be read")),
        ], batch: nil)
        try write(failed, "failed")
        let options = ConvertModule.sample(.done)
        options.showingOptions = true
        try write(options, "options")
        print("snapshots in \(Self.dir.path)")
    }
}
