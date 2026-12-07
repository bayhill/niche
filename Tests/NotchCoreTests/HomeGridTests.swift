import CoreGraphics
import Foundation
import NotchCore
import SwiftUI
import Testing

private func box(_ column: Int, _ row: Int, _ size: HomeSize) -> HomeBox { HomeBox(column: column, row: row, size: size) }
/// The sizes of a module whose smallest are `minimums`.
private func from(_ minimums: HomeSize...) -> HomeSizes { HomeSizes(minimums: minimums) }
private func span(_ columns: Int, _ rows: Int) -> HomeSize { HomeSize(columns: columns, rows: rows) }

@Suite("Home grid")
struct HomeGridTests {
    // MARK: Sizes and frames

    @Test func sizesAreWholeCellsWithTheGapsBetween() {
        #expect(PanelLayout.boxSize(for: .small) == PanelLayout.cardSize(for: .leadingTop))
        #expect(PanelLayout.boxSize(for: .tall) == PanelLayout.cardSize(for: .center))
        #expect(PanelLayout.boxSize(for: .large) == CGSize(width: 430, height: 184))
        #expect(PanelLayout.boxSize(for: .wide) == CGSize(width: 430, height: 87))
        #expect(PanelLayout.boxSize(for: .banner) == CGSize(width: 650, height: 87))
        #expect(PanelLayout.boxSize(for: .full) == CGSize(width: 650, height: 184))
        #expect([HomeSize.full, .tall, .small, .wide].sorted(by: HomeSize.ascending) == [.small, .wide, .tall, .full])
    }

    @Test func eachSlotIsItsBoxOfTheGrid() {
        #expect(DashboardSlot.leadingTop.homeBox == box(0, 0, .small))
        #expect(DashboardSlot.leadingBottom.homeBox == box(0, 1, .small))
        #expect(DashboardSlot.center.homeBox == box(1, 0, .tall))
        #expect(DashboardSlot.trailing.homeBox == box(2, 0, .tall))
        #expect(PanelPlacement.dashboard(.center).defaultHomeBox == box(1, 0, .tall))
        #expect(PanelPlacement.page(order: 1).defaultHomeBox == nil)
        #expect(PanelPlacement.dashboard(.leadingTop).defaultHomeSizes == from(.small))
        #expect(PanelPlacement.page(order: 1).defaultHomeSizes == from(.full))
        #expect(PanelPlacement.hidden.defaultHomeSizes.isEmpty)
    }

    // MARK: Allowed sizes

    /// A module allows every span that covers one of its smallest sizes, in both directions, and nothing below.
    @Test func everySpanFromAMinimumUpIsAllowed() {
        let any = from(.small)
        #expect(HomeSize.spans(upTo: HomeGrid.maximum).allSatisfy(any.allows))
        #expect(any.spans(upTo: HomeGrid.maximum).count == 12)
        let phones = from(.tall, .wide)
        #expect(!phones.allows(.small))
        #expect([HomeSize.tall, .wide, .large, .tower, .banner, span(4, 1), span(3, 3)].allSatisfy(phones.allows))
        let page = from(.full)
        #expect(page.allows(span(4, 3)) && page.allows(span(3, 3)) && !page.allows(span(4, 1)) && !page.allows(.large))
        #expect(HomeSizes.none.isEmpty && !HomeSizes.none.allows(.small))
    }

    /// Only the smallest sizes are kept: one that covers another adds nothing. Old size lists read as their smallest.
    @Test func minimumsKeepOnlyTheSmallest() {
        #expect(from(.full, .large, .tall, .small).minimums == [.small])
        #expect(from(.tall, .wide, .large, .full).minimums == [.wide, .tall])
        #expect(from(.large, .full).minimums == [.large])
        #expect(from(span(0, 2)).isEmpty)
    }

    /// The spans that fit a limit, smallest first: within the grid, or the room from a box's top-left cell.
    @Test func spansStayWithinTheirLimit() {
        #expect(HomeSize.spans(upTo: .full) == [.small, .wide, .tall, .banner, .large, .full])
        #expect(from(.tall).spans(upTo: span(2, 3)) == [.tall, .tower, .large, span(2, 3)])
        #expect(from(.large).spans(upTo: .banner).isEmpty)
    }

    /// A tab has Home's grid wherever it is larger than the standard one, column by column and row by row, so a tab is
    /// never smaller than today's page, and never larger than the largest Home.
    @Test func aTabTakesHomesGridWhereItIsLarger() {
        #expect(HomeGrid.tabGrid(forHome: nil) == HomeGrid.standard)
        #expect(HomeGrid.tabGrid(forHome: HomeSize(columns: 2, rows: 1)) == HomeGrid.standard)
        #expect(HomeGrid.tabGrid(forHome: HomeGrid.standard) == HomeGrid.standard)
        #expect(HomeGrid.tabGrid(forHome: HomeSize(columns: 4, rows: 2)) == HomeSize(columns: 4, rows: 2))
        #expect(HomeGrid.tabGrid(forHome: HomeSize(columns: 3, rows: 3)) == HomeSize(columns: 3, rows: 3))
        #expect(HomeGrid.tabGrid(forHome: HomeSize(columns: 2, rows: 3)) == HomeSize(columns: 3, rows: 3))
        #expect(HomeGrid.tabGrid(forHome: HomeSize(columns: 4, rows: 1)) == HomeSize(columns: 4, rows: 2))
        #expect(HomeGrid.tabGrid(forHome: HomeGrid.maximum) == HomeGrid.maximum)
        #expect(HomeGrid.tabGrid(forHome: HomeSize(columns: 5, rows: 4)) == HomeGrid.maximum)
        // The largest tab's page: four columns and three rows of cells.
        #expect(PanelLayout.pageSize(for: HomeGrid.tabGrid(forHome: HomeGrid.maximum)) == CGSize(width: 872, height: 281))
    }

    /// A view's room: its Home box whatever the tab's grid, else the page for the tab's grid.
    @Test func aViewsRoomIsItsBoxElseItsTabsPage() {
        #expect(PanelLayout.roomSize(box: .full, tabGrid: HomeGrid.maximum) == PanelLayout.boxSize(for: .full))
        #expect(PanelLayout.roomSize(box: nil, tabGrid: HomeGrid.standard) == PanelLayout.pageSize)
        #expect(PanelLayout.roomSize(box: nil, tabGrid: HomeGrid.maximum) == PanelLayout.pageSize(for: HomeGrid.maximum))
    }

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
    }

    // MARK: Shapes

    /// Every span has a layout: the largest shape it covers. One cell is small; one row a strip, one column a column,
    /// however long; two or more each way large.
    @Test func eachSpanHasTheLayoutOfItsShape() {
        #expect(HomeFit(nil) == .page)
        for size in HomeSize.spans(upTo: HomeGrid.maximum) {
            let expected: HomeFit = switch (size.columns, size.rows) {
            case (1, 1): .small
            case (_, 1): .strip
            case (1, _): .column
            default: .large
            }
            #expect(HomeFit(size) == expected, "\(size)")
        }
        #expect([HomeSize.wide, .banner, span(4, 1)].map(HomeFit.init) == [.strip, .strip, .strip])
        #expect([HomeSize.tall, .tower].map(HomeFit.init) == [.column, .column])
        #expect([HomeSize.large, .full, span(2, 3), span(4, 3)].map(HomeFit.init) == [.large, .large, .large, .large])
    }

    /// Asked for, a box covering the page's own size is the page, and growing it never leaves the page; nothing smaller
    /// changes.
    @Test func aBoxAtLeastAPageIsThePage() {
        #expect(HomeFit(nil, fullIsPage: true) == .page)
        for size in HomeSize.spans(upTo: HomeGrid.maximum) {
            let page = size.columns >= 3 && size.rows >= 2
            #expect(HomeFit(size, fullIsPage: true) == (page ? .page : HomeFit(size)), "\(size)")
        }
        #expect([HomeSize.full, span(4, 2), span(3, 3), span(4, 3)].allSatisfy { HomeFit($0, fullIsPage: true) == .page })
        #expect(HomeFit(span(2, 3), fullIsPage: true) == .large && HomeFit(span(4, 1), fullIsPage: true) == .strip)
    }

    /// A prompt stacks wherever there are two rows; one row high, its button sits beside the title where the width
    /// leaves the title room, and is an icon in one cell.
    @Test func aPromptKeepsItsTitleReadableAtEverySize() {
        #expect(StatePrompt.Form(nil) == .stack)
        #expect(StatePrompt.Form(.small) == .compact)
        #expect([HomeSize.wide, .banner].map(StatePrompt.Form.init) == [.line, .line])
        #expect([HomeSize.tall, .tower, .large, .full].map(StatePrompt.Form.init) == [.stack, .stack, .stack, .stack])
    }

    // MARK: The grown panel

    @Test func theGrownPanelGrowsByWholeCells() {
        #expect(PanelLayout.expandedSize(for: .full) == PanelLayout.expandedSize)
        #expect(PanelLayout.pageSize(for: .full) == PanelLayout.pageSize)
        #expect(PanelLayout.expandedSize(for: HomeGrid.maximum) == CGSize(width: 680 + 220, height: 204 + 97))
        #expect(HomeGrid.frame(for: box(3, 2, .small)) == CGRect(x: 661, y: 194, width: 210, height: 87))
    }
}

/// How far a scrolling list reaches to its card's edges.
@Suite("Card edges")
struct CardEdgeTests {
    @Test func aListReachesTheCardsMarginsAndTheGapAbove() {
        let tab = PanelLayout.cardEdgeBleed(insets: PanelLayout.cardInsets(for: nil), spacing: Tokens.Spacing.s)
        #expect(tab == EdgeInsets(top: Tokens.Spacing.s, leading: Tokens.Spacing.m, bottom: Tokens.Spacing.m, trailing: Tokens.Spacing.m))
        let widget = PanelLayout.cardEdgeBleed(insets: PanelLayout.cardInsets(for: HomeSize(columns: 3, rows: 2)), spacing: 0)
        #expect(widget.leading == Tokens.Spacing.widget, "a widget's wider sides")
        #expect(widget.trailing == Tokens.Spacing.widget)
        #expect(widget.top == 0, "no gap above in a card without spacing")
    }

    @Test func aPageWithoutACardReachesThePanelsEdgesOnItsTabOnly() {
        let tab = PanelLayout.panelEdgeBleed(box: nil, spacing: Tokens.Spacing.s)
        #expect(tab == EdgeInsets(
            top: Tokens.Spacing.s, leading: PanelLayout.contentInsets.leading, bottom: PanelLayout.contentInsets.bottom,
            trailing: PanelLayout.contentInsets.trailing
        ))
        let box = PanelLayout.panelEdgeBleed(box: HomeSize(columns: 3, rows: 2), spacing: Tokens.Spacing.s)
        #expect(box == EdgeInsets(top: Tokens.Spacing.s, leading: 0, bottom: 0, trailing: 0), "a box's sides are not the panel's")
        let between = PanelLayout.panelEdgeBleed(box: nil, spacing: Tokens.Spacing.s, edges: .vertical)
        #expect(between == EdgeInsets(top: Tokens.Spacing.s, leading: 0, bottom: PanelLayout.contentInsets.bottom, trailing: 0),
                "a column between others reaches only up and down")
    }
}
