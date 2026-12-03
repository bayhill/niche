@testable import ConvertModule
import Foundation
import NotchCore
import NotchCoreTesting
import Testing

/// The page on Convert's own tab: when it is chosen, and which rows it lists.
@MainActor
@Suite struct PageTests {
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
}
