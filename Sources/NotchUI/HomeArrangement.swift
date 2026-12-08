import CoreGraphics
import NotchCore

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
    func resolved(for modules: [Module]) -> HomeArrangement {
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
    func isValid(sizes: [ModuleID: HomeSizes]) -> Bool {
        let placed = boxes
        for (index, item) in placed.enumerated() {
            guard item.box.isInBounds(grid), sizes[item.id]?.allows(item.box.size) == true else { return false }
            if placed[(index + 1)...].contains(where: { $0.box.overlaps(item.box) }) { return false }
        }
        return Set(entries.map(\.id)).count == entries.count
    }

    /// Where each box sits in its page.
    func frames() -> [ModuleID: CGRect] {
        Dictionary(boxes.map { ($0.id, HomeGrid.frame(for: $0.box)) }, uniquingKeysWith: { first, _ in first })
    }

    /// For saving an edit of `self` (explicit for the modules that are on): the entries of modules that are not part
    /// of it are carried over from `stored`, moved `columns` to the right first when the edit added that many columns
    /// at the left, and off Home when their box would now overlap one or lie outside the grid.
    func keeping(othersFrom stored: HomeArrangement?, movedBy columns: Int = 0) -> HomeArrangement {
        guard let stored else { return self }
        let mine = Set(entries.map(\.id))
        var result = self
        for entry in stored.entries where !mine.contains(entry.id) && !result.entries.contains(where: { $0.id == entry.id }) {
            var carried = entry
            carried.box?.column += columns
            if let box = carried.box, !box.isInBounds(grid) || result.boxes.contains(where: { $0.box.overlaps(box) }) {
                carried.box = nil
            }
            result.entries.append(carried)
        }
        return result
    }

    // MARK: Editing

    /// Moves a box so its top-left cell is (`column`, `row`). Moving to where it already is changes nothing.
    ///
    /// Along its own row or column it is a reorder, as in a list: the boxes it lands on make way toward where it came
    /// from, and push on whatever is in their way in turn (`pushing`). Three in a row, the last dragged to the first
    /// place, sends the other two one place along each, in the order they were in.
    ///
    /// Any other move (to another row and column at once), and a push that would send a box off the grid, trades
    /// places instead. The boxes it lands on move into the cells it freed (its old cells that its new place does not
    /// cover): together by the smallest shift that fits them all, keeping their places relative to each other; failing
    /// that, one by one, each as close to where it was as the others allow. Refused when they cannot all fit there.
    ///
    /// When they cannot, and the box landed on exactly one other, the two swap (`swapping`), so a small box dropped on
    /// a large one does what the large one dropped on the small one does.
    func moving(_ id: ModuleID, toColumn column: Int, row: Int) -> HomeArrangement? {
        guard let from = box(id) else { return nil }
        let to = HomeBox(column: column, row: row, size: from.size)
        guard to.isInBounds(grid) else { return nil }
        if to == from { return self }
        let landedOn = boxes.filter { $0.id != id && $0.box.overlaps(to) }
        if landedOn.isEmpty { return replacing([id: to]) }
        if let pushed = pushing(id, from: from, to: to) { return pushed }
        let freed = Set(from.cells).subtracting(to.cells)
        if let placed = Self.place(landedOn, in: freed, grid: grid) {
            return replacing(placed.merging([id: to]) { _, new in new })
        }
        guard landedOn.count == 1 else { return nil }
        return swapping(id, from: from, with: landedOn[0].id, droppedAt: to)
    }

    /// The box `id` moved from `from` to `to` along its row or its column, pushing what it lands on out of its way:
    /// each box in the way goes just clear of the one that pushes it, toward where `id` came from, and pushes on what
    /// it meets there in turn. Nothing else moves, the boxes keep their order along the line, and a gap on the way
    /// takes up the push, so no box goes further than it must. The cells `id` left are as much room as it takes at
    /// its new place, so boxes of its own row or column always fit; a larger one that reaches into other rows may
    /// push boxes there too. `nil` when the move is not along one line, or when a box would be pushed off the grid.
    private func pushing(_ id: ModuleID, from: HomeBox, to: HomeBox) -> HomeArrangement? {
        let columns = (from.column - to.column).signum(), rows = (from.row - to.row).signum()
        guard (columns == 0) != (rows == 0) else { return nil }
        var placed = [id: to]
        func place(_ id: ModuleID) -> HomeBox? { placed[id] ?? box(id) }
        // How far along the push a box was to begin with. Two that are pushed to the same place keep their order:
        // the one that was further along makes way for the other.
        func along(_ id: ModuleID) -> Int {
            guard let box = box(id) else { return 0 }
            if columns != 0 { return columns > 0 ? box.column : -(box.column + box.size.columns) }
            return rows > 0 ? box.row : -(box.row + box.size.rows)
        }
        // Until nothing is in the way of anything that has moved. Every push is forward and stops at the grid's edge,
        // so this ends.
        let others = boxes.map(\.id).filter { $0 != id }
        var settled = false
        while !settled {
            settled = true
            for pusher in [id] + others {
                guard let pushing = placed[pusher] else { continue }
                for other in others where other != pusher {
                    guard var box = place(other), box.overlaps(pushing) else { continue }
                    if pusher != id, along(other) < along(pusher) { continue }
                    if columns > 0 { box.column = pushing.column + pushing.size.columns }
                    if columns < 0 { box.column = pushing.column - box.size.columns }
                    if rows > 0 { box.row = pushing.row + pushing.size.rows }
                    if rows < 0 { box.row = pushing.row - box.size.rows }
                    guard box.isInBounds(grid) else { return nil }
                    placed[other] = box
                    settled = false
                }
            }
        }
        return replacing(placed)
    }

    /// The arrangement a box dragged `translation` points from its place makes if let go now: moved to the nearest
    /// cell that keeps it in the grid (`HomeGrid.snappedCell`) by `moving(_:toColumn:row:)`. What is shown while
    /// dragging and what a drop does are this one answer.
    func moving(_ id: ModuleID, draggedBy translation: CGSize) -> HomeArrangement? {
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
    func addingColumn() -> HomeArrangement? {
        guard grid.columns < HomeGrid.maximum.columns else { return nil }
        var result = self
        result.grid.columns += 1
        return result
    }

    /// With an empty column added at the left, every box moved one column right; `nil` at `HomeGrid.maximum`'s
    /// columns. An edit holds only the modules that are on: saving it moves the boxes kept for modules that are off
    /// too (`keeping(othersFrom:movedBy:)`), so they keep their places beside the others.
    func addingColumnAtLeft() -> HomeArrangement? {
        guard var result = addingColumn() else { return nil }
        for index in result.entries.indices where result.entries[index].box != nil {
            result.entries[index].box?.column += 1
        }
        return result
    }

    /// With an empty row added at the bottom; `nil` at `HomeGrid.maximum`'s rows.
    func addingRow() -> HomeArrangement? {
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
    func resizing(_ id: ModuleID, toward target: HomeSize, supported: HomeSizes) -> HomeArrangement? {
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
    func resizePreview(_ id: ModuleID, dragging translation: CGSize, supported: HomeSizes) -> HomeResizePreview? {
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
    func room(_ box: HomeBox) -> HomeSize {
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
            return oa != ob ? oa < ob : HomeSize.smallerFirst(a, b)
        }) else { return nil }
        return HomeBox(column: from.column, row: from.row, size: size)
    }

    private func collides(_ id: ModuleID, _ box: HomeBox) -> Bool {
        boxes.contains { $0.id != id && $0.box.overlaps(box) }
    }

    /// Takes a box off Home; the module keeps the tab it always has.
    func removing(_ id: ModuleID) -> HomeArrangement {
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
    func adding(_ id: ModuleID, sizes: HomeSizes) -> HomeArrangement? {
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
    func adding(_ id: ModuleID, sizes: HomeSizes, makingRoomWith others: [ModuleID: HomeSizes]) -> HomeArrangement? {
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
                .max(by: HomeSize.smallerFirst)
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
    func firstFreeSpot(for sizes: HomeSizes) -> HomeBox? {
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
    ///
    /// - Parameter counted: the modules whose boxes keep a column or row (the ones that are on); `nil`, every one. The
    ///   others' boxes move with the rest, and go off Home where a column or row they cover is removed.
    func trimmed(counting counted: Set<ModuleID>? = nil) -> HomeArrangement {
        var result = self
        func counts(_ id: ModuleID) -> Bool { counted?.contains(id) ?? true }
        // An empty column at either edge goes first, the right before the left, so a column added at the left and left
        // empty takes its shift with it; then the last empty one between boxes.
        while result.grid.columns > HomeGrid.standard.columns,
              let empty = Self.emptyColumnToTrim(in: result, counting: counts) {
            for index in result.entries.indices {
                guard let box = result.entries[index].box else { continue }
                if box.column > empty {
                    result.entries[index].box?.column -= 1
                } else if box.columns.contains(empty) {
                    result.entries[index].box = nil
                }
            }
            result.grid.columns -= 1
        }
        while result.grid.rows > HomeGrid.standard.rows,
              let empty = (0..<result.grid.rows).last(where: { row in
                  !result.boxes.contains { counts($0.id) && $0.box.rows.contains(row) }
              }) {
            for index in result.entries.indices {
                guard let box = result.entries[index].box else { continue }
                if box.row > empty {
                    result.entries[index].box?.row -= 1
                } else if box.rows.contains(empty) {
                    result.entries[index].box = nil
                }
            }
            result.grid.rows -= 1
        }
        return result
    }

    private static func emptyColumnToTrim(in arrangement: HomeArrangement, counting counts: (ModuleID) -> Bool) -> Int? {
        let columns = arrangement.grid.columns
        let empty = (0..<columns).filter { column in
            !arrangement.boxes.contains { counts($0.id) && $0.box.columns.contains(column) }
        }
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

/// A resize drag in progress (`HomeArrangement.resizePreview`).
struct HomeResizePreview: Equatable, Sendable {
    /// The box's size following the pointer, in points, between the smallest and largest sizes the module allows
    /// there, axis by axis (the grid's edges included), with a little give past them.
    var free: CGSize
    /// Where the box would go on release: from the same top-left cell, the allowed size nearest to `free`.
    var target: HomeBox
    /// `false` when `target` would overlap another box: release changes nothing.
    var allowed: Bool
    /// Pulled past the smallest or largest size it can have: the box gives a little and goes no further.
    var atStop: Bool
    /// The box as it is on release: `target` when allowed, else where it is now. The widget's content is drawn at
    /// this size while the corner is dragged, so it shows what letting go will show.
    var landing: HomeBox
}

/// The tap felt when a resize reaches a stop: once on arriving, not again until the box has left it.
struct ResizeStopFeedback: Sendable {
    private var atStop = false
    init() {}
    /// Calls `perform` when `atStop` is newly true.
    mutating func update(atStop: Bool, perform: () -> Void) {
        if atStop, !self.atStop { perform() }
        self.atStop = atStop
    }
}

/// The tap felt as a box being moved snaps to a new place: once for each place, and none on picking it up. Over a
/// place it is refused it stays silent, and coming back from there to the place it last had is not a new one.
struct MoveSnapFeedback: Sendable {
    private var landing: HomeBox
    /// - Parameter start: where the box is when it is picked up.
    init(at start: HomeBox) { landing = start }
    /// Calls `perform` when `landing`, where the box would go if let go now (`nil`: refused), is a new place.
    mutating func update(landing: HomeBox?, perform: () -> Void) {
        guard let landing, landing != self.landing else { return }
        self.landing = landing
        perform()
    }
}

extension HomeGrid {
    /// The top-left cell nearest to where a box of `size` is being dragged (its top-left corner at `origin`), kept so
    /// the whole box stays in a grid of `grid` cells.
    static func snappedCell(origin: CGPoint, size: HomeSize, grid: HomeSize = standard) -> (column: Int, row: Int) {
        let column = Int(((origin.x - inset) / pitch.width).rounded())
        let row = Int((origin.y / pitch.height).rounded())
        return (
            min(max(column, 0), max(0, grid.columns - size.columns)), min(max(row, 0), max(0, grid.rows - size.rows))
        )
    }

    /// The whole number of cells nearest to a box being resized to `size` points, at least 1×1 (not clamped to the
    /// grid: `HomeArrangement.resizing` does that).
    static func snappedSize(_ size: CGSize) -> HomeSize {
        HomeSize(
            columns: max(1, Int(((size.width + PanelLayout.gap) / pitch.width).rounded())),
            rows: max(1, Int(((size.height + PanelLayout.gap) / pitch.height).rounded()))
        )
    }

    /// How far, at most, a box being resized gives past its smallest or largest size before springing back.
    static let stopGive: CGFloat = 6
}
