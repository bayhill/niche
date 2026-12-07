import CoreGraphics
import NotchCore

/// What the controller does with Home's arrangement while it is arranged, apart from the window: what an edit stores,
/// how far the panel has moved from the notch's centre for the columns added, and what is trimmed when arranging ends.
/// Pure, so the controller's save path is testable without a panel.
struct HomeSaving: Equatable {
    /// How far right of centre the panel sits while Home is arranged (`NotchGeometry.extents`): half a column for
    /// each column added, toward the side it was added on. 0 when not arranging.
    private(set) var offset: CGFloat = 0

    /// What saving an edit does.
    struct Save: Equatable {
        /// The arrangement to store.
        var stored: HomeArrangement
        /// Its grid is not the one drawn now (`shown`'s): the panel resizes for it, in the render that gives it to
        /// the model.
        var regridded: Bool
    }

    /// Arranging starts: the panel is under the notch's centre, or `offset` from it when that keeps the boxes where Home
    /// drew them (`PanelContent.homeOffset`).
    mutating func begin(offset: CGFloat = 0) { self.offset = offset }

    /// An edit of Home (`edit`, explicit for the modules that are on), to be stored over `stored`. Modules that are
    /// switched off keep their entries, moved with the others by columns added at the left (`leading`), and off Home
    /// where their box would now overlap one or lie outside the grid. While `editing`, columns the edit added move
    /// the panel to their side, `leading` or the trailing one, so the boxes already there stay where they are on
    /// screen.
    /// - Parameter shown: the arrangement drawn now (`nil`: the default Home).
    mutating func save(
        _ edit: HomeArrangement, over stored: HomeArrangement?, shown: HomeArrangement?, editing: Bool, leading: Bool = false
    ) -> Save {
        let added = edit.grid.columns - (stored?.grid.columns ?? HomeGrid.standard.columns)
        let result = edit.keeping(othersFrom: stored, movedBy: leading ? added : 0)
        if editing {
            let before = shown?.grid.columns ?? HomeGrid.standard.columns
            offset += NotchGeometry.arrangingOffset(addingColumns: result.grid.columns - before, leading: leading)
        }
        return Save(stored: result, regridded: result.grid != shown?.grid)
    }

    /// Arranging ends: the panel goes back under the notch's centre, and the columns and rows left empty by the boxes
    /// drawn for `modules` (the ones that are on) are removed, so Home never keeps blank space it grew for. The boxes
    /// kept for modules that are off move with the others. The arrangement to store instead of `stored`, or `nil`
    /// when nothing changes.
    mutating func end(stored: HomeArrangement?, modules: [HomeArrangement.Module]) -> HomeArrangement? {
        offset = 0
        guard let stored else { return nil }
        let all = stored.resolved(for: modules).keeping(othersFrom: stored)
        let trimmed = all.trimmed(counting: Set(modules.map(\.id)))
        return trimmed == all ? nil : trimmed
    }
}
