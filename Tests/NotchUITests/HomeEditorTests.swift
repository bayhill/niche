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
        // As the notch draws it: room for the edge "+" while arranging.
        func write(_ name: String) throws {
            let arranging = model.editing
            let bodyWidth = NotchGeometry.bodyWidth(.expanded, notch: notch, hasActivity: true, arranging: arranging)
            let panel = CGSize(
                width: bodyWidth, height: layout.bandHeight + PanelLayout.expandedSize(for: layout.grid, arranging: arranging).height
            )
            let view = ExpandedView(
                model: model, notchWidth: notch.width, bodyWidth: bodyWidth, bandHeight: layout.bandHeight, grid: layout.grid,
                arranging: arranging
            )
            try ViewSnapshot.write(view, size: panel, to: Self.dir.appending(path: name))
        }
        let margins = PanelLayout.arrangingMargins
        let editor = CGSize(width: PanelLayout.pageSize.width + 2 * margins.width, height: PanelLayout.pageSize.height + margins.height)
        try write("home-edit.png")
        try ViewSnapshot.write(HomeEditView(model: model), size: editor, to: Self.dir.appending(path: "home-edit-alone.png"))
        model.addingToHome = true
        try write("home-edit-add.png")
        // Not editing: the pencil beside Settings.
        model.editing = false
        model.addingToHome = false
        try write("home-band.png")
        // Every module a tab: the band at its fullest.
        let cards = model.modules
        model.modules = HomeContentTests.eleven()
        model.arrangement = nil
        try write("home-band-eleven.png")
        model.modules = cards
        print("snapshots in \(Self.dir.path)")
    }

    @Test func freeCellsFollowTheGrid() {
        #expect(HomeEditView.freeCells(HomeArrangement(grid: HomeSize(columns: 4, rows: 3))).count == 12)
    }

    /// The panel as the notch draws it for a grown grid: browsing and arranging.
    @Test func grownGridSnapshots() throws {
        let metrics = ScreenMetrics.mbp14Default
        let modules = HomeContentTests.cards()
        for (name, arrangement) in [
            ("4x2", HomeArrangement(boxes: [
                (.calendar, box(0, 0, .small)), (.claudeAgents, box(0, 1, .small)), (.nowPlaying, box(1, 0, .tall)),
                ("phones", box(2, 0, .large)),
            ], grid: HomeSize(columns: 4, rows: 2))),
            ("3x3", HomeArrangement(boxes: [
                (.claudeAgents, box(0, 0, .tall)), (.nowPlaying, box(1, 0, .tall)), (.convert, box(2, 0, .tall)),
                (.calendar, box(0, 2, .banner)),
            ], grid: HomeSize(columns: 3, rows: 3))),
        ] {
            // Arranged, also grown by a column at the right: off-centre, the band's gap still over the notch.
            let grownRight = arrangement.grid.columns > HomeGrid.standard.columns ? NotchGeometry.maxArrangingOffset : 0
            for (arranging, offset) in [(false, 0), (true, 0), (true, grownRight)] where !(offset != 0 && grownRight == 0) {
                let layout = NotchGeometry.layout(
                    metrics: metrics, state: .expanded, grid: arrangement.grid, arranging: arranging, offset: offset
                )
                #expect(layout.visibleRect.contains(layout.homeGridRect))
                #expect(layout.windowFrame.contains(layout.visibleRect))
                let model = NotchViewModel(layout: layout)
                model.modules = modules
                model.state = .expanded
                model.arrangement = arrangement
                model.editing = arranging
                let notch = layout.notchRect.size
                let bodyWidth = NotchGeometry.bodyWidth(.expanded, notch: notch, hasActivity: true, grid: layout.grid, arranging: arranging)
                let panel = CGSize(
                    width: bodyWidth, height: layout.bandHeight + PanelLayout.expandedSize(for: layout.grid, arranging: arranging).height
                )
                let view = ExpandedView(
                    model: model, notchWidth: notch.width, bodyWidth: bodyWidth, bandHeight: layout.bandHeight, grid: layout.grid,
                    arranging: arranging, notchOffset: layout.notchOffsetInShape
                )
                let suffix = arranging ? (offset == 0 ? "-edit" : "-edit-grown-right") : ""
                try ViewSnapshot.write(view, size: panel, to: Self.dir.appending(path: "home-grid-\(name)\(suffix).png"))
            }
        }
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

    /// The "+" past each edge, shown as if the pointer were there; neither at the largest grid.
    @Test func addButtonSnapshots() throws {
        let model = NotchViewModel(layout: NotchGeometry.layout(metrics: .mbp14Default, state: .expanded))
        model.modules = HomeContentTests.cards()
        model.editing = true
        for (name, grid) in [("3x2", HomeGrid.standard), ("4x2", HomeSize(columns: 4, rows: 2)), ("4x3", HomeGrid.maximum)] {
            var arrangement = PanelContent.seed(model.modules)
            arrangement.grid = grid
            model.arrangement = arrangement
            let size = PanelLayout.expandedSize(for: grid, arranging: true)
            try ViewSnapshot.write(
                HomeEditView(model: model, grid: grid, showsAddButtons: true).padding(PanelLayout.contentInsets),
                size: size, to: Self.dir.appending(path: "home-edit-plus-\(name).png")
            )
        }
        #expect(PanelLayout.arrangingMargins == CGSize(width: 32, height: 32))
    }
}
