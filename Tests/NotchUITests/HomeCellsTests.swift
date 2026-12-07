import NotchCore
@testable import NotchUI
import Testing

private func box(_ column: Int, _ row: Int, _ size: HomeSize) -> HomeBox { HomeBox(column: column, row: row, size: size) }

/// What arranging knows about boxes and the grid, beyond what modules read (`HomeCells.swift`).
@Suite("Home cells")
struct HomeCellsTests {
    @Test func boxesKnowTheirBoundsAndOverlaps() {
        #expect(box(2, 1, .small).isInBounds(HomeGrid.standard))
        #expect(!box(2, 0, .wide).isInBounds(HomeGrid.standard))
        #expect(!box(0, 1, .tall).isInBounds(HomeGrid.standard))
        #expect(!box(-1, 0, .small).isInBounds(HomeGrid.standard))
        #expect(!box(0, 0, HomeSize(columns: 0, rows: 1)).isInBounds(HomeGrid.standard))
        #expect(box(1, 0, .large).overlaps(box(2, 1, .small)))
        #expect(!box(0, 0, .tall).overlaps(box(1, 0, .tall)))
        #expect(box(0, 0, .full).contains(box(1, 1, .wide)))
        #expect(!box(1, 0, .tall).contains(box(1, 0, .wide)))
        #expect(box(1, 0, .wide).cells == [HomeCell(column: 1, row: 0), HomeCell(column: 2, row: 0)])
    }

    @Test func eachSlotIsItsBoxOfTheGrid() {
        #expect(DashboardSlot.leadingTop.homeBox == box(0, 0, .small))
        #expect(DashboardSlot.leadingBottom.homeBox == box(0, 1, .small))
        #expect(DashboardSlot.center.homeBox == box(1, 0, .tall))
        #expect(DashboardSlot.trailing.homeBox == box(2, 0, .tall))
    }

    /// Arranging orders sizes as `HomeSizes` does.
    @Test func smallerFirstIsTheOrderOfSpans() {
        let spans = HomeSize.spans(upTo: HomeGrid.maximum)
        #expect(spans.reversed().sorted(by: HomeSize.smallerFirst) == spans)
    }

    @Test func aGridIsClampedBetweenStandardAndMaximum() {
        #expect(HomeGrid.clamped(HomeSize(columns: 2, rows: 1)) == HomeGrid.standard)
        #expect(HomeGrid.clamped(HomeSize(columns: 4, rows: 2)) == HomeSize(columns: 4, rows: 2))
        #expect(HomeGrid.clamped(HomeSize(columns: 5, rows: 4)) == HomeGrid.maximum)
    }
}
