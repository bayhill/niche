import AppKit
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing
@testable import NotchUI

private func box(_ column: Int, _ row: Int, _ size: HomeSize) -> HomeBox { HomeBox(column: column, row: row, size: size) }

@Suite("Home editor")
@MainActor
struct HomeEditorTests {
    @Test func editingStartsFromTodaysHomeUntilSomethingIsStored() {
        let modules = HomeContentTests.cards()
        let start = PanelContent.editable(modules, arrangement: nil)
        #expect(start == PanelContent.seed(modules))
        #expect(start.box(.calendar) == box(0, 0, .small) && start.box(.convert) == box(2, 0, .tall))
        let stored = HomeArrangement(boxes: [("phones", box(0, 0, .large))])
        let edit = PanelContent.editable(modules, arrangement: stored)
        #expect(edit.box("phones") == box(0, 0, .large) && edit.box(.convert) == box(2, 0, .tall))
        #expect(edit.box(.nowPlaying) == nil && edit.box(.calendar) == nil && edit.box(.claudeAgents) == nil)
    }

    @Test func plusListsEveryModuleNotOnHomeAndMakesRoomForIt() throws {
        let modules = HomeContentTests.cards()
        let full = PanelContent.seed(modules)
        // Home is full, and Phones is still offered: a pick makes room.
        #expect(PanelContent.addable(modules, to: full).map(\.id) == ["phones"])
        let added = try #require(PanelContent.adding("phones", to: full, modules: modules))
        // Phones is 2×2 at the smallest: one new column is not enough, so a row is added too, and boxes shrink.
        #expect(added.grid == HomeGrid.maximum && added.isValid(sizes: Dictionary(uniqueKeysWithValues: modules.map { ($0.id, $0.homeSizes) })))
        #expect(added.box("phones") != nil)
        #expect(PanelContent.addable(modules, to: full.removing(.calendar)).map(\.id) == [.calendar, "phones"])
        let hidden = FakeModule("hidden", placement: .hidden)
        #expect(!PanelContent.addable(modules + [hidden], to: HomeArrangement()).contains { $0.id == "hidden" })
    }

    @Test func thePlusMenuOffersAWidgetOnlyWhenRoomCanBeMadeForIt() throws {
        // The largest grid, every cell a box that cannot shrink: one more module has nowhere to go.
        let grid = HomeGrid.maximum
        let cells = (0..<grid.rows).flatMap { row in (0..<grid.columns).map { (column: $0, row: row) } }
        let placed = cells.map { cell in
            let module = FakeModule(ModuleID(rawValue: "m\(cell.column)\(cell.row)"), placement: .page(order: 1))
            module.homeSizes = HomeSizes(minimum: .small)
            return (module, box(cell.column, cell.row, .small))
        }
        let extra = FakeModule("extra", placement: .page(order: 2))
        extra.homeSizes = HomeSizes(minimum: .small)
        let modules = placed.map(\.0) + [extra]
        let full = HomeArrangement(boxes: placed.map { ($0.0.id, $0.1) }, grid: grid)
        let refused = PanelContent.addChoices(modules, to: full)
        #expect(refused.map(\.id) == ["extra"] && refused[0].added == nil)
        #expect(PanelContent.homeIsFull(refused))
        // One cell freed: the same module is offered with Home as the pick makes it.
        let freed = full.removing(placed[0].0.id)
        let offered = PanelContent.addChoices(modules, to: freed)
        #expect(offered.first { $0.id == "extra" }?.added == PanelContent.adding("extra", to: freed, modules: modules))
        #expect(offered.allSatisfy { $0.added != nil } && !PanelContent.homeIsFull(offered))
        // Nothing left to add is not "full".
        #expect(!PanelContent.homeIsFull(PanelContent.addChoices(Array(modules.prefix(placed.count)), to: full)))
    }

    @Test func freeCellsAreTheOnesNoBoxCovers() {
        #expect(HomeEditView.freeCells(HomeArrangement()).count == 6)
        let some = HomeArrangement(boxes: [("a", box(0, 0, .large)), ("b", box(2, 1, .small))])
        #expect(HomeEditView.freeCells(some) == [box(2, 0, .small)])
    }

    @Test func freeCellsFollowTheGrid() {
        #expect(HomeEditView.freeCells(HomeArrangement(grid: HomeSize(columns: 4, rows: 3))).count == 12)
    }

    /// The editor, laid out for real, takes exactly the room the panel's layout makes for it, at every grid: the
    /// clipped grid came from the two disagreeing.
    @Test func theEditorIsTheSizeThePanelMakesForIt() {
        let model = NotchViewModel(layout: NotchGeometry.layout(metrics: .mbp14Default, state: .expanded))
        model.modules = HomeContentTests.cards()
        model.editing = true
        for columns in 3...4 {
            for rows in 2...3 {
                let grid = HomeSize(columns: columns, rows: rows)
                var arrangement = PanelContent.seed(model.modules)
                arrangement.grid = grid
                model.arrangement = arrangement
                let host = NSHostingView(rootView: HomeEditView(model: model, grid: grid).padding(PanelLayout.contentInsets))
                let room = PanelLayout.expandedSize(for: grid, arranging: true)
                #expect(host.fittingSize == room, "\(grid)")
            }
        }
    }
}
