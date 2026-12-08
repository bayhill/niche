import CoreGraphics
import NotchCore
import Testing
@testable import NotchUI

private func box(_ column: Int, _ row: Int, _ size: HomeSize) -> HomeBox { HomeBox(column: column, row: row, size: size) }

@Suite("Home arranging feel")
@MainActor
struct HomeArrangeFeelTests {
    /// Two small boxes side by side and a free column.
    private let pair = HomeArrangement(boxes: [("a", box(0, 0, .small)), ("b", box(1, 0, .small))])

    @Test func aDraggedBoxSnapsPastHalfACellAndMovesWhatADropWould() throws {
        let pitch = HomeGrid.pitch.width
        #expect(pair.moving("a", draggedBy: CGSize(width: pitch / 2 - 2, height: 0)) == pair)
        // Past half a cell it lands on its neighbour, which makes way into the cell it left: the drop's own answer.
        let over = try #require(pair.moving("a", draggedBy: CGSize(width: pitch / 2 + 2, height: 0)))
        #expect(over == pair.moving("a", toColumn: 1, row: 0))
        #expect(over.box("a") == box(1, 0, .small) && over.box("b") == box(0, 0, .small))
        // Dragged past the grid's edge it stays in the last column.
        #expect(pair.moving("a", draggedBy: CGSize(width: 9 * pitch, height: 0))?.box("a") == box(2, 0, .small))
        #expect(pair.moving("nowhere", draggedBy: .zero) == nil)
    }

    @Test func theSnapIsFeltOnceForEachNewPlace() {
        var feedback = MoveSnapFeedback(at: box(0, 0, .small))
        var taps = 0
        func feel(_ landing: HomeBox?) { feedback.update(landing: landing) { taps += 1 } }
        // Picked up and held over its own place: nothing.
        feel(box(0, 0, .small)); feel(box(0, 0, .small))
        #expect(taps == 0)
        feel(box(1, 0, .small)); feel(box(1, 0, .small))
        #expect(taps == 1)
        // Over a place it is refused, and back to the one it had: still the same place.
        feel(nil); feel(box(1, 0, .small))
        #expect(taps == 1)
        feel(nil); feel(box(2, 0, .small)); feel(box(0, 0, .small))
        #expect(taps == 3)
    }

    @Test func boxesMakeWayWhileDraggingUnlessMotionIsReduced() throws {
        let dropped = try #require(pair.moving("a", toColumn: 1, row: 0))
        #expect(HomeEditView.displayed(pair, dropped: dropped, reduceMotion: false) == dropped)
        #expect(HomeEditView.displayed(pair, dropped: nil, reduceMotion: false) == pair)
        // Reduce Motion: they stay put until the drop, and the places it would change are outlined instead.
        #expect(HomeEditView.displayed(pair, dropped: dropped, reduceMotion: true) == pair)
        #expect(HomeEditView.changes(from: pair, to: dropped).map(\.id) == ["a", "b"])
        #expect(HomeEditView.changes(from: pair, to: nil).isEmpty)
    }
}
