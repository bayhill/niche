import CoreGraphics
import SwiftUI

/// The size of a box on Home, in whole cells: any span from 1×1 up to the grid (`HomeGrid.maximum` at most). Also the
/// size of the grid itself (`HomeArrangement.grid`). Stored as its columns and rows.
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
    /// Two columns, both rows: the wide card today.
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

    /// The top-left cell nearest to where a box of `size` is being dragged (its top-left corner at `origin`), kept so
    /// the whole box stays in a grid of `grid` cells.
    public static func snappedCell(origin: CGPoint, size: HomeSize, grid: HomeSize = standard) -> (column: Int, row: Int) {
        let column = Int(((origin.x - inset) / pitch.width).rounded())
        let row = Int((origin.y / pitch.height).rounded())
        return (
            min(max(column, 0), max(0, grid.columns - size.columns)), min(max(row, 0), max(0, grid.rows - size.rows))
        )
    }

    /// The whole number of cells nearest to a box being resized to `size` points, at least 1×1 (not clamped to the
    /// grid: `HomeArrangement.resizing` does that).
    public static func snappedSize(_ size: CGSize) -> HomeSize {
        HomeSize(
            columns: max(1, Int(((size.width + PanelLayout.gap) / pitch.width).rounded())),
            rows: max(1, Int(((size.height + PanelLayout.gap) / pitch.height).rounded()))
        )
    }

    /// How far, at most, a box being resized gives past its smallest or largest size before springing back.
    public static let stopGive: CGFloat = 6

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
        case .wide: HomeBox(column: 1, row: 0, size: .large)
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

/// A resize drag in progress (`HomeArrangement.resizePreview`).
public struct HomeResizePreview: Equatable, Sendable {
    /// The box's size following the pointer, in points, between the smallest and largest sizes the module allows
    /// there, axis by axis (the grid's edges included), with a little give past them.
    public var free: CGSize
    /// Where the box would go on release: from the same top-left cell, the allowed size nearest to `free`.
    public var target: HomeBox
    /// `false` when `target` would overlap another box: release changes nothing.
    public var allowed: Bool
    /// Pulled past the smallest or largest size it can have: the box gives a little and goes no further.
    public var atStop: Bool
    /// The box as it is on release: `target` when allowed, else where it is now. The widget's content is drawn at
    /// this size while the corner is dragged, so it shows what letting go will show.
    public var landing: HomeBox
}

/// The tap felt when a resize reaches a stop: once on arriving, not again until the box has left it.
public struct ResizeStopFeedback: Sendable {
    private var atStop = false
    public init() {}
    /// Calls `perform` when `atStop` is newly true.
    public mutating func update(atStop: Bool, perform: () -> Void) {
        if atStop, !self.atStop { perform() }
        self.atStop = atStop
    }
}

/// The tap felt as a box being moved snaps to a new place: once for each place, and none on picking it up. Over a
/// place it is refused it stays silent, and coming back from there to the place it last had is not a new one.
public struct MoveSnapFeedback: Sendable {
    private var landing: HomeBox
    /// - Parameter start: where the box is when it is picked up.
    public init(at start: HomeBox) { landing = start }
    /// Calls `perform` when `landing`, where the box would go if let go now (`nil`: refused), is a new place.
    public mutating func update(landing: HomeBox?, perform: () -> Void) {
        guard let landing, landing != self.landing else { return }
        self.landing = landing
        perform()
    }
}

/// What the user chose for Home: for each module, a box of cells or not on Home. Every module that is switched on has
/// a tab of its own either way; Home is an extra. A module that is switched off is off through `CoreSettings`, as
/// anywhere else, and so neither on Home nor a tab; its entry is kept for when it comes back.
///
/// Pure: every edit returns a new arrangement, or `nil` when the edit is refused, and never touches the store.
public struct HomeArrangement: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var id: ModuleID
        /// `nil`: not on Home (its tab is all it has). Arrangements stored when this meant "a tab instead" read the same.
        public var box: HomeBox?
        public init(id: ModuleID, box: HomeBox?) { self.id = id; self.box = box }
    }

    /// What resolving needs to know about a module that is switched on.
    public struct Module: Sendable, Equatable {
        public var id: ModuleID
        /// Its box when the arrangement says nothing about it (a dashboard card's slot), else `nil`.
        public var defaultBox: HomeBox?
        /// The sizes it allows on Home. Empty: never on Home.
        public var sizes: HomeSizes
        public init(id: ModuleID, defaultBox: HomeBox? = nil, sizes: HomeSizes) {
            self.id = id; self.defaultBox = defaultBox; self.sizes = sizes
        }
    }

    public var entries: [Entry]
    /// Columns and rows added past the standard grid; `nil` for the standard grid, which arrangements stored before
    /// the grid could grow also read as. Kept `nil` for 3×2, so two arrangements with the same grid compare equal.
    private var addedGrid: HomeSize?

    /// The grid's size: `HomeGrid.standard` unless columns or rows were added, never past `HomeGrid.maximum`.
    public var grid: HomeSize {
        get { addedGrid.map(HomeGrid.clamped) ?? HomeGrid.standard }
        set {
            let grid = HomeGrid.clamped(newValue)
            addedGrid = grid == HomeGrid.standard ? nil : grid
        }
    }

    public init(entries: [Entry] = [], grid: HomeSize = HomeGrid.standard) {
        self.entries = entries
        self.grid = grid
    }

    /// Boxes, then modules not on Home (`tabs`: they have their tab alone), each in the order given.
    public init(boxes: [(ModuleID, HomeBox)], tabs: [ModuleID] = [], grid: HomeSize = HomeGrid.standard) {
        self.init(entries: boxes.map { Entry(id: $0.0, box: $0.1) } + tabs.map { Entry(id: $0, box: nil) }, grid: grid)
    }

    private enum CodingKeys: String, CodingKey { case entries, grid }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            entries: try container.decode([Entry].self, forKey: .entries),
            grid: try container.decodeIfPresent(HomeSize.self, forKey: .grid) ?? HomeGrid.standard
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(entries, forKey: .entries)
        try container.encodeIfPresent(addedGrid, forKey: .grid)
    }

    public func entry(_ id: ModuleID) -> Entry? { entries.first { $0.id == id } }
    public func box(_ id: ModuleID) -> HomeBox? { entry(id)?.box }
    public var boxes: [(id: ModuleID, box: HomeBox)] { entries.compactMap { e in e.box.map { (e.id, $0) } } }
    public var onHome: [ModuleID] { entries.filter { $0.box != nil }.map(\.id) }

    // MARK: Resolving

    /// The arrangement as it is drawn, for the modules that are switched on (in module order), every one explicit:
    /// a box or not on Home, in the same grid. Entries for modules not given (removed from the app, or off) are left out. A box that is out of
    /// bounds, of a size the module does not allow, or overlapping one kept for a module earlier in module order is
    /// dropped. A module the arrangement does not name, or whose box was dropped, gets its default box if those cells
    /// are free, else none.
    public func resolved(for modules: [Module]) -> HomeArrangement {
        var kept: [ModuleID: HomeBox] = [:]
        func fits(_ box: HomeBox, _ module: Module) -> Bool {
            box.isInBounds(grid) && module.sizes.allows(box.size) && !kept.values.contains { $0.overlaps(box) }
        }
        // Settled: off Home by choice, or a box that was kept. A box that was dropped falls back like no entry at all.
        var settled: Set<ModuleID> = []
        for module in modules {
            guard let entry = entry(module.id) else { continue }
            if let box = entry.box {
                guard fits(box, module) else { continue }
                kept[module.id] = box
            }
            settled.insert(module.id)
        }
        for module in modules where !settled.contains(module.id) {
            if let box = module.defaultBox, fits(box, module) { kept[module.id] = box }
        }
        return HomeArrangement(entries: modules.map { Entry(id: $0.id, box: kept[$0.id]) }, grid: grid)
    }

    /// Whether every box is in bounds, of a size its module allows, and clear of every other box.
    public func isValid(sizes: [ModuleID: HomeSizes]) -> Bool {
        let placed = boxes
        for (index, item) in placed.enumerated() {
            guard item.box.isInBounds(grid), sizes[item.id]?.allows(item.box.size) == true else { return false }
            if placed[(index + 1)...].contains(where: { $0.box.overlaps(item.box) }) { return false }
        }
        return Set(entries.map(\.id)).count == entries.count
    }

    /// Where each box sits in its page.
    public func frames() -> [ModuleID: CGRect] {
        Dictionary(boxes.map { ($0.id, HomeGrid.frame(for: $0.box)) }, uniquingKeysWith: { first, _ in first })
    }

    /// For saving an edit of `self` (explicit for the modules that are on): the entries of modules that are not part
    /// of it are carried over from `stored`, off Home when their box would now overlap one or lie outside the grid.
    public func keeping(othersFrom stored: HomeArrangement?) -> HomeArrangement {
        guard let stored else { return self }
        let mine = Set(entries.map(\.id))
        var result = self
        for entry in stored.entries where !mine.contains(entry.id) && !result.entries.contains(where: { $0.id == entry.id }) {
            var carried = entry
            if let box = entry.box, !box.isInBounds(grid) || result.boxes.contains(where: { $0.box.overlaps(box) }) {
                carried.box = nil
            }
            result.entries.append(carried)
        }
        return result
    }

    // MARK: Editing

    /// Moves a box so its top-left cell is (`column`, `row`). Boxes it lands on move into the cells it freed (its old
    /// cells that its new place does not cover): together by the smallest shift that fits them all, keeping their places
    /// relative to each other; failing that, one by one, each as close to where it was as the others allow. Refused
    /// when they cannot all fit there. Moving to where it already is changes nothing.
    ///
    /// When they cannot, and the box landed on exactly one other, the two swap (`swapping`), so a small box dropped on
    /// a large one does what the large one dropped on the small one does.
    public func moving(_ id: ModuleID, toColumn column: Int, row: Int) -> HomeArrangement? {
        guard let from = box(id) else { return nil }
        let to = HomeBox(column: column, row: row, size: from.size)
        guard to.isInBounds(grid) else { return nil }
        if to == from { return self }
        let landedOn = boxes.filter { $0.id != id && $0.box.overlaps(to) }
        if landedOn.isEmpty { return replacing([id: to]) }
        let freed = Set(from.cells).subtracting(to.cells)
        if let placed = Self.place(landedOn, in: freed, grid: grid) {
            return replacing(placed.merging([id: to]) { _, new in new })
        }
        guard landedOn.count == 1 else { return nil }
        return swapping(id, from: from, with: landedOn[0].id, droppedAt: to)
    }

    /// The arrangement a box dragged `translation` points from its place makes if let go now: moved to the nearest
    /// cell that keeps it in the grid (`HomeGrid.snappedCell`) by `moving(_:toColumn:row:)`. What is shown while
    /// dragging and what a drop does are this one answer.
    public func moving(_ id: ModuleID, draggedBy translation: CGSize) -> HomeArrangement? {
        guard let from = box(id) else { return nil }
        let origin = HomeGrid.frame(for: from).origin
        let cell = HomeGrid.snappedCell(
            origin: CGPoint(x: origin.x + translation.width, y: origin.y + translation.height), size: from.size, grid: grid
        )
        return moving(id, toColumn: cell.column, row: cell.row)
    }

    /// The box `id` (from `from`) dropped at `drop` on `other`, which goes where `id` came from; each keeps its size.
    /// Best, the two fill exactly the cells they had together; failing that, `other` goes to the free place nearest
    /// `id`'s old one. Among the places `id` can take inside the two boxes' bounds, the one nearest the drop wins, so
    /// letting go over one half of a larger box or the other decides which side the small one ends up. `nil` when no
    /// place works.
    private func swapping(_ id: ModuleID, from: HomeBox, with other: ModuleID, droppedAt drop: HomeBox) -> HomeArrangement? {
        guard let theirs = box(other) else { return nil }
        let union = Set(from.cells).union(theirs.cells)
        let bounds = (
            columns: min(from.column, theirs.column)...max(from.columns.upperBound, theirs.columns.upperBound) - 1,
            rows: min(from.row, theirs.row)...max(from.rows.upperBound, theirs.rows.upperBound) - 1
        )
        let rest = boxes.filter { $0.id != id && $0.id != other }.map(\.box)
        func free(_ box: HomeBox, besides: HomeBox? = nil) -> Bool {
            box.isInBounds(grid) && !rest.contains { $0.overlaps(box) } && besides.map { !$0.overlaps(box) } != false
        }
        func distance(_ a: HomeBox, _ b: HomeBox) -> Int { abs(a.column - b.column) + abs(a.row - b.row) }
        // Where the moved box can go: inside the two boxes' bounds, never back where it was.
        var mine: [HomeBox] = []
        for row in bounds.rows {
            for column in bounds.columns {
                let box = HomeBox(column: column, row: row, size: from.size)
                if box != from, free(box) { mine.append(box) }
            }
        }
        mine.sort { a, b in
            let da = distance(a, drop), db = distance(b, drop)
            return da != db ? da < db : (a.row, a.column) < (b.row, b.column)
        }
        // Where the other can go, nearest the moved box's old place first, then nearest its own.
        var places: [HomeBox] = []
        for row in 0..<grid.rows {
            for column in 0..<grid.columns { places.append(HomeBox(column: column, row: row, size: theirs.size)) }
        }
        places.sort { a, b in
            let fa = distance(a, from), fb = distance(b, from)
            if fa != fb { return fa < fb }
            let ta = distance(a, theirs), tb = distance(b, theirs)
            return ta != tb ? ta < tb : (a.row, a.column) < (b.row, b.column)
        }
        // Exactly the cells they had together.
        for moved in mine {
            for place in places where free(place, besides: moved) && Set(moved.cells).union(place.cells) == union {
                return replacing([id: moved, other: place])
            }
        }
        // Else anywhere free.
        for moved in mine {
            if let place = places.first(where: { free($0, besides: moved) }) { return replacing([id: moved, other: place]) }
        }
        return nil
    }

    /// With an empty column added at the right; `nil` at `HomeGrid.maximum`'s columns.
    public func addingColumn() -> HomeArrangement? {
        guard grid.columns < HomeGrid.maximum.columns else { return nil }
        var result = self
        result.grid.columns += 1
        return result
    }

    /// With an empty column added at the left, every box moved one column right; `nil` at `HomeGrid.maximum`'s
    /// columns. Boxes kept for modules that are off move too, so they keep their places beside the others.
    public func addingColumnAtLeft() -> HomeArrangement? {
        guard var result = addingColumn() else { return nil }
        for index in result.entries.indices where result.entries[index].box != nil {
            result.entries[index].box?.column += 1
        }
        return result
    }

    /// With an empty row added at the bottom; `nil` at `HomeGrid.maximum`'s rows.
    public func addingRow() -> HomeArrangement? {
        guard grid.rows < HomeGrid.maximum.rows else { return nil }
        var result = self
        result.grid.rows += 1
        return result
    }

    /// Puts `items` into `cells`, every box wholly inside them and clear of the others; `nil` when they do not fit.
    static func place(_ items: [(id: ModuleID, box: HomeBox)], in cells: Set<HomeCell>, grid: HomeSize) -> [ModuleID: HomeBox]? {
        guard items.map(\.box.size.area).reduce(0, +) <= cells.count else { return nil }
        func fits(_ box: HomeBox) -> Bool { box.isInBounds(grid) && Set(box.cells).isSubset(of: cells) }
        // Together: the smallest shift (fewest cells, then leftmost, then topmost) that fits them all.
        var shifts: [(dx: Int, dy: Int)] = []
        for dx in -grid.columns...grid.columns {
            for dy in -grid.rows...grid.rows { shifts.append((dx, dy)) }
        }
        shifts.sort { a, b in
            let da = abs(a.dx) + abs(a.dy), db = abs(b.dx) + abs(b.dy)
            return da != db ? da < db : (a.dx, a.dy) < (b.dx, b.dy)
        }
        for (dx, dy) in shifts {
            let shifted = items.map { ($0.id, HomeBox(column: $0.box.column + dx, row: $0.box.row + dy, size: $0.box.size)) }
            if shifted.allSatisfy({ fits($0.1) }) { return Dictionary(uniqueKeysWithValues: shifted) }
        }
        // One by one: every way of placing them, the one moving them least in all. Each box tries the places nearest
        // to its own first, so the first way found is already close and the rest are cut short.
        var best: (cost: Int, boxes: [ModuleID: HomeBox])?
        let options: [[(box: HomeBox, moved: Int)]] = items.map { item in
            var boxes: [(box: HomeBox, moved: Int)] = []
            for row in 0..<grid.rows {
                for column in 0..<grid.columns {
                    let box = HomeBox(column: column, row: row, size: item.box.size)
                    if fits(box) { boxes.append((box, abs(column - item.box.column) + abs(row - item.box.row))) }
                }
            }
            return boxes.sorted { $0.moved < $1.moved }
        }
        func search(_ index: Int, _ taken: Set<HomeCell>, _ placed: [ModuleID: HomeBox], _ cost: Int) {
            if let best, cost >= best.cost { return }
            guard index < items.count else { best = (cost, placed); return }
            for option in options[index] where taken.isDisjoint(with: option.box.cells) {
                var next = placed
                next[items[index].id] = option.box
                search(index + 1, taken.union(option.box.cells), next, cost + option.moved)
            }
        }
        search(0, [], [:], 0)
        return best?.boxes
    }

    /// Resizes a box from its top-left cell toward `target`: clamped to the grid, then to the allowed size nearest
    /// to it (fewest cells away, then nearest the box's own size, then the smaller). Refused when that size would
    /// overlap another box.
    public func resizing(_ id: ModuleID, toward target: HomeSize, supported: HomeSizes) -> HomeArrangement? {
        guard let from = box(id), let to = snappedResize(from, toward: target, supported: supported) else { return nil }
        if to == from { return self }
        if collides(id, to) { return nil }
        return replacing([id: to])
    }

    /// What a resize drag shows while the corner of `id`'s box is `translation` points from where it was grabbed:
    /// the box's free size, following the pointer, and the box it would snap to on release. `nil` when `id` has no box
    /// or allows no size that fits from its top-left cell.
    ///
    /// The free size stops, axis by axis, at the smallest and largest sizes the module allows that fit there (its
    /// minimums, and the grid's edges), and on an axis where the pointer is short of the size it snaps to; past a stop
    /// it gives only `HomeGrid.stopGive` points, less the further it is pulled. Between the stops it snaps to every
    /// allowed span.
    public func resizePreview(_ id: ModuleID, dragging translation: CGSize, supported: HomeSizes) -> HomeResizePreview? {
        guard let from = box(id) else { return nil }
        let fitting = supported.spans(upTo: room(from))
        guard !fitting.isEmpty else { return nil }
        func points(_ columns: Int, _ rows: Int) -> CGSize {
            HomeGrid.frame(for: HomeBox(column: from.column, row: from.row, size: HomeSize(columns: columns, rows: rows))).size
        }
        let lower = points(fitting.map(\.columns).min()!, fitting.map(\.rows).min()!)
        let upper = points(fitting.map(\.columns).max()!, fitting.map(\.rows).max()!)
        let start = HomeGrid.frame(for: from).size
        let raw = CGSize(width: start.width + translation.width, height: start.height + translation.height)
        var width = Self.stopped(raw.width, lower.width, upper.width)
        var height = Self.stopped(raw.height, lower.height, upper.height)
        let snapped = HomeGrid.snappedSize(CGSize(width: width.held, height: height.held))
        guard let target = snappedResize(from, toward: snapped, supported: supported) else { return nil }
        // A module with more than one smallest size (Test devices: 2×1 or 1×2) can be short of all of them on one axis
        // only: there the target is larger than the pointer, and that axis stops at the target.
        let reached = points(target.size.columns, target.size.rows)
        if target.size.columns > snapped.columns { width = Self.stopped(raw.width, reached.width, upper.width) }
        if target.size.rows > snapped.rows { height = Self.stopped(raw.height, reached.height, upper.height) }
        let allowed = target == from || !collides(id, target)
        return HomeResizePreview(
            free: CGSize(width: width.shown, height: height.shown), target: target,
            allowed: allowed, atStop: width.past || height.past, landing: allowed ? target : from
        )
    }

    /// One axis of a resize drag: `raw` held between the stops, shown with a little give past them.
    private static func stopped(_ raw: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> (held: CGFloat, shown: CGFloat, past: Bool) {
        let give = HomeGrid.stopGive
        func resisted(_ distance: CGFloat) -> CGFloat { give * distance / (distance + give) }
        if raw < lower { return (lower, lower - resisted(lower - raw), true) }
        if raw > upper { return (upper, upper + resisted(raw - upper), true) }
        return (raw, raw, false)
    }

    /// The largest span a box can have from `box`'s top-left cell: to the grid's right and bottom edges.
    public func room(_ box: HomeBox) -> HomeSize {
        HomeSize(columns: grid.columns - box.column, rows: grid.rows - box.row)
    }

    /// `from` resized from its top-left cell toward `target`, clamped to the grid, to the allowed size nearest to it
    /// (fewest cells away; then nearest the box's own size, so a box that cannot be one cell, pulled toward one, keeps
    /// its shape rather than turning on its side; then the smaller), wherever the other boxes are.
    private func snappedResize(_ from: HomeBox, toward target: HomeSize, supported: HomeSizes) -> HomeBox? {
        let room = room(from)
        let clamped = HomeSize(
            columns: min(max(target.columns, 1), room.columns),
            rows: min(max(target.rows, 1), room.rows)
        )
        func cells(_ a: HomeSize, _ b: HomeSize) -> Int { abs(a.columns - b.columns) + abs(a.rows - b.rows) }
        guard let size = supported.spans(upTo: room).min(by: { a, b in
            let (ta, tb) = (cells(a, clamped), cells(b, clamped))
            if ta != tb { return ta < tb }
            let (oa, ob) = (cells(a, from.size), cells(b, from.size))
            return oa != ob ? oa < ob : HomeSize.ascending(a, b)
        }) else { return nil }
        return HomeBox(column: from.column, row: from.row, size: size)
    }

    private func collides(_ id: ModuleID, _ box: HomeBox) -> Bool {
        boxes.contains { $0.id != id && $0.box.overlaps(box) }
    }

    /// Takes a box off Home; the module keeps the tab it always has.
    public func removing(_ id: ModuleID) -> HomeArrangement {
        var result = self
        if let index = result.entries.firstIndex(where: { $0.id == id }) {
            result.entries[index].box = nil
        } else {
            result.entries.append(Entry(id: id, box: nil))
        }
        return result
    }

    /// Puts a module on Home at the smallest size it allows that fits, in the first free spot (row by row, from the
    /// top left). `nil` when it fits nowhere, or is already on Home.
    public func adding(_ id: ModuleID, sizes: HomeSizes) -> HomeArrangement? {
        guard box(id) == nil, let spot = firstFreeSpot(for: sizes) else { return nil }
        var result = self
        if let index = result.entries.firstIndex(where: { $0.id == id }) {
            result.entries[index].box = spot
        } else {
            result.entries.append(Entry(id: id, box: spot))
        }
        return result
    }

    /// Puts a module on Home, making room for it when there is none: at the smallest size it allows in the first free
    /// spot; failing that, in a column added at the right while the grid is under `HomeGrid.maximum`'s columns, then
    /// a row added at the bottom; failing that, with the other boxes shrunk toward the smallest sizes they allow
    /// (`others`), the largest first, and moved as little as they can be to clear a spot. `nil` only when even
    /// that leaves no room, or the module is already on Home.
    public func adding(_ id: ModuleID, sizes: HomeSizes, makingRoomWith others: [ModuleID: HomeSizes]) -> HomeArrangement? {
        guard box(id) == nil, !sizes.isEmpty else { return nil }
        var grown = self
        while true {
            if let added = grown.adding(id, sizes: sizes) { return added }
            guard let next = grown.addingColumn() ?? grown.addingRow() else { break }
            grown = next
        }
        var shrunk = grown
        while true {
            if let added = shrunk.adding(id, sizes: sizes) { return added }
            if let added = sizes.minimums.lazy.compactMap({ shrunk.clearing(for: id, size: $0) }).first { return added }
            guard let next = shrunk.shrinkingLargest(others) else { return nil }
            shrunk = next
        }
    }

    /// `id` at `size` in the first spot (row by row) where the boxes it covers can move to the cells left over.
    private func clearing(for id: ModuleID, size: HomeSize) -> HomeArrangement? {
        let all = Set((0..<grid.rows).flatMap { row in (0..<grid.columns).map { HomeCell(column: $0, row: row) } })
        for row in 0..<grid.rows {
            for column in 0..<grid.columns {
                let spot = HomeBox(column: column, row: row, size: size)
                guard spot.isInBounds(grid) else { continue }
                let covered = boxes.filter { $0.box.overlaps(spot) }
                let staying = boxes.filter { !$0.box.overlaps(spot) }
                let free = all.subtracting(spot.cells).subtracting(staying.flatMap(\.box.cells))
                guard let placed = Self.place(covered, in: free, grid: grid) else { continue }
                var result = replacing(placed)
                if let index = result.entries.firstIndex(where: { $0.id == id }) {
                    result.entries[index].box = spot
                } else {
                    result.entries.append(Entry(id: id, box: spot))
                }
                return result
            }
        }
        return nil
    }

    /// The largest box that can still shrink (the first in order among equals) one step down to the next smaller size
    /// its module allows inside its own cells; `nil` when every box is as small as it goes.
    private func shrinkingLargest(_ sizes: [ModuleID: HomeSizes]) -> HomeArrangement? {
        let candidates = boxes.compactMap { item -> (id: ModuleID, box: HomeBox)? in
            let smaller = (sizes[item.id] ?? .none).spans(upTo: item.box.size)
                .filter { $0 != item.box.size }
                .max(by: HomeSize.ascending)
            return smaller.map { (item.id, HomeBox(column: item.box.column, row: item.box.row, size: $0)) }
        }
        guard let pick = candidates.max(by: { a, b in
            let areaA = box(a.id)!.size.area, areaB = box(b.id)!.size.area
            return areaA != areaB ? areaA < areaB : boxes.firstIndex { $0.id == a.id }! > boxes.firstIndex { $0.id == b.id }!
        }) else { return nil }
        return replacing([pick.id: pick.box])
    }

    /// Where `adding` would put a module allowing `sizes`, if anywhere: at one of its smallest sizes, since any larger
    /// one that fits somewhere has a smallest one inside it.
    public func firstFreeSpot(for sizes: HomeSizes) -> HomeBox? {
        let taken = boxes.map(\.box)
        for size in sizes.minimums {
            for row in 0..<grid.rows {
                for column in 0..<grid.columns {
                    let box = HomeBox(column: column, row: row, size: size)
                    if box.isInBounds(grid), !taken.contains(where: { $0.overlaps(box) }) { return box }
                }
            }
        }
        return nil
    }

    /// Without the columns and rows that no box covers, while the grid is larger than `HomeGrid.standard`: the boxes
    /// past an empty one move back by one to close it up, the last empty one first. Done when arranging ends, so the
    /// grid never keeps blank space it was given.
    public func trimmed() -> HomeArrangement {
        var result = self
        // An empty column at either edge goes first, the right before the left, so a column added at the left and left
        // empty takes its shift with it; then the last empty one between boxes.
        while result.grid.columns > HomeGrid.standard.columns,
              let empty = Self.emptyColumnToTrim(in: result) {
            for index in result.entries.indices {
                if let box = result.entries[index].box, box.column > empty { result.entries[index].box?.column -= 1 }
            }
            result.grid.columns -= 1
        }
        while result.grid.rows > HomeGrid.standard.rows,
              let empty = (0..<result.grid.rows).last(where: { row in !result.boxes.contains { $0.box.rows.contains(row) } }) {
            for index in result.entries.indices {
                if let box = result.entries[index].box, box.row > empty { result.entries[index].box?.row -= 1 }
            }
            result.grid.rows -= 1
        }
        return result
    }

    private static func emptyColumnToTrim(in arrangement: HomeArrangement) -> Int? {
        let columns = arrangement.grid.columns
        let empty = (0..<columns).filter { column in !arrangement.boxes.contains { $0.box.columns.contains(column) } }
        if empty.contains(columns - 1) { return columns - 1 }
        if empty.contains(0) { return 0 }
        return empty.last
    }

    private func replacing(_ moved: [ModuleID: HomeBox]) -> HomeArrangement {
        var result = self
        for index in result.entries.indices {
            if let box = moved[result.entries[index].id] { result.entries[index].box = box }
        }
        return result
    }
}
