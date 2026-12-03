import CoreGraphics
import SwiftUI

/// The size of a box on Home, in whole cells of the 3 × 2 grid: 1×1, 1×2 (one wide, two tall), 2×1, 2×2, 3×1 or 3×2.
public struct HomeSize: Hashable, Codable, Sendable, CustomStringConvertible {
    public var columns: Int
    public var rows: Int

    public init(columns: Int, rows: Int) { self.columns = columns; self.rows = rows }

    /// One cell: the leading column's top or bottom card today.
    public static let small = HomeSize(columns: 1, rows: 1)
    /// One column, both rows: the center and trailing cards today.
    public static let tall = HomeSize(columns: 1, rows: 2)
    /// Two columns, one row.
    public static let wide = HomeSize(columns: 2, rows: 1)
    /// Two columns, both rows: the wide card today.
    public static let large = HomeSize(columns: 2, rows: 2)
    /// The whole width, one row.
    public static let banner = HomeSize(columns: 3, rows: 1)
    /// The whole grid: the size a tab's page gets.
    public static let full = HomeSize(columns: 3, rows: 2)

    /// Every size the grid can hold, smallest first.
    public static let all: [HomeSize] = [.small, .tall, .wide, .large, .banner, .full]

    public var area: Int { columns * rows }
    public var description: String { "\(columns)×\(rows)" }

    /// Smallest first: by area, then the shorter one.
    public static func ascending(_ a: HomeSize, _ b: HomeSize) -> Bool { (a.area, a.rows, a.columns) < (b.area, b.rows, b.columns) }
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

    public var isInBounds: Bool {
        column >= 0 && row >= 0 && column + size.columns <= HomeGrid.columns && row + size.rows <= HomeGrid.rows
            && size.columns >= 1 && size.rows >= 1
    }

    public func overlaps(_ other: HomeBox) -> Bool { columns.overlaps(other.columns) && rows.overlaps(other.rows) }
    public func contains(_ other: HomeBox) -> Bool {
        other.column >= column && other.row >= row && other.columns.upperBound <= columns.upperBound
            && other.rows.upperBound <= rows.upperBound
    }

    public var description: String { "\(size) at \(column),\(row)" }
}

/// The grid's dimensions and its geometry inside `PanelLayout.pageSize`.
public enum HomeGrid {
    public static let columns = 3
    public static let rows = 2

    /// Where a box sits in `area`. The three columns are centred, as today's Home centres them (650 pt in 652).
    public static func frame(for box: HomeBox, in area: CGSize = PanelLayout.pageSize) -> CGRect {
        let cell = PanelLayout.cellSize
        let gap = PanelLayout.gap
        let total = CGFloat(columns) * cell.width + CGFloat(columns - 1) * gap
        let x0 = ((area.width - total) / 2).rounded(.down)
        let size = PanelLayout.boxSize(for: box.size)
        return CGRect(
            x: x0 + CGFloat(box.column) * (cell.width + gap), y: CGFloat(box.row) * (cell.height + gap),
            width: size.width, height: size.height
        )
    }

    /// The top-left cell nearest to where a box of `size` is being dragged (its top-left corner at `origin`), kept so
    /// the whole box stays in the grid.
    public static func snappedCell(origin: CGPoint, size: HomeSize, in area: CGSize = PanelLayout.pageSize) -> (column: Int, row: Int) {
        let start = frame(for: HomeBox(column: 0, row: 0, size: .small), in: area).origin
        let column = Int(((origin.x - start.x) / pitch.width).rounded())
        let row = Int(((origin.y - start.y) / pitch.height).rounded())
        return (min(max(column, 0), max(0, columns - size.columns)), min(max(row, 0), max(0, rows - size.rows)))
    }

    /// The whole number of cells nearest to a box being resized to `size` points, at least 1×1 (not clamped to the
    /// grid: `HomeArrangement.resizing` does that).
    public static func snappedSize(_ size: CGSize) -> HomeSize {
        HomeSize(
            columns: max(1, Int(((size.width + PanelLayout.gap) / pitch.width).rounded())),
            rows: max(1, Int(((size.height + PanelLayout.gap) / pitch.height).rounded()))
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

    /// Sizes a module offers on Home when it does not say: its own card's size, or the whole grid for a page.
    var defaultHomeSizes: [HomeSize] {
        switch self {
        case .dashboard(let slot): [slot.homeBox.size]
        case .page: [.full]
        case .hidden: []
        }
    }
}

public extension EnvironmentValues {
    /// The size of the Home box a module's `panelView()` is drawn in; `nil` on its own tab, at `PanelLayout.pageSize`.
    @Entry var homeBoxSize: HomeSize? = nil
}

/// What the user chose for Home: for each module, a box of cells or its own tab. A module that is switched off is
/// off through `CoreSettings`, as anywhere else; its entry is kept for when it comes back.
///
/// Pure: every edit returns a new arrangement, or `nil` when the edit is refused, and never touches the store.
public struct HomeArrangement: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var id: ModuleID
        /// `nil`: a tab of its own.
        public var box: HomeBox?
        public init(id: ModuleID, box: HomeBox?) { self.id = id; self.box = box }
    }

    /// What resolving needs to know about a module that is switched on.
    public struct Module: Sendable, Equatable {
        public var id: ModuleID
        /// Its box when the arrangement says nothing about it (a dashboard card's slot), else `nil`.
        public var defaultBox: HomeBox?
        /// The sizes it offers on Home, its default first. Empty: never on Home.
        public var sizes: [HomeSize]
        public init(id: ModuleID, defaultBox: HomeBox? = nil, sizes: [HomeSize]) {
            self.id = id; self.defaultBox = defaultBox; self.sizes = sizes
        }
    }

    public var entries: [Entry]

    public init(entries: [Entry] = []) { self.entries = entries }

    /// Boxes, then tabs, each in the order given.
    public init(boxes: [(ModuleID, HomeBox)], tabs: [ModuleID] = []) {
        entries = boxes.map { Entry(id: $0.0, box: $0.1) } + tabs.map { Entry(id: $0, box: nil) }
    }

    public func entry(_ id: ModuleID) -> Entry? { entries.first { $0.id == id } }
    public func box(_ id: ModuleID) -> HomeBox? { entry(id)?.box }
    public var boxes: [(id: ModuleID, box: HomeBox)] { entries.compactMap { e in e.box.map { (e.id, $0) } } }
    public var onHome: [ModuleID] { entries.filter { $0.box != nil }.map(\.id) }

    // MARK: Resolving

    /// The arrangement as it is drawn, for the modules that are switched on (in module order), every one explicit:
    /// a box or a tab. Entries for modules not given (removed from the app, or off) are left out. A box that is out of
    /// bounds, of a size the module does not offer, or overlapping one kept for a module earlier in module order is
    /// dropped. A module the arrangement does not name, or whose box was dropped, gets its default box if those cells
    /// are free, else a tab.
    public func resolved(for modules: [Module]) -> HomeArrangement {
        var kept: [ModuleID: HomeBox] = [:]
        func fits(_ box: HomeBox, _ module: Module) -> Bool {
            box.isInBounds && module.sizes.contains(box.size) && !kept.values.contains { $0.overlaps(box) }
        }
        // Settled: a tab by choice, or a box that was kept. A box that was dropped falls back like no entry at all.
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
        return HomeArrangement(entries: modules.map { Entry(id: $0.id, box: kept[$0.id]) })
    }

    /// Whether every box is in bounds, of a size its module offers, and clear of every other box.
    public func isValid(sizes: [ModuleID: [HomeSize]]) -> Bool {
        let placed = boxes
        for (index, item) in placed.enumerated() {
            guard item.box.isInBounds, sizes[item.id]?.contains(item.box.size) == true else { return false }
            if placed[(index + 1)...].contains(where: { $0.box.overlaps(item.box) }) { return false }
        }
        return Set(entries.map(\.id)).count == entries.count
    }

    /// Where each box sits in `area`.
    public func frames(in area: CGSize = PanelLayout.pageSize) -> [ModuleID: CGRect] {
        Dictionary(boxes.map { ($0.id, HomeGrid.frame(for: $0.box, in: area)) }, uniquingKeysWith: { first, _ in first })
    }

    /// For saving an edit of `self` (explicit for the modules that are on): the entries of modules that are not part
    /// of it are carried over from `stored`, as a tab when their box would now overlap one.
    public func keeping(othersFrom stored: HomeArrangement?) -> HomeArrangement {
        guard let stored else { return self }
        let mine = Set(entries.map(\.id))
        var result = self
        for entry in stored.entries where !mine.contains(entry.id) && !result.entries.contains(where: { $0.id == entry.id }) {
            var carried = entry
            if let box = entry.box, result.boxes.contains(where: { $0.box.overlaps(box) }) { carried.box = nil }
            result.entries.append(carried)
        }
        return result
    }

    // MARK: Editing

    /// Moves a box so its top-left cell is (`column`, `row`). Boxes it lands on move into the cells it freed (its old
    /// cells that its new place does not cover): together by the smallest shift that fits them all, keeping their places
    /// relative to each other; failing that, one by one, each as close to where it was as the others allow. Refused
    /// when they cannot all fit there. Moving to where it already is changes nothing.
    public func moving(_ id: ModuleID, toColumn column: Int, row: Int) -> HomeArrangement? {
        guard let from = box(id) else { return nil }
        let to = HomeBox(column: column, row: row, size: from.size)
        guard to.isInBounds else { return nil }
        if to == from { return self }
        let landedOn = boxes.filter { $0.id != id && $0.box.overlaps(to) }
        if landedOn.isEmpty { return replacing([id: to]) }
        let freed = Set(from.cells).subtracting(to.cells)
        guard let placed = Self.place(landedOn, in: freed) else { return nil }
        return replacing(placed.merging([id: to]) { _, new in new })
    }

    /// Puts `items` into `cells`, every box wholly inside them and clear of the others; `nil` when they do not fit.
    static func place(_ items: [(id: ModuleID, box: HomeBox)], in cells: Set<HomeCell>) -> [ModuleID: HomeBox]? {
        func fits(_ box: HomeBox) -> Bool { box.isInBounds && Set(box.cells).isSubset(of: cells) }
        // Together: the smallest shift (fewest cells, then leftmost, then topmost) that fits them all.
        var shifts: [(dx: Int, dy: Int)] = []
        for dx in -HomeGrid.columns...HomeGrid.columns {
            for dy in -HomeGrid.rows...HomeGrid.rows { shifts.append((dx, dy)) }
        }
        shifts.sort { a, b in
            let da = abs(a.dx) + abs(a.dy), db = abs(b.dx) + abs(b.dy)
            return da != db ? da < db : (a.dx, a.dy) < (b.dx, b.dy)
        }
        for (dx, dy) in shifts {
            let shifted = items.map { ($0.id, HomeBox(column: $0.box.column + dx, row: $0.box.row + dy, size: $0.box.size)) }
            if shifted.allSatisfy({ fits($0.1) }) { return Dictionary(uniqueKeysWithValues: shifted) }
        }
        // One by one: every way of placing them, the one moving them least in all.
        var best: (cost: Int, boxes: [ModuleID: HomeBox])?
        func search(_ index: Int, _ taken: Set<HomeCell>, _ placed: [ModuleID: HomeBox], _ cost: Int) {
            if let best, cost >= best.cost { return }
            guard index < items.count else { best = (cost, placed); return }
            let item = items[index]
            for row in 0..<HomeGrid.rows {
                for column in 0..<HomeGrid.columns {
                    let box = HomeBox(column: column, row: row, size: item.box.size)
                    guard fits(box), taken.isDisjoint(with: box.cells) else { continue }
                    var next = placed
                    next[item.id] = box
                    let moved = abs(column - item.box.column) + abs(row - item.box.row)
                    search(index + 1, taken.union(box.cells), next, cost + moved)
                }
            }
        }
        search(0, [], [:], 0)
        return best?.boxes
    }

    /// Resizes a box from its top-left cell toward `target`: clamped to the grid, then to the supported size nearest
    /// to it (fewest cells away, then the smaller). Refused when that size would overlap another box.
    public func resizing(_ id: ModuleID, toward target: HomeSize, supported: [HomeSize]) -> HomeArrangement? {
        guard let from = box(id) else { return nil }
        let clamped = HomeSize(
            columns: min(max(target.columns, 1), HomeGrid.columns - from.column),
            rows: min(max(target.rows, 1), HomeGrid.rows - from.row)
        )
        let fitting = supported.filter { HomeBox(column: from.column, row: from.row, size: $0).isInBounds }
        guard let size = fitting.min(by: { a, b in
            let da = abs(a.columns - clamped.columns) + abs(a.rows - clamped.rows)
            let db = abs(b.columns - clamped.columns) + abs(b.rows - clamped.rows)
            return da != db ? da < db : HomeSize.ascending(a, b)
        }) else { return nil }
        let to = HomeBox(column: from.column, row: from.row, size: size)
        if to == from { return self }
        if boxes.contains(where: { $0.id != id && $0.box.overlaps(to) }) { return nil }
        return replacing([id: to])
    }

    /// Takes a box off Home; the module gets a tab of its own.
    public func removing(_ id: ModuleID) -> HomeArrangement {
        var result = self
        if let index = result.entries.firstIndex(where: { $0.id == id }) {
            result.entries[index].box = nil
        } else {
            result.entries.append(Entry(id: id, box: nil))
        }
        return result
    }

    /// Puts a module on Home at the smallest size it offers that fits, in the first free spot (row by row, from the
    /// top left). `nil` when it fits nowhere, or is already on Home.
    public func adding(_ id: ModuleID, sizes: [HomeSize]) -> HomeArrangement? {
        guard box(id) == nil, let spot = firstFreeSpot(for: sizes) else { return nil }
        var result = self
        if let index = result.entries.firstIndex(where: { $0.id == id }) {
            result.entries[index].box = spot
        } else {
            result.entries.append(Entry(id: id, box: spot))
        }
        return result
    }

    /// Where `adding` would put a module offering `sizes`, if anywhere.
    public func firstFreeSpot(for sizes: [HomeSize]) -> HomeBox? {
        let taken = boxes.map(\.box)
        for size in sizes.sorted(by: HomeSize.ascending) {
            for row in 0..<HomeGrid.rows {
                for column in 0..<HomeGrid.columns {
                    let box = HomeBox(column: column, row: row, size: size)
                    if box.isInBounds, !taken.contains(where: { $0.overlaps(box) }) { return box }
                }
            }
        }
        return nil
    }

    private func replacing(_ moved: [ModuleID: HomeBox]) -> HomeArrangement {
        var result = self
        for index in result.entries.indices {
            if let box = moved[result.entries[index].id] { result.entries[index].box = box }
        }
        return result
    }
}
