import CoreGraphics
import NotchCore
import NotchCoreTesting
@testable import NotchUI
import Testing

private func box(_ column: Int, _ row: Int, _ size: HomeSize) -> HomeBox { HomeBox(column: column, row: row, size: size) }

/// The modules that are on, all one cell at least; Shelf is off and kept only in what is stored.
private let on: [HomeArrangement.Module] = ["calendar", "claudeAgents", "nowPlaying", "convert"].map {
    HomeArrangement.Module(id: $0, sizes: HomeSizes(minimum: .small))
}

private let today = HomeArrangement(boxes: [
    ("calendar", box(0, 0, .small)), ("claudeAgents", box(0, 1, .small)),
    ("nowPlaying", box(1, 0, .tall)), ("convert", box(2, 0, .tall)),
])

/// What is stored: today's Home, and Shelf, switched off, in a column of its own.
private let stored = HomeArrangement(
    boxes: [
        ("calendar", box(0, 0, .small)), ("claudeAgents", box(0, 1, .small)),
        ("nowPlaying", box(1, 0, .tall)), ("convert", box(2, 0, .tall)), ("shelf", box(3, 0, .tall)),
    ],
    grid: HomeSize(columns: 4, rows: 2)
)

/// The controller's save path (`NotchController.saveArrangement`, `trimArrangement`): what is stored, when the panel
/// resizes, and how far it moves while arranging.
@Suite("Saving Home")
struct HomeSavingTests {
    private let half = HomeGrid.pitch.width / 2

    @Test func anEditKeepsTheEntriesOfModulesThatAreOff() {
        var saving = HomeSaving()
        let shown = stored.resolved(for: on)
        let save = saving.save(shown.removing("calendar"), over: stored, shown: shown, editing: true)
        #expect(save.stored.box("shelf") == box(3, 0, .tall))
        #expect(!save.regridded)
        #expect(saving.offset == 0)
    }

    /// The first edit replaces the default Home (`nil`), which the render that gives it to the model draws.
    @Test func theFirstEditIsGivenToTheModelByARender() {
        var saving = HomeSaving()
        let save = saving.save(today.removing("convert"), over: nil, shown: nil, editing: true)
        #expect(save.regridded)
        #expect(save.stored.grid == HomeGrid.standard && saving.offset == 0)
    }

    /// A column added moves the panel half a column toward its side, and later edits keep it there until arranging
    /// ends.
    @Test func aColumnAddedWhileArrangingMovesThePanelTowardItsSide() throws {
        var saving = HomeSaving()
        saving.begin()
        let right = try #require(today.addingColumn())
        let first = saving.save(right, over: today, shown: today, editing: true)
        #expect(first.regridded && first.stored.grid.columns == 4)
        #expect(saving.offset == half)
        let moved = try #require(first.stored.moving("calendar", toColumn: 3, row: 0))
        let second = saving.save(moved, over: first.stored, shown: first.stored, editing: true)
        #expect(!second.regridded && saving.offset == half)

        var leading = HomeSaving()
        let left = try #require(today.addingColumnAtLeft())
        _ = leading.save(left, over: today, shown: today, editing: true, leading: true)
        #expect(leading.offset == -half)

        // Not while arranging (the trim as it ends): the panel is back under the centre.
        var resting = HomeSaving()
        _ = resting.save(right, over: today, shown: today, editing: false)
        #expect(resting.offset == 0)
    }

    @Test func arrangingStartsAndEndsUnderTheCentre() throws {
        var saving = HomeSaving()
        let grown = try #require(today.addingColumn())
        _ = saving.save(grown, over: today, shown: today, editing: true)
        #expect(saving.offset != 0)
        saving.begin()
        #expect(saving.offset == 0)
        _ = saving.save(grown, over: today, shown: today, editing: true)
        _ = saving.end(stored: grown, modules: on)
        #expect(saving.offset == 0)
    }

    /// Columns and rows the boxes drawn leave empty are trimmed as arranging ends; nothing to trim stores nothing.
    @Test func arrangingEndsWithTheEmptyColumnsTrimmed() throws {
        var saving = HomeSaving()
        let grown = try #require(today.addingColumn()?.addingRow())
        let end = saving.end(stored: grown, modules: on)
        let trimmed = try #require(end)
        #expect(trimmed.grid == HomeGrid.standard && trimmed.box("convert") == box(2, 0, .tall))
        #expect(saving.end(stored: today, modules: on) == nil)
        #expect(saving.end(stored: nil, modules: on) == nil)
    }

    /// A column added at the left moves the boxes of modules that are off with the others, and trimming it away as
    /// arranging ends moves them back: Shelf, off, is where it was beside Next meeting and Now Playing.
    @Test func boxesOfModulesThatAreOffMoveWithTheOthers() throws {
        let stored = HomeArrangement(boxes: [
            ("shelf", box(0, 0, .tall)), ("calendar", box(1, 0, .small)), ("nowPlaying", box(2, 0, .tall)),
        ])
        let on: [HomeArrangement.Module] = ["calendar", "nowPlaying"].map {
            HomeArrangement.Module(id: $0, sizes: HomeSizes(minimum: .small))
        }
        let shown = stored.resolved(for: on)
        var saving = HomeSaving()
        saving.begin()
        let left = try #require(shown.addingColumnAtLeft())
        let grown = saving.save(left, over: stored, shown: shown, editing: true, leading: true).stored
        #expect(grown.box("shelf") == box(1, 0, .tall) && grown.box("calendar") == box(2, 0, .small))
        let end = saving.end(stored: grown, modules: on)
        let trimmed = try #require(end)
        #expect(trimmed.grid == stored.grid)
        #expect(stored.entries.allSatisfy { trimmed.box($0.id) == $0.box })
    }

    /// A box of a module that is off goes off Home when trimming removes a column it covers, and is never what keeps
    /// a column.
    @Test func trimmingCountsOnlyTheModulesThatAreOn() throws {
        let grown = HomeArrangement(
            boxes: [("calendar", box(0, 0, .small)), ("nowPlaying", box(1, 0, .tall)), ("shelf", box(2, 0, .large))],
            grid: HomeSize(columns: 4, rows: 2)
        )
        let trimmed = grown.trimmed(counting: ["calendar", "nowPlaying"])
        #expect(trimmed.grid == HomeGrid.standard)
        #expect(trimmed.box("shelf") == nil && trimmed.entry("shelf") != nil)
        #expect(grown.trimmed() == grown, "counting every box, nothing is empty")
    }

    /// Two columns of cards, which Home draws half a column right of the grid, stay where they were after the first
    /// edit and Done: the grid keeps its empty third column, and Home still centres the two (`homeOffset`).
    @Test @MainActor func twoColumnsStayWhereTheyWereAfterDone() {
        let modules = [FakeModule("left", placement: .dashboard(.leadingTop)),
                       FakeModule("mid", placement: .dashboard(.center))]
        let before = DashboardLayout.frames(for: [.leadingTop, .center])
        var saving = HomeSaving()
        saving.begin(offset: PanelContent.seedOffset(modules))
        let saved = saving.save(PanelContent.seed(modules), over: nil, shown: nil, editing: true).stored
        let final = saving.end(stored: saved, modules: PanelContent.homeModules(modules)) ?? saved
        for (m, slot) in [("left", DashboardSlot.leadingTop), ("mid", .center)] {
            let after = PanelContent.homeCards(modules, arrangement: final).first { $0.id == ModuleID(m) }!.frame
            #expect(after == before[slot]!)   // fails: dx = -110 for both
        }
    }

    /// Home centres the columns its boxes cover by half a column at most, either way; the editor draws them on its
    /// grid, and arranging starts with the panel moved by as much.
    @Test @MainActor func homeCentresItsColumnsByHalfAColumnAtMost() {
        let modules = [FakeModule("a", placement: .page(order: 1)), FakeModule("b", placement: .page(order: 2))]
        for module in modules { module.homeSizes = HomeSizes(minimum: .small) }
        let half = HomeGrid.pitch.width / 2
        func offset(_ boxes: [(ModuleID, HomeBox)], columns: Int = 3) -> CGFloat {
            PanelContent.homeOffset(modules, arrangement: HomeArrangement(boxes: boxes, grid: HomeSize(columns: columns, rows: 2)))
        }
        #expect(offset([("a", box(0, 0, .tall)), ("b", box(1, 0, .tall))]) == half)
        #expect(offset([("a", box(1, 0, .tall)), ("b", box(2, 0, .tall))]) == -half)
        #expect(offset([("a", box(1, 0, .tall))]) == 0)
        #expect(offset([("a", box(0, 0, .tall)), ("b", box(2, 0, .tall))]) == 0, "an empty column between boxes stays")
        #expect(offset([("a", box(0, 0, .tall))]) == half, "two empty columns on one side: half a column, no more")
        #expect(offset([]) == 0)
        let arrangement = HomeArrangement(boxes: [("a", box(0, 0, .tall)), ("b", box(1, 0, .tall))])
        let drawn = PanelContent.homeCards(modules, arrangement: arrangement).map(\.frame.minX)
        let edited = PanelContent.homeCards(modules, arrangement: arrangement, all: true, centred: false).map(\.frame.minX)
        #expect(drawn == edited.map { $0 + half })
    }
}
