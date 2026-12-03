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
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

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

    @Test func plusListsModulesWithRoom() {
        let modules = HomeContentTests.cards()
        let full = PanelContent.seed(modules)
        #expect(PanelContent.addable(modules, to: full).isEmpty)
        let room = full.removing(.calendar)
        // One free 1×1 cell: Next meeting fits, Phones (2×2 at the smallest) does not.
        #expect(PanelContent.addable(modules, to: room).map(\.id) == [.calendar])
        let hidden = FakeModule("hidden", placement: .hidden)
        #expect(!PanelContent.addable(modules + [hidden], to: HomeArrangement()).contains { $0.id == "hidden" })
    }

    @Test func freeCellsAreTheOnesNoBoxCovers() {
        #expect(HomeEditView.freeCells(HomeArrangement()).count == 6)
        let some = HomeArrangement(boxes: [("a", box(0, 0, .large)), ("b", box(2, 1, .small))])
        #expect(HomeEditView.freeCells(some) == [box(2, 0, .small)])
    }

    @Test func snapshots() throws {
        let modules = HomeContentTests.cards()
        let metrics = ScreenMetrics.mbp14Default
        let layout = NotchGeometry.layout(metrics: metrics, state: .expanded)
        let model = NotchViewModel(layout: layout)
        model.modules = modules
        model.state = .expanded
        model.editing = true
        model.arrangement = HomeArrangement(
            boxes: [(.claudeAgents, box(0, 0, .tall)), (.nowPlaying, box(1, 0, .tall))], tabs: [.calendar, .convert]
        )
        let notch = layout.notchRect.size
        let bodyWidth = NotchGeometry.bodyWidth(.expanded, notch: notch, hasActivity: true)
        let panel = CGSize(width: bodyWidth, height: layout.bandHeight + PanelLayout.expandedSize.height)
        func expanded() -> some View { ExpandedView(model: model, notchWidth: notch.width, bodyWidth: bodyWidth, bandHeight: layout.bandHeight) }
        try ViewSnapshot.write(expanded(), size: panel, to: Self.dir.appending(path: "home-edit.png"))
        try ViewSnapshot.write(
            HomeEditView(model: model, removing: .claudeAgents), size: PanelLayout.pageSize,
            to: Self.dir.appending(path: "home-edit-remove.png")
        )
        // The longest title in a one-row box.
        let today = model.arrangement
        model.arrangement = nil
        try ViewSnapshot.write(
            HomeEditView(model: model, removing: .calendar), size: PanelLayout.pageSize,
            to: Self.dir.appending(path: "home-edit-remove-small.png")
        )
        model.arrangement = today
        model.addingToHome = true
        try ViewSnapshot.write(expanded(), size: panel, to: Self.dir.appending(path: "home-edit-add.png"))
        // Not editing: the pencil beside Settings.
        model.editing = false
        model.addingToHome = false
        try ViewSnapshot.write(expanded(), size: panel, to: Self.dir.appending(path: "home-band.png"))
        print("snapshots in \(Self.dir.path)")
    }
}
