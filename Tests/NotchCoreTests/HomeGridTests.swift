import CoreGraphics
import Foundation
import NotchCore
import SwiftUI
import Testing

private func box(_ column: Int, _ row: Int, _ size: HomeSize) -> HomeBox { HomeBox(column: column, row: row, size: size) }
/// The sizes of a module whose smallest are `minimums`.
private func from(_ minimums: HomeSize...) -> HomeSizes { HomeSizes(minimums: minimums) }
private func span(_ columns: Int, _ rows: Int) -> HomeSize { HomeSize(columns: columns, rows: rows) }

/// Today's Home as an arrangement: Next meeting and Claude in the leading column, Now Playing and Convert beside them.
private let today = HomeArrangement(boxes: [
    ("calendar", box(0, 0, .small)), ("claudeAgents", box(0, 1, .small)),
    ("nowPlaying", box(1, 0, .tall)), ("convert", box(2, 0, .tall)),
])

private let sizes: [ModuleID: HomeSizes] = [
    "calendar": from(.small), "claudeAgents": from(.small), "nowPlaying": from(.tall), "convert": from(.tall),
    "shelf": from(.large), "phones": from(.large),
]

@Suite("Home grid")
struct HomeGridTests {
    // MARK: Sizes and frames

    @Test func sizesAreWholeCellsWithTheGapsBetween() {
        #expect(PanelLayout.boxSize(for: .small) == PanelLayout.cardSize(for: .leadingTop))
        #expect(PanelLayout.boxSize(for: .tall) == PanelLayout.cardSize(for: .center))
        #expect(PanelLayout.boxSize(for: .large) == PanelLayout.cardSize(for: .wide))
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
        #expect(DashboardSlot.wide.homeBox == box(1, 0, .large))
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
        let corner = HomeArrangement(boxes: [("m", box(2, 1, .small))], grid: HomeSize(columns: 4, rows: 3))
        #expect(corner.room(box(2, 1, .small)) == span(2, 2))
    }

    /// The same frames as today's full Home: the three columns centred in the page, one point in.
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

    @Test func framesMatchTodaysHome() {
        let frames = today.frames()
        #expect(frames["calendar"] == CGRect(x: 1, y: 0, width: 210, height: 87))
        #expect(frames["claudeAgents"] == CGRect(x: 1, y: 97, width: 210, height: 87))
        #expect(frames["nowPlaying"] == CGRect(x: 221, y: 0, width: 210, height: 184))
        #expect(frames["convert"] == CGRect(x: 441, y: 0, width: 210, height: 184))
        #expect(HomeGrid.frame(for: box(1, 0, .large)) == CGRect(x: 221, y: 0, width: 430, height: 184))
        #expect(HomeGrid.frame(for: box(0, 1, .banner)) == CGRect(x: 1, y: 97, width: 650, height: 87))
        #expect(HomeGrid.frame(for: box(0, 0, .full)).size == PanelLayout.boxSize(for: .full))
    }

    @Test func aDraggedBoxSnapsToTheNearestCellAndStaysInTheGrid() {
        #expect(HomeGrid.snappedCell(origin: CGPoint(x: 1, y: 0), size: .small) == (0, 0))
        // Just under halfway to the next cell stays; just past it moves.
        #expect(HomeGrid.snappedCell(origin: CGPoint(x: 1 + 109, y: 0), size: .small) == (0, 0))
        #expect(HomeGrid.snappedCell(origin: CGPoint(x: 1 + 111, y: 49), size: .small) == (1, 1))
        // A tall box cannot start in the bottom row, a large one not in the last column.
        #expect(HomeGrid.snappedCell(origin: CGPoint(x: 441, y: 97), size: .tall) == (2, 0))
        #expect(HomeGrid.snappedCell(origin: CGPoint(x: 900, y: -40), size: .large) == (1, 0))
        #expect(HomeGrid.snappedCell(origin: CGPoint(x: -300, y: 300), size: .full) == (0, 0))
    }

    @Test func aResizedBoxSnapsToWholeCells() {
        #expect(HomeGrid.snappedSize(PanelLayout.boxSize(for: .small)) == .small)
        #expect(HomeGrid.snappedSize(PanelLayout.boxSize(for: .large)) == .large)
        #expect(HomeGrid.snappedSize(CGSize(width: 210 + 105, height: 87 + 40)) == .small)
        #expect(HomeGrid.snappedSize(CGSize(width: 210 + 115, height: 87 + 55)) == .large)
        #expect(HomeGrid.snappedSize(CGSize(width: -50, height: 0)) == .small)
        #expect(HomeGrid.snappedSize(CGSize(width: 2000, height: 87)) == HomeSize(columns: 9, rows: 1))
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

    // MARK: Validation and resolving

    @Test func validationChecksBoundsSizesAndOverlaps() {
        #expect(today.isValid(sizes: sizes))
        #expect(!HomeArrangement(boxes: [("calendar", box(2, 1, .wide))]).isValid(sizes: sizes))
        #expect(!HomeArrangement(boxes: [("convert", box(0, 0, .small))]).isValid(sizes: sizes), "below Convert's 1×2")
        #expect(HomeArrangement(boxes: [("calendar", box(0, 0, .full))]).isValid(sizes: sizes), "any span above 1×1")
        #expect(!HomeArrangement(boxes: [("calendar", box(0, 0, .small)), ("convert", box(0, 0, .tall))]).isValid(sizes: sizes))
        #expect(!HomeArrangement(boxes: [("unknown", box(0, 0, .small))]).isValid(sizes: sizes))
        #expect(!HomeArrangement(boxes: [("calendar", box(0, 0, .small)), ("calendar", box(1, 0, .small))]).isValid(sizes: sizes))
        #expect(HomeArrangement(boxes: [], tabs: ["calendar"]).isValid(sizes: sizes))
    }

    let modules: [HomeArrangement.Module] = [
        .init(id: "convert", defaultBox: box(2, 0, .tall), sizes: from(.tall)),
        .init(id: "shelf", sizes: from(.large)),
        .init(id: "nowPlaying", defaultBox: box(1, 0, .tall), sizes: from(.tall)),
        .init(id: "calendar", defaultBox: box(0, 0, .small), sizes: from(.small)),
        .init(id: "claudeAgents", defaultBox: box(0, 1, .small), sizes: from(.small)),
        .init(id: "phones", sizes: from(.large)),
    ]

    @Test func anEmptyArrangementResolvesToTheDefaultBoxesAndTabs() {
        let resolved = HomeArrangement().resolved(for: modules)
        #expect(resolved.entries.map(\.id) == modules.map(\.id))
        #expect(resolved.box("convert") == box(2, 0, .tall))
        #expect(resolved.box("nowPlaying") == box(1, 0, .tall))
        #expect(resolved.box("calendar") == box(0, 0, .small))
        #expect(resolved.box("claudeAgents") == box(0, 1, .small))
        #expect(resolved.box("shelf") == nil && resolved.box("phones") == nil)
        #expect(resolved.isValid(sizes: sizes))
    }

    @Test func aModuleNotNamedTakesItsDefaultBoxOnlyWhenItIsFree() {
        let stored = HomeArrangement(boxes: [("phones", box(1, 0, .large))], tabs: ["calendar"])
        let resolved = stored.resolved(for: modules)
        #expect(resolved.box("phones") == box(1, 0, .large))
        #expect(resolved.box("convert") == nil && resolved.box("nowPlaying") == nil, "their cells are taken")
        #expect(resolved.box("calendar") == nil, "a tab by choice stays a tab")
        #expect(resolved.box("claudeAgents") == box(0, 1, .small))
    }

    @Test func unknownEntriesAreDroppedAndOverlapsGoByModuleOrder() {
        let stored = HomeArrangement(boxes: [
            ("gone", box(0, 0, .full)),
            ("calendar", box(1, 0, .small)),
            ("convert", box(1, 0, .tall)),
            ("claudeAgents", box(2, 1, .tall)),
            ("shelf", box(0, 0, .tall)),
        ])
        let resolved = stored.resolved(for: modules)
        #expect(resolved.entry("gone") == nil)
        // Convert comes before Calendar in module order, so it keeps the cell they share.
        #expect(resolved.box("convert") == box(1, 0, .tall))
        #expect(resolved.box("calendar") == box(0, 0, .small), "dropped, then its default box was free")
        #expect(resolved.box("claudeAgents") == box(0, 1, .small), "out of bounds, so its default")
        #expect(resolved.box("shelf") == nil, "below Shelf's 2×2")
        #expect(resolved.isValid(sizes: sizes))
    }

    @Test func badJSONDecodesToNothing() throws {
        let decoder = JSONDecoder()
        #expect((try? decoder.decode(HomeArrangement.self, from: Data("{\"entries\": 3}".utf8))) == nil)
        let good = try JSONEncoder().encode(today)
        #expect(try decoder.decode(HomeArrangement.self, from: good) == today)
        let tab = try decoder.decode(HomeArrangement.self, from: Data(#"{"entries":[{"id":"shelf"}]}"#.utf8))
        #expect(tab.entry("shelf") == HomeArrangement.Entry(id: "shelf", box: nil))
    }

    /// Home as stored before sizes were free: the same JSON, each box at a size its module offered then, which is at
    /// least one of its smallest now. It reads and resolves to the same boxes, so nobody's Home changes.
    @Test func anArrangementStoredWithTheOldSizesKeepsEveryBox() throws {
        let stored = Data(#"""
        {"entries":[
          {"id":"calendar","box":{"column":0,"row":0,"size":{"columns":1,"rows":2}}},
          {"id":"phones","box":{"column":1,"row":0,"size":{"columns":2,"rows":2}}},
          {"id":"claudeAgents","box":{"column":3,"row":0,"size":{"columns":1,"rows":3}}},
          {"id":"convert","box":{"column":0,"row":2,"size":{"columns":3,"rows":1}}},
          {"id":"shelf"}
        ],"grid":{"columns":4,"rows":3}}
        """#.utf8)
        let decoded = try JSONDecoder().decode(HomeArrangement.self, from: stored)
        let modules: [HomeArrangement.Module] = [
            .init(id: "calendar", sizes: from(.small)), .init(id: "phones", sizes: from(.tall, .wide)),
            .init(id: "claudeAgents", sizes: from(.small)), .init(id: "convert", sizes: from(.small)),
            .init(id: "shelf", sizes: from(.small)),
        ]
        let resolved = decoded.resolved(for: modules)
        #expect(resolved == decoded)
        #expect(resolved.grid == HomeGrid.maximum)
        #expect(resolved.box("phones") == box(1, 0, .large) && resolved.box("claudeAgents") == box(3, 0, .tower))
        #expect(resolved.box("convert") == box(0, 2, .banner) && resolved.box("shelf") == nil)
        // Written back, it reads the same.
        #expect(try JSONDecoder().decode(HomeArrangement.self, from: JSONEncoder().encode(resolved)) == resolved)
    }

    @Test func savingCarriesOverModulesThatAreOff() {
        let stored = HomeArrangement(boxes: [("convert", box(2, 0, .tall)), ("calendar", box(0, 0, .small))], tabs: ["clipboard"])
        let edited = HomeArrangement(boxes: [("phones", box(1, 0, .large))])
        let saved = edited.keeping(othersFrom: stored)
        #expect(saved.box("phones") == box(1, 0, .large))
        #expect(saved.entry("convert") == HomeArrangement.Entry(id: "convert", box: nil), "its cells are taken now")
        #expect(saved.box("calendar") == box(0, 0, .small))
        #expect(saved.entry("clipboard") != nil)
        #expect(edited.keeping(othersFrom: nil) == edited)
    }

    // MARK: Moving

    @Test func movingIntoFreeCells() throws {
        let one = HomeArrangement(boxes: [("calendar", box(0, 0, .small))])
        #expect(try #require(one.moving("calendar", toColumn: 2, row: 1)).box("calendar") == box(2, 1, .small))
        #expect(one.moving("calendar", toColumn: 0, row: 0) == one)
        #expect(one.moving("calendar", toColumn: 4, row: 0) == nil)
        #expect(one.moving("nowhere", toColumn: 1, row: 0) == nil)
    }

    @Test func boxesOfTheSameSizeTradePlaces() throws {
        let swapped = try #require(today.moving("nowPlaying", toColumn: 2, row: 0))
        #expect(swapped.box("nowPlaying") == box(2, 0, .tall) && swapped.box("convert") == box(1, 0, .tall))
        let leading = try #require(today.moving("claudeAgents", toColumn: 0, row: 0))
        #expect(leading.box("claudeAgents") == box(0, 0, .small) && leading.box("calendar") == box(0, 1, .small))
        #expect(leading.isValid(sizes: sizes))
    }

    /// A tall box dropped on the leading column swaps with both small cards as a block.
    @Test func aColumnTradesPlacesWithAColumn() throws {
        let moved = try #require(today.moving("convert", toColumn: 0, row: 0))
        #expect(moved.box("convert") == box(0, 0, .tall))
        #expect(moved.box("calendar") == box(2, 0, .small) && moved.box("claudeAgents") == box(2, 1, .small))
        #expect(moved.box("nowPlaying") == box(1, 0, .tall))
        #expect(moved.isValid(sizes: sizes))
    }

    /// Phones dragged to the left of the two small cards: they move together into the column it freed.
    @Test func aLargeBoxMovedLeftPutsWhatItCoversInTheColumnItFreed() throws {
        let start = HomeArrangement(boxes: [
            ("calendar", box(0, 0, .small)), ("claudeAgents", box(0, 1, .small)), ("phones", box(1, 0, .large)),
        ])
        let moved = try #require(start.moving("phones", toColumn: 0, row: 0))
        #expect(moved.box("phones") == box(0, 0, .large))
        #expect(moved.box("calendar") == box(2, 0, .small) && moved.box("claudeAgents") == box(2, 1, .small))
        #expect(moved.isValid(sizes: sizes))
        // And back again: the mirror case.
        let back = try #require(moved.moving("phones", toColumn: 1, row: 0))
        #expect(back == start)
    }

    /// A large box moved one column onto a tall one: the tall one takes the column it left.
    @Test func aLargeBoxMovedRightPutsATallOneInTheColumnItFreed() throws {
        let large = HomeArrangement(boxes: [("phones", box(0, 0, .large)), ("convert", box(2, 0, .tall))])
        let moved = try #require(large.moving("phones", toColumn: 1, row: 0))
        #expect(moved.box("phones") == box(1, 0, .large) && moved.box("convert") == box(0, 0, .tall))
        // Into free cells it overlapped itself: nothing else moves.
        let alone = HomeArrangement(boxes: [("phones", box(0, 0, .large))])
        #expect(alone.moving("phones", toColumn: 1, row: 0)?.box("phones") == box(1, 0, .large))
    }

    /// Boxes that cannot keep their places relative to each other are fitted one by one, as close as they can be.
    @Test func whatDoesNotFitTogetherIsFittedOneByOne() throws {
        // A wide box dropped on the bottom row covers two small cards; the cells it freed are a column apart.
        let start = HomeArrangement(boxes: [
            ("calendar", box(0, 1, .small)), ("claudeAgents", box(1, 1, .small)), ("banner", box(0, 0, .wide)),
        ])
        let moved = try #require(start.moving("banner", toColumn: 0, row: 1))
        #expect(moved.box("banner") == box(0, 1, .wide))
        #expect(moved.box("calendar") == box(0, 0, .small) && moved.box("claudeAgents") == box(1, 0, .small))
    }

    @Test func aMoveIsRefusedWhenWhatItLandsOnDoesNotFitWhereItWas() {
        // A small box cannot take half of a tall one: one freed cell for a box of two.
        #expect(today.moving("calendar", toColumn: 1, row: 0) == nil)
        // Phones over both tall cards, leaving one column: two tall boxes do not fit in it.
        let three = HomeArrangement(boxes: [
            ("phones", box(0, 0, .tall)), ("nowPlaying", box(1, 0, .tall)), ("convert", box(2, 0, .tall)),
        ])
        #expect(three.moving("nowPlaying", toColumn: 2, row: 0)?.box("convert") == box(1, 0, .tall))
        let wide = HomeArrangement(boxes: [("phones", box(0, 0, .large)), ("nowPlaying", box(2, 0, .small)), ("convert", box(2, 1, .small))])
        #expect(wide.moving("nowPlaying", toColumn: 0, row: 0) == nil, "one freed cell, a 2×2 to place")
    }

    // MARK: Resizing

    @Test func resizingSnapsToTheNearestAllowedSize() throws {
        let one = HomeArrangement(boxes: [("claudeAgents", box(0, 0, .small))])
        let supported = sizes["claudeAgents"]!
        #expect(try #require(one.resizing("claudeAgents", toward: .large, supported: supported)).box("claudeAgents") == box(0, 0, .large))
        // Every span from the smallest up: the whole grid too.
        #expect(one.resizing("claudeAgents", toward: .full, supported: supported)?.box("claudeAgents") == box(0, 0, .full))
        // Past the edge is clamped to the grid first.
        #expect(one.resizing("claudeAgents", toward: HomeSize(columns: 9, rows: 1), supported: supported)?.box("claudeAgents") == box(0, 0, .banner))
        // Below a module's smallest size is its smallest.
        let convert = HomeArrangement(boxes: [("convert", box(0, 0, .large))])
        #expect(convert.resizing("convert", toward: .small, supported: sizes["convert"]!)?.box("convert") == box(0, 0, .tall))
        // Toward nothing: the smallest.
        #expect(one.resizing("claudeAgents", toward: HomeSize(columns: 0, rows: 0), supported: supported)?.box("claudeAgents") == box(0, 0, .small))
        // From the last column only 1-wide sizes fit.
        let edge = HomeArrangement(boxes: [("claudeAgents", box(2, 0, .small))])
        #expect(edge.resizing("claudeAgents", toward: .large, supported: supported)?.box("claudeAgents") == box(2, 0, .tall))
    }

    /// 1×3 is allowed like any span, but only a grid grown to three rows holds it: a resize dragged down through the
    /// second row reaches it there, and stops at 1×2 in the standard grid.
    @Test func aResizeReachesATowerOnlyInAThreeRowGrid() throws {
        let supported = from(.small)
        let standard = HomeArrangement(boxes: [("shelf", box(0, 0, .small))])
        let grown = HomeArrangement(boxes: [("shelf", box(0, 0, .small))], grid: HomeSize(columns: 3, rows: 3))
        let down = CGSize(width: 0, height: 1000)
        #expect(try #require(grown.resizePreview("shelf", dragging: down, supported: supported)).target == box(0, 0, .tower))
        #expect(grown.resizing("shelf", toward: .tower, supported: supported)?.box("shelf") == box(0, 0, .tower))
        #expect(try #require(standard.resizePreview("shelf", dragging: down, supported: supported)).target == box(0, 0, .tall))
        #expect(standard.resizing("shelf", toward: .tower, supported: supported)?.box("shelf") == box(0, 0, .tall))
        // From the second row, three rows no longer fit below it.
        let lower = HomeArrangement(boxes: [("shelf", box(0, 1, .small))], grid: HomeSize(columns: 3, rows: 3))
        #expect(lower.resizing("shelf", toward: .tower, supported: supported)?.box("shelf") == box(0, 1, .tall))
        // And back up through it to one cell.
        let tower = HomeArrangement(boxes: [("shelf", box(0, 0, .tower))], grid: HomeSize(columns: 3, rows: 3))
        #expect(tower.resizing("shelf", toward: .small, supported: supported)?.box("shelf") == box(0, 0, .small))
    }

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

    @Test func resizingIsRefusedOnACollision() {
        #expect(today.resizing("calendar", toward: .wide, supported: sizes["calendar"]!) == nil)
        #expect(today.resizing("nowPlaying", toward: .large, supported: sizes["nowPlaying"]!) == nil)
        #expect(today.resizing("nowPlaying", toward: .tall, supported: sizes["nowPlaying"]!) == today)
        #expect(today.resizing("nowhere", toward: .tall, supported: from(.tall)) == nil)
        #expect(today.resizing("calendar", toward: .tall, supported: .none) == nil)
    }

    // MARK: Removing and adding

    @Test func removingMakesATab() {
        let removed = today.removing("nowPlaying")
        #expect(removed.entry("nowPlaying") == HomeArrangement.Entry(id: "nowPlaying", box: nil))
        #expect(removed.onHome == ["calendar", "claudeAgents", "convert"])
        #expect(HomeArrangement().removing("shelf").entry("shelf") != nil)
    }

    @Test func addingTakesTheFirstFreeSpotAtTheSmallestSize() throws {
        let removed = today.removing("nowPlaying")
        #expect(removed.adding("phones", sizes: from(.large)) == nil, "2×2 does not fit in one free column")
        #expect(removed.adding("shelf", sizes: from(.large)) == nil)
        let tall = try #require(removed.adding("clipboard", sizes: from(.tall)))
        #expect(tall.box("clipboard") == box(1, 0, .tall))
        #expect(tall.isValid(sizes: ["clipboard": from(.tall)].merging(sizes) { a, _ in a }))
        // Row by row from the top left.
        let empty = HomeArrangement(boxes: [("calendar", box(0, 0, .small))])
        #expect(empty.adding("claudeAgents", sizes: from(.small))?.box("claudeAgents") == box(1, 0, .small))
        #expect(empty.firstFreeSpot(for: from(.banner)) == box(0, 1, .banner))
        #expect(empty.adding("calendar", sizes: from(.small)) == nil, "already on Home")
        #expect(today.firstFreeSpot(for: from(.small)) == nil)
        // A module that cannot be one cell takes whichever of its smallest sizes fits first.
        let column = HomeArrangement(boxes: [("calendar", box(0, 0, .wide)), ("convert", box(2, 0, .small))])
        #expect(column.firstFreeSpot(for: from(.tall, .wide)) == box(0, 1, .wide))
        #expect(today.removing("nowPlaying").firstFreeSpot(for: from(.tall, .wide)) == box(1, 0, .tall))
    }

    // MARK: Columns and rows

    @Test func anArrangementStoredBeforeTheGridCouldGrowReadsAsThreeByTwo() throws {
        let old = Data(#"{"entries":[{"id":"calendar","box":{"column":0,"row":0,"size":{"columns":1,"rows":1}}}]}"#.utf8)
        let decoded = try JSONDecoder().decode(HomeArrangement.self, from: old)
        #expect(decoded.grid == HomeSize(columns: 3, rows: 2))
        #expect(decoded == HomeArrangement(boxes: [("calendar", box(0, 0, .small))]))
        // The standard grid is written as before, so the two read alike.
        #expect(!String(decoding: try JSONEncoder().encode(today), as: UTF8.self).contains("grid"))
    }

    @Test func aGrownGridIsStoredAndKeptWithinTheMaximum() throws {
        let wide = HomeArrangement(boxes: [("calendar", box(3, 0, .small))], grid: HomeSize(columns: 4, rows: 2))
        let decoded = try JSONDecoder().decode(HomeArrangement.self, from: try JSONEncoder().encode(wide))
        #expect(decoded == wide && decoded.grid == HomeSize(columns: 4, rows: 2))
        #expect(HomeArrangement(grid: HomeSize(columns: 9, rows: 1)).grid == HomeSize(columns: 4, rows: 2))
        #expect(HomeArrangement(grid: .full) == HomeArrangement())
    }

    @Test func aColumnOrARowIsAddedEmptyUpToTheMaximum() throws {
        let wider = try #require(today.addingColumn())
        #expect(wider.grid == HomeSize(columns: 4, rows: 2) && wider.boxes.map(\.box) == today.boxes.map(\.box))
        #expect(wider.addingColumn() == nil, "four columns at most")
        let taller = try #require(wider.addingRow())
        #expect(taller.grid == HomeGrid.maximum)
        #expect(taller.addingRow() == nil, "three rows at most")
        // A box can then move into the new cells, but never past the edge.
        #expect(try #require(wider.moving("calendar", toColumn: 3, row: 0)).box("calendar") == box(3, 0, .small))
        #expect(today.moving("calendar", toColumn: 3, row: 0) == nil)
        #expect(today.moving("convert", toColumn: 2, row: 1) == nil)
        // Left empty, it goes again when arranging ends.
        #expect(taller.trimmed() == today)
    }

    @Test func aColumnAddedAtTheLeftMovesEveryBoxRight() throws {
        let stored = HomeArrangement(boxes: [("calendar", box(0, 0, .small)), ("convert", box(2, 0, .tall))], tabs: ["shelf"])
        let wider = try #require(stored.addingColumnAtLeft())
        #expect(wider.grid == HomeSize(columns: 4, rows: 2))
        #expect(wider.box("calendar") == box(1, 0, .small) && wider.box("convert") == box(3, 0, .tall))
        #expect(wider.entry("shelf")?.box == nil)
        #expect(wider.addingColumnAtLeft() == nil, "four columns at most")
        // Left empty, the column goes again when arranging ends, and the boxes go back.
        #expect(wider.trimmed() == stored)
        // A box moved into it keeps it; the empty column between the boxes goes instead.
        let used = try #require(wider.moving("calendar", toColumn: 0, row: 0)).trimmed()
        #expect(used.grid == HomeGrid.standard)
        #expect(used.box("calendar") == box(0, 0, .small) && used.box("convert") == box(2, 0, .tall))
    }

    // MARK: Swapping

    /// The user's case: Claude (1×2) beside Phones (2×2). Phones dropped on Claude and Claude dropped anywhere on
    /// Phones make the same Home.
    @Test func aSmallBoxDroppedOnALargeOneSwapsLikeTheReverse() throws {
        let home = HomeArrangement(boxes: [("claude", box(0, 0, .tall)), ("phones", box(1, 0, .large))])
        let reverse = try #require(home.moving("phones", toColumn: 0, row: 0))
        #expect(reverse.box("phones") == box(0, 0, .large) && reverse.box("claude") == box(2, 0, .tall))
        for column in [1, 2] {
            let swapped = try #require(home.moving("claude", toColumn: column, row: 0), "column \(column)")
            #expect(swapped == reverse, "column \(column)")
        }
    }

    @Test func aOneByOneDroppedOnATwoByTwoSwaps() throws {
        let home = HomeArrangement(boxes: [("calendar", box(0, 0, .small)), ("phones", box(1, 0, .large))])
        for column in [1, 2] {
            let swapped = try #require(home.moving("calendar", toColumn: column, row: 0), "column \(column)")
            #expect(swapped.box("phones") == box(0, 0, .large) && swapped.box("calendar") == box(2, 0, .small), "column \(column)")
        }
    }

    /// Where the exact swap is blocked by a third box, the covered box goes to the free place nearest the moved box's
    /// old one; with none, the move is refused.
    @Test func aSwapBlockedByAThirdBoxFallsBackOrIsRefused() throws {
        let full = HomeArrangement(boxes: [
            ("calendar", box(0, 0, .small)), ("claude", box(0, 1, .small)), ("phones", box(1, 0, .large)),
        ])
        #expect(full.moving("calendar", toColumn: 2, row: 0) == nil)
        #expect(full.moving("calendar", toColumn: 1, row: 1) == nil)
        var roomy = full
        roomy.grid = HomeSize(columns: 3, rows: 3)
        let fallen = try #require(roomy.moving("calendar", toColumn: 2, row: 0))
        #expect(fallen.box("calendar") == box(2, 0, .small))
        #expect(fallen.box("phones") == box(1, 1, .large))
        #expect(fallen.box("claude") == box(0, 1, .small))
    }

    /// With no exact swap, the half of the larger box the small one is let go over decides where it ends up.
    @Test func theHalfOfTheLargerBoxDecidesWhereTheSmallOneGoes() throws {
        var home = HomeArrangement(boxes: [("calendar", box(0, 0, .small)), ("phones", box(1, 0, .large))])
        home.grid = HomeSize(columns: 3, rows: 3)
        let left = try #require(home.moving("calendar", toColumn: 1, row: 0))
        #expect(left.box("calendar") == box(1, 0, .small) && left.box("phones") == box(0, 1, .large))
        let right = try #require(home.moving("calendar", toColumn: 2, row: 0))
        #expect(right.box("calendar") == box(2, 0, .small) && right.box("phones") == box(0, 0, .large))
    }

    // MARK: Resizing by the corner

    /// The free size follows the pointer; the target is the allowed size nearest to it, from the same top-left cell.
    @Test func aResizeSnapsTheFreeSizeToTheNearestAllowedSize() throws {
        let home = HomeArrangement(boxes: [("claude", box(0, 0, .small))])
        let sizes = from(.small)
        let cell = PanelLayout.cellSize
        for (pointer, expected) in [
            (CGSize.zero, HomeSize.small),
            (CGSize(width: 100, height: 0), .small),   // short of half a column
            (CGSize(width: 120, height: 0), .wide),    // past half a column
            (CGSize(width: 0, height: 60), .tall),
            (CGSize(width: 120, height: 50), .large),
            (CGSize(width: 120, height: 40), .wide),
        ] {
            let preview = try #require(home.resizePreview("claude", dragging: pointer, supported: sizes))
            #expect(preview.target == box(0, 0, expected), "\(pointer)")
            #expect(preview.allowed && !preview.atStop, "\(pointer)")
            #expect(preview.free == CGSize(width: cell.width + pointer.width, height: cell.height + pointer.height), "\(pointer)")
        }
        // Released, it becomes the target.
        let wide = try #require(home.resizePreview("claude", dragging: CGSize(width: 120, height: 0), supported: sizes))
        #expect(home.resizing("claude", toward: wide.target.size, supported: sizes)?.box("claude") == box(0, 0, .wide))
    }

    /// From one cell in the largest grid, the corner reaches every span, each where the pointer is nearest it; the
    /// content is drawn at the span it lands on.
    @Test func aResizeSnapsToEverySpan() throws {
        let home = HomeArrangement(boxes: [("devices", box(0, 0, .small))], grid: HomeGrid.maximum)
        let start = HomeGrid.frame(for: box(0, 0, .small)).size
        for size in HomeSize.spans(upTo: HomeGrid.maximum) {
            let end = HomeGrid.frame(for: box(0, 0, size)).size
            let pointer = CGSize(width: end.width - start.width, height: end.height - start.height)
            let preview = try #require(home.resizePreview("devices", dragging: pointer, supported: from(.small)))
            #expect(preview.target == box(0, 0, size) && preview.landing == preview.target, "\(size)")
            #expect(!preview.atStop || size == .small || size == HomeGrid.maximum, "\(size)")
        }
        // 3×3, as asked for Test devices.
        let devices = from(.tall, .wide)
        let threeByThree = HomeGrid.frame(for: box(0, 0, span(3, 3))).size
        let large = HomeArrangement(boxes: [("devices", box(0, 0, .large))], grid: HomeGrid.maximum)
        let pulled = CGSize(width: threeByThree.width - HomeGrid.frame(for: box(0, 0, .large)).width + 20,
                            height: threeByThree.height - HomeGrid.frame(for: box(0, 0, .large)).height)
        let preview = try #require(large.resizePreview("devices", dragging: pulled, supported: devices))
        #expect(preview.target == box(0, 0, span(3, 3)) && preview.allowed)
        #expect(large.resizing("devices", toward: preview.target.size, supported: devices)?.box("devices") == box(0, 0, span(3, 3)))
    }

    /// A box that cannot be one cell, pulled toward one cell, keeps its shape at its smallest rather than turning on
    /// its side, and stops there with a tap.
    @Test func aBoxPulledBelowItsSmallestKeepsItsShapeAndStops() throws {
        let devices = from(.tall, .wide)
        let column = HomeArrangement(boxes: [("devices", box(0, 0, .tall))])
        let tall = HomeGrid.frame(for: box(0, 0, .tall)).size
        let up = try #require(column.resizePreview("devices", dragging: CGSize(width: 0, height: -120), supported: devices))
        #expect(up.target == box(0, 0, .tall) && up.atStop)
        #expect(up.free.width == tall.width && up.free.height < tall.height && up.free.height > tall.height - HomeGrid.stopGive)
        let row = HomeArrangement(boxes: [("devices", box(0, 0, .wide))])
        let wide = HomeGrid.frame(for: box(0, 0, .wide)).size
        let left = try #require(row.resizePreview("devices", dragging: CGSize(width: -250, height: 0), supported: devices))
        #expect(left.target == box(0, 0, .wide) && left.atStop && left.free.width > wide.width - HomeGrid.stopGive)
        // Within its sizes there is no stop: a column pulled one row down is 1×3.
        let grown = HomeArrangement(boxes: [("devices", box(0, 0, .tall))], grid: HomeSize(columns: 3, rows: 3))
        let down = try #require(grown.resizePreview("devices", dragging: CGSize(width: 0, height: 97), supported: devices))
        #expect(down.target == box(0, 0, .tower) && !down.atStop)
    }

    /// Past the largest size that fits (here the grid's edge cuts off the banner), the box gives a few points and no
    /// more, and snaps to that largest size.
    @Test func aResizeStopsAtTheLargestSizeThatFits() throws {
        let home = HomeArrangement(boxes: [("claude", box(1, 0, .small))])
        let preview = try #require(home.resizePreview("claude", dragging: CGSize(width: 1000, height: 1000), supported: from(.small)))
        let largest = HomeGrid.frame(for: box(1, 0, .large)).size
        #expect(preview.target == box(1, 0, .large))
        #expect(preview.atStop)
        #expect(preview.free.width > largest.width && preview.free.width < largest.width + HomeGrid.stopGive)
        #expect(preview.free.height > largest.height && preview.free.height < largest.height + HomeGrid.stopGive)
        // Pulled a little past, it gives less than pulled.
        let near = try #require(home.resizePreview("claude", dragging: CGSize(width: 230, height: 0), supported: from(.small)))
        let wide = HomeGrid.frame(for: box(1, 0, .wide)).size
        #expect(near.atStop && near.free.width - wide.width < 10 && near.free.height == wide.height)
    }

    /// The smallest size is a stop too, axis by axis, at the module's smallest allowed width and height, not one cell.
    @Test func aResizeStopsAtTheSmallestOfferedSize() throws {
        let home = HomeArrangement(boxes: [("phones", box(0, 0, .large))])
        let large = HomeGrid.frame(for: box(0, 0, .large)).size
        let both = try #require(home.resizePreview("phones", dragging: CGSize(width: -300, height: -150), supported: from(.large)))
        #expect(both.target == box(0, 0, .large) && both.atStop)
        #expect(both.free.width < large.width && both.free.width > large.width - HomeGrid.stopGive)
        #expect(both.free.height < large.height && both.free.height > large.height - HomeGrid.stopGive)
        // Allowing a one-column size frees the width but not the height.
        let tall = HomeGrid.frame(for: box(0, 0, .tall)).size
        let narrow = try #require(home.resizePreview("phones", dragging: CGSize(width: -220, height: -150), supported: from(.tall)))
        #expect(narrow.target == box(0, 0, .tall))
        #expect(narrow.free.width == tall.width && narrow.free.height < tall.height && narrow.atStop)
        // Inside the stops: no stop.
        let free = try #require(home.resizePreview("phones", dragging: CGSize(width: -100, height: 0), supported: from(.tall)))
        #expect(!free.atStop && free.free.width == large.width - 100)
    }

    /// A target that would overlap another box is refused: shown so, its content stays at its own size, and releasing
    /// changes nothing.
    @Test func aResizeOntoAnotherBoxIsRefused() throws {
        let home = HomeArrangement(boxes: [("claude", box(0, 0, .small)), ("music", box(1, 0, .tall))])
        let sizes = from(.small)
        let preview = try #require(home.resizePreview("claude", dragging: CGSize(width: 150, height: 0), supported: sizes))
        #expect(preview.target == box(0, 0, .wide))
        #expect(!preview.allowed && preview.landing == box(0, 0, .small))
        #expect(home.resizing("claude", toward: preview.target.size, supported: sizes) == nil)
        // Back within its own cell, allowed again.
        #expect(try #require(home.resizePreview("claude", dragging: CGSize(width: 20, height: 0), supported: sizes)).allowed)
    }

    /// The tap at a stop: once on arriving, again only after leaving and coming back.
    @Test func theStopTapPlaysOncePerArrival() {
        var feedback = ResizeStopFeedback()
        var taps = 0
        for atStop in [false, true, true, true, false, false, true, true] {
            feedback.update(atStop: atStop) { taps += 1 }
        }
        #expect(taps == 2)
        // A new drag starting at a stop taps at once.
        var next = ResizeStopFeedback()
        next.update(atStop: true) { taps += 1 }
        #expect(taps == 3)
    }

    // MARK: Adding with room made

    private static let allSizes: [ModuleID: HomeSizes] = [
        "calendar": from(.small), "claudeAgents": from(.small), "nowPlaying": from(.small), "convert": from(.tall),
        "shelf": from(.small), "phones": from(.tall),
    ]

    @Test func aPickGoesInTheFirstFreeCell() throws {
        let room = today.removing("calendar")
        let added = try #require(room.adding("shelf", sizes: from(.small), makingRoomWith: Self.allSizes))
        #expect(added.box("shelf") == box(0, 0, .small) && added.grid == HomeGrid.standard)
    }

    @Test func aPickOnAFullGridAddsAColumnThenARow() throws {
        let added = try #require(today.adding("shelf", sizes: from(.small), makingRoomWith: Self.allSizes))
        #expect(added.grid == HomeSize(columns: 4, rows: 2) && added.box("shelf") == box(3, 0, .small))
        let wide = HomeArrangement(boxes: [
            ("calendar", box(0, 0, .small)), ("claudeAgents", box(0, 1, .small)), ("nowPlaying", box(1, 0, .tall)),
            ("convert", box(2, 0, .large)),
        ], grid: HomeSize(columns: 4, rows: 2))
        let lower = try #require(wide.adding("shelf", sizes: from(.small), makingRoomWith: Self.allSizes))
        #expect(lower.grid == HomeGrid.maximum && lower.box("shelf") == box(0, 2, .small))
        #expect(lower.isValid(sizes: Self.allSizes))
    }

    @Test func aPickOnTheLargestGridShrinksTheOthers() throws {
        // 4 × 3, every cell taken: two large boxes and four small ones.
        let packed = HomeArrangement(boxes: [
            ("nowPlaying", box(0, 0, .large)), ("convert", box(2, 0, .large)),
            ("calendar", box(0, 2, .small)), ("claudeAgents", box(1, 2, .small)), ("phones", box(2, 2, .wide)),
        ], grid: HomeGrid.maximum)
        var sizes = Self.allSizes
        sizes["phones"] = from(.wide)
        let added = try #require(packed.adding("shelf", sizes: from(.small), makingRoomWith: sizes))
        #expect(added.isValid(sizes: sizes.merging(["shelf": from(.small)]) { $1 }))
        #expect(added.box("shelf")?.size == .small)
        // Now Playing, the first of the largest, gave up cells; Convert kept its size.
        #expect(added.box("nowPlaying")?.size != .large && added.box("convert")?.size == .large)
    }

    @Test func aPickIsRefusedOnlyWhenEveryCellHoldsABoxAtItsSmallest() {
        let ids: [ModuleID] = (0..<12).map { ModuleID(rawValue: "m\($0)") }
        let full = HomeArrangement(
            boxes: ids.enumerated().map { ($1, box($0 % 4, $0 / 4, .small)) }, grid: HomeGrid.maximum
        )
        let sizes = Dictionary(uniqueKeysWithValues: ids.map { ($0, from(.small)) })
        #expect(full.adding("shelf", sizes: from(.small), makingRoomWith: sizes) == nil)
        // One box that can still shrink is enough.
        var roomy = full.removing(ids[10]).removing(ids[11])
        roomy = roomy.adding("phones", sizes: from(.wide), makingRoomWith: sizes)!
        #expect(roomy.box("phones") == box(2, 2, .wide))
        #expect(roomy.adding("shelf", sizes: from(.small), makingRoomWith: sizes.merging(["phones": from(.small)]) { $1 })?.box("shelf") != nil)
        #expect(today.adding("calendar", sizes: from(.small), makingRoomWith: Self.allSizes) == nil, "already on Home")
    }

    @Test func aGrownGridHasRoomForMore() throws {
        let grown = try #require(today.addingColumn()?.moving("convert", toColumn: 3, row: 0))
        #expect(grown.firstFreeSpot(for: from(.tall)) == box(2, 0, .tall))
        #expect(grown.resizing("convert", toward: .large, supported: from(.tall)) == grown, "the last column is the edge")
        let resized = try #require(grown.removing("nowPlaying").resizing("calendar", toward: .wide, supported: from(.small)))
        #expect(resized.box("calendar") == box(0, 0, .wide))
    }

    @Test func emptyColumnsAndRowsAreTrimmedDownToThreeByTwo() {
        // A column left empty at the right goes.
        let wide = HomeArrangement(boxes: [("calendar", box(0, 0, .small))], grid: HomeSize(columns: 4, rows: 3))
        #expect(wide.trimmed() == HomeArrangement(boxes: [("calendar", box(0, 0, .small))]))
        // One left empty inside closes up: the boxes past it move back.
        let gap = HomeArrangement(
            boxes: [("calendar", box(0, 0, .small)), ("convert", box(2, 0, .tall)), ("nowPlaying", box(3, 0, .tall))],
            tabs: ["shelf"], grid: HomeSize(columns: 4, rows: 2)
        )
        let closed = gap.trimmed()
        #expect(closed.grid == HomeGrid.standard)
        #expect(closed.box("calendar") == box(0, 0, .small) && closed.box("convert") == box(1, 0, .tall)
            && closed.box("nowPlaying") == box(2, 0, .tall) && closed.entry("shelf")?.box == nil)
        // A row too.
        let tall = HomeArrangement(boxes: [("calendar", box(0, 2, .small))], grid: HomeSize(columns: 3, rows: 3))
        #expect(tall.trimmed().box("calendar") == box(0, 1, .small) && tall.trimmed().grid == HomeGrid.standard)
        // The standard grid keeps its gaps, and a full grown grid stays.
        #expect(HomeArrangement(boxes: [("convert", box(2, 0, .tall))]).trimmed().box("convert") == box(2, 0, .tall))
        let full = HomeArrangement(boxes: [("phones", box(0, 0, .large)), ("convert", box(2, 0, .tall)), ("nowPlaying", box(3, 0, .tall))],
                                   grid: HomeSize(columns: 4, rows: 2))
        #expect(full.trimmed() == full)
    }

    @Test func theGridIsKeptWhenResolvingAndSaving() {
        let grown = HomeArrangement(boxes: [("calendar", box(3, 0, .small))], grid: HomeSize(columns: 4, rows: 2))
        let resolved = grown.resolved(for: [HomeArrangement.Module(id: "calendar", sizes: from(.small))])
        #expect(resolved.grid == grown.grid && resolved.box("calendar") == box(3, 0, .small))
        // A module that is off keeps its entry, but not a box the trimmed grid no longer has.
        let stored = HomeArrangement(boxes: [("calendar", box(0, 0, .small)), ("shelf", box(3, 1, .small))], grid: HomeSize(columns: 4, rows: 2))
        let saved = HomeArrangement(boxes: [("calendar", box(0, 0, .small))]).keeping(othersFrom: stored)
        #expect(saved.grid == HomeGrid.standard && saved.entry("shelf") != nil && saved.box("shelf") == nil)
    }

    @Test func theGrownPanelGrowsByWholeCells() {
        #expect(PanelLayout.expandedSize(for: .full) == PanelLayout.expandedSize)
        #expect(PanelLayout.pageSize(for: .full) == PanelLayout.pageSize)
        #expect(PanelLayout.expandedSize(for: HomeGrid.maximum) == CGSize(width: 680 + 220, height: 204 + 97))
        #expect(HomeGrid.frame(for: box(3, 2, .small)) == CGRect(x: 661, y: 194, width: 210, height: 87))
        // A drag may reach as far as the grid it is given.
        #expect(HomeGrid.snappedCell(origin: CGPoint(x: 661, y: 0), size: .small) == (2, 0))
        #expect(HomeGrid.snappedCell(origin: CGPoint(x: 661, y: 194), size: .small, grid: HomeGrid.maximum) == (3, 2))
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
