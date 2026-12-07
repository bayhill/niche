import CoreGraphics
import SwiftUI

/// The size of a box on Home, in whole cells: any span from 1×1 up to the grid (`HomeGrid.maximum` at most). Also the
/// size of Home's grid itself. Stored as its columns and rows.
public struct HomeSize: Hashable, Codable, Sendable, CustomStringConvertible {
    public var columns: Int
    public var rows: Int

    public init(columns: Int, rows: Int) { self.columns = columns; self.rows = rows }

    /// One cell: the leading column's top or bottom card today.
    public static let small = HomeSize(columns: 1, rows: 1)
    /// One column, both rows of the standard grid.
    public static let tall = HomeSize(columns: 1, rows: 2)
    /// Two columns, one row.
    public static let wide = HomeSize(columns: 2, rows: 1)
    /// Two columns, both rows.
    public static let large = HomeSize(columns: 2, rows: 2)
    /// One column, three rows: only in a grid grown to three rows.
    public static let tower = HomeSize(columns: 1, rows: 3)
    /// The standard grid's width, one row.
    public static let banner = HomeSize(columns: 3, rows: 1)
    /// The standard grid: the size a tab's page gets unless Home grew past it (`HomeGrid.tabGrid(forHome:)`).
    public static let full = HomeSize(columns: 3, rows: 2)

    public var area: Int { columns * rows }
    public var description: String { "\(columns)×\(rows)" }

    /// At least as many columns and as many rows as `other`.
    public func covers(_ other: HomeSize) -> Bool { columns >= other.columns && rows >= other.rows }

    /// Every span from 1×1 up to `limit`, smallest first (`ascending`).
    public static func spans(upTo limit: HomeSize) -> [HomeSize] {
        guard limit.columns >= 1, limit.rows >= 1 else { return [] }
        return (1...limit.rows).flatMap { rows in (1...limit.columns).map { HomeSize(columns: $0, rows: rows) } }
            .sorted(by: ascending)
    }

    /// Smallest first: by area, then the shorter one.
    public static func ascending(_ a: HomeSize, _ b: HomeSize) -> Bool { (a.area, a.rows, a.columns) < (b.area, b.rows, b.columns) }
}

/// The sizes a widget can have on Home: every span that is at least as large, in both directions, as one of its
/// smallest sizes (`minimums`), up to the grid. A widget is never offered a size by name; it draws whatever span it
/// gets, from its layout for the shape (`HomeFit`) given the room.
public struct HomeSizes: Sendable, Equatable {
    /// The smallest sizes, none covering another, smallest first. Empty: never on Home.
    public let minimums: [HomeSize]

    /// - Parameter minimums: the sizes below which the widget's view does not work. Any that covers another is
    ///   dropped, since the smaller one already allows it.
    public init(minimums: [HomeSize]) {
        let valid = Set(minimums.filter { $0.columns >= 1 && $0.rows >= 1 })
        self.minimums = valid.filter { size in !valid.contains { $0 != size && size.covers($0) } }.sorted(by: HomeSize.ascending)
    }

    public init(minimum: HomeSize) { self.init(minimums: [minimum]) }

    /// None: the module is never on Home.
    public static let none = HomeSizes(minimums: [])

    public var isEmpty: Bool { minimums.isEmpty }

    /// Whether a box of `size` is allowed: it covers one of the minimums.
    public func allows(_ size: HomeSize) -> Bool { minimums.contains { size.covers($0) } }

    /// Every allowed span that fits in `limit` (a grid, or the room from a box's top-left cell), smallest first.
    public func spans(upTo limit: HomeSize) -> [HomeSize] { HomeSize.spans(upTo: limit).filter(allows) }
}

/// Which layout a widget draws for the size it got (`\.homeBoxSize`): the five shapes a size can have. Total over every
/// span: each shape is a lower bound, and a span gets the largest shape it covers, its layout given the extra room
/// (a list shows more whole rows, never added data).
public enum HomeFit: Sendable, Equatable {
    /// 1×1: the newest or next thing, at most one action.
    case small
    /// One row, two or more columns.
    case strip
    /// One column, two or more rows.
    case column
    /// Two or more columns and rows, on Home.
    case large
    /// The feature's own tab (`nil`); with `fullIsPage`, also a box at least as large as today's tab page (3×2).
    case page

    public init(_ size: HomeSize?) {
        self.init(size, fullIsPage: false)
    }

    /// - Parameter fullIsPage: a box covering 3×2, the size of today's tab page (`HomeSize.full`), is `.page` too, for a
    ///   feature whose page is what it wants to draw there; otherwise it is `.large`, like 2×2.
    public init(_ size: HomeSize?, fullIsPage: Bool) {
        guard let size, !(fullIsPage && size.covers(.full)) else { self = .page; return }
        switch (size.columns > 1, size.rows > 1) {
        case (false, false): self = .small
        case (true, false): self = .strip
        case (false, true): self = .column
        case (true, true): self = .large
        }
    }
}

/// One cell of Home's grid.
public struct HomeCell: Hashable, Sendable {
    public var column: Int
    public var row: Int
    public init(column: Int, row: Int) { self.column = column; self.row = row }
}

/// A rectangle of whole cells on Home: its top-left cell and its size.
public struct HomeBox: Hashable, Codable, Sendable, CustomStringConvertible {
    public var column: Int
    public var row: Int
    public var size: HomeSize

    public init(column: Int, row: Int, size: HomeSize) { self.column = column; self.row = row; self.size = size }

    public var columns: Range<Int> { column..<(column + size.columns) }
    public var rows: Range<Int> { row..<(row + size.rows) }

    /// The cells it covers, row by row.
    public var cells: [HomeCell] { rows.flatMap { row in columns.map { HomeCell(column: $0, row: row) } } }

    /// Whether it lies wholly inside a grid of `grid` cells.
    public func isInBounds(_ grid: HomeSize) -> Bool {
        column >= 0 && row >= 0 && column + size.columns <= grid.columns && row + size.rows <= grid.rows
            && size.columns >= 1 && size.rows >= 1
    }

    public func overlaps(_ other: HomeBox) -> Bool { columns.overlaps(other.columns) && rows.overlaps(other.rows) }
    public func contains(_ other: HomeBox) -> Bool {
        other.column >= column && other.row >= row && other.columns.upperBound <= columns.upperBound
            && other.rows.upperBound <= rows.upperBound
    }

    public var description: String { "\(size) at \(column),\(row)" }
}

/// The grid's sizes and its geometry inside `PanelLayout.pageSize(for:)`.
public enum HomeGrid {
    /// The grid an arrangement has unless columns or rows were added: today's Home.
    public static let standard = HomeSize.full
    /// The most columns and rows Home can have. Four columns make the panel 898 pt wide, which fits the narrowest
    /// display a notched Mac offers (1024 pt, a 13-inch MacBook Air at its largest text) with room for its rounded
    /// ears; a fifth would not (1118 pt). Three rows make it 301 pt tall below the band, under half of that display.
    public static let maximum = HomeSize(columns: 4, rows: 3)

    /// The grid `grid` asks for, kept between `standard` and `maximum`.
    public static func clamped(_ grid: HomeSize) -> HomeSize {
        HomeSize(
            columns: min(max(grid.columns, standard.columns), maximum.columns),
            rows: min(max(grid.rows, standard.rows), maximum.rows)
        )
    }

    /// The grid a tab's page is sized for while Home's grid is `home` (`nil`: never arranged): Home's own wherever it
    /// is larger than `standard`, column by column and row by row, so a tab is never smaller than today's and opening
    /// one never resizes a panel Home grew. The same as the expanded panel's grid on Home (`clamped`).
    public static func tabGrid(forHome home: HomeSize?) -> HomeSize { clamped(home ?? standard) }

    /// Where the grid's first column starts: the three columns of today's Home are centred, 650 pt in 652, and a
    /// grown page grows by whole cells, so the inset never changes.
    public static var inset: CGFloat {
        ((PanelLayout.pageSize.width - PanelLayout.boxSize(for: standard).width) / 2).rounded(.down)
    }

    /// Where a box sits in its page.
    public static func frame(for box: HomeBox) -> CGRect {
        let size = PanelLayout.boxSize(for: box.size)
        return CGRect(
            x: inset + CGFloat(box.column) * pitch.width, y: CGFloat(box.row) * pitch.height,
            width: size.width, height: size.height
        )
    }

    /// The distance from one cell to the next, gap included.
    public static var pitch: CGSize {
        CGSize(width: PanelLayout.cellSize.width + PanelLayout.gap, height: PanelLayout.cellSize.height + PanelLayout.gap)
    }
}

public extension DashboardSlot {
    /// Where this slot's card sits in the grid: today's Home, cell for cell.
    var homeBox: HomeBox {
        switch self {
        case .leadingTop: HomeBox(column: 0, row: 0, size: .small)
        case .leadingBottom: HomeBox(column: 0, row: 1, size: .small)
        case .center: HomeBox(column: 1, row: 0, size: .tall)
        case .trailing: HomeBox(column: 2, row: 0, size: .tall)
        }
    }
}

public extension PanelPlacement {
    /// The box a `.dashboard` placement has on Home when nothing else was chosen; `nil` for a page or hidden.
    var defaultHomeBox: HomeBox? {
        if case .dashboard(let slot) = self { return slot.homeBox }
        return nil
    }

    /// Sizes a module allows on Home when it does not say: from its own card's size up, or from the whole standard
    /// grid up for a page.
    var defaultHomeSizes: HomeSizes {
        switch self {
        case .dashboard(let slot): HomeSizes(minimum: slot.homeBox.size)
        case .page: HomeSizes(minimum: .full)
        case .hidden: .none
        }
    }
}

public extension EnvironmentValues {
    /// The size of the Home box a module's `panelView()` is drawn in; `nil` on its own tab, which is
    /// `PanelLayout.pageSize(for:)` the tab's grid (`tabGrid`).
    @Entry var homeBoxSize: HomeSize? = nil
    /// The grid a module's own tab is drawn for (`HomeGrid.tabGrid(forHome:)`): its page is `PanelLayout.pageSize(for:)`
    /// it. `HomeGrid.standard` unless Home grew past it. Read only where `homeBoxSize` is `nil`; a Home box has its own
    /// size whatever the grid around it.
    @Entry var tabGrid: HomeSize = HomeGrid.standard
}

public extension PanelLayout {
    /// The room a module's `panelView()` has: its Home box (`box`, from `\.homeBoxSize`) or, on its own tab (`nil`),
    /// the page for the tab's grid (`\.tabGrid`).
    static func roomSize(box: HomeSize?, tabGrid: HomeSize) -> CGSize {
        box.map(boxSize(for:)) ?? pageSize(for: tabGrid)
    }
}
