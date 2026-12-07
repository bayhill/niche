import NotchCore

// What arranging Home needs to know about sizes, boxes and the grid, beyond what modules read from NotchCore.

extension HomeSize {
    /// Smallest first: by area, then the shorter one. The order `HomeSizes` lists its sizes in.
    static func smallerFirst(_ a: HomeSize, _ b: HomeSize) -> Bool { (a.area, a.rows, a.columns) < (b.area, b.rows, b.columns) }
}

extension HomeBox {
    /// The cells it covers, row by row.
    var cells: [HomeCell] { rows.flatMap { row in columns.map { HomeCell(column: $0, row: row) } } }

    /// Whether it lies wholly inside a grid of `grid` cells.
    func isInBounds(_ grid: HomeSize) -> Bool {
        column >= 0 && row >= 0 && column + size.columns <= grid.columns && row + size.rows <= grid.rows
            && size.columns >= 1 && size.rows >= 1
    }

    func overlaps(_ other: HomeBox) -> Bool { columns.overlaps(other.columns) && rows.overlaps(other.rows) }

    func contains(_ other: HomeBox) -> Bool {
        other.column >= column && other.row >= row && other.columns.upperBound <= columns.upperBound
            && other.rows.upperBound <= rows.upperBound
    }
}

extension HomeGrid {
    /// The grid `grid` asks for, kept between `standard` and `maximum`: what a tab's page would be sized for with it.
    static func clamped(_ grid: HomeSize) -> HomeSize { tabGrid(forHome: grid) }
}

extension DashboardSlot {
    /// Where this slot's card sits in the grid: today's Home, cell for cell.
    var homeBox: HomeBox {
        // Every dashboard placement has its box.
        PanelPlacement.dashboard(self).defaultHomeBox!
    }
}
