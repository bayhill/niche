@testable import ConvertModule
import Foundation
import NotchCore
import NotchCoreTesting
import Testing

/// Which view each box gets, and which rows it lists.
@MainActor
@Suite struct PageTests {
    @Test func layoutFollowsTheBox() {
        #expect(ConvertLayout(nil) == .page)
        #expect(ConvertLayout(.small) == .latest)
        #expect(ConvertLayout(.tall) == .column)
        #expect(ConvertLayout(.large) == .columns)
        #expect(ConvertLayout(.full) == .columns)
        // Any span: one row high is the latest file however wide; one column is the column however tall.
        #expect(ConvertLayout(HomeSize(columns: 4, rows: 1)) == .latest && ConvertLayout(.banner) == .latest)
        #expect(ConvertLayout(.tower) == .column && ConvertLayout(HomeSize(columns: 4, rows: 3)) == .columns)
    }

    /// A column holds as many whole rows as its height leaves under the header: three in two rows of Home, six in
    /// three, and those rows fit.
    @Test func rowsFollowTheHeight() {
        #expect(ConvertLayout.rowsPerColumn(.tall) == ConvertModule.visibleLimit)
        #expect(ConvertLayout.rowsPerColumn(.large) == ConvertModule.visibleLimit)
        #expect(ConvertLayout.rowsPerColumn(.tower) == 6)
        for size in [HomeSize.tall, .tower, .large, HomeSize(columns: 4, rows: 3)] {
            let room = PanelLayout.boxSize(for: size).height - 2 * Tokens.Spacing.m - ConvertLayout.headerPitch
            let rows = CGFloat(ConvertLayout.rowsPerColumn(size))
            #expect(rows * ConvertLayout.rowPitch <= room && (rows + 1) * ConvertLayout.rowPitch > room, "\(size)")
        }
    }

    /// The page's Recent list takes a column of rows for each Home column beside the drop area, as many rows as the
    /// page's height holds: today's two of three on the standard page, three of six on the largest, which the history
    /// keeps enough rows to fill.
    @Test func pageRowsFollowTheTabGrid() {
        #expect(ConvertLayout.pageColumns(HomeGrid.standard) == 2)
        #expect(ConvertLayout.rowsPerColumn(HomeGrid.standard) == ConvertModule.visibleLimit)
        #expect(ConvertLayout.pageRows(HomeGrid.standard) == 6)
        #expect(ConvertLayout.pageColumns(HomeSize(columns: 4, rows: 2)) == 3)
        #expect(ConvertLayout.pageRows(HomeSize(columns: 3, rows: 3)) == 12)
        #expect(ConvertLayout.pageRows(HomeGrid.maximum) == 18)
        #expect(ConvertModule.pageLimit == ConvertLayout.pageRows(HomeGrid.maximum))
    }

    @Test func keepsTheStartingColumn() {
        #expect(ConvertModule.sample().homeSizes.allows(.tall), "the starting Home places Convert at 1×2 without Claude Code")
    }

    @Test func latestRowIsTheFileConvertingElseTheLastResult() {
        let m = ConvertModule.sample(.empty)
        #expect(m.latestRow == nil)
        m.load(rows: [
            Self.row("d1", batch: 2, .waiting), Self.row("c", batch: 2, .converting(0.3)), Self.row("w", batch: 2, .waiting),
            Self.row("old", batch: 1),
        ], batch: BatchProgress(id: 2, total: 3))
        #expect(m.latestRow?.name == "c")
        m.load(rows: [Self.row("n1", batch: 2), Self.row("n2", batch: 2), Self.row("old", batch: 1)], batch: nil)
        #expect(m.latestRow?.name == "n2")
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
