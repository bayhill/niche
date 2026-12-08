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

    /// A resize keeps the box's top-left corner on its cell: content laid out at the size a release lands on, larger
    /// than the box until the pointer gets there, neither grows the box nor moves it. It grew the box, which its own
    /// frame then centred, so the box jumped up and left at each larger snap.
    @Test func contentLargerThanTheBoxNeitherGrowsNorMovesIt() {
        var box: CGRect = .null
        var content: CGRect = .null
        let host = NSHostingView(rootView: Color.clear
            .frame(width: 650, height: 184)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("page")) } action: { content = $0 }
            .inBoxFromTopLeading()
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("page")) } action: { box = $0 }
            .frame(width: 534, height: 147)
            .offset(x: 221, y: 0)
            .frame(width: 1000, height: 400, alignment: .topLeading)
            .coordinateSpace(.named("page")))
        host.frame = CGRect(x: 0, y: 0, width: 1000, height: 400)
        host.layoutSubtreeIfNeeded()
        #expect(box == CGRect(x: 221, y: 0, width: 534, height: 147))
        #expect(content.origin == box.origin)
    }

    /// A box is held only while the button is. When the release never reaches the resize (it went to another window,
    /// or SwiftUI dropped the gesture), the box used to stay lifted under a pointer that had let go, and no click in
    /// the panel landed, Done included: arranging looked frozen. Now the box lands where it was shown, and the next
    /// click lands.
    @Test(.enabled(if: ViewSnapshot.enabled, "draws in a real window; set NICHE_SNAPSHOTS to run it"))
    func aResizeWhoseReleaseIsLostStillLandsAndFreesThePanel() async throws {
        let model = NotchViewModel(layout: NotchGeometry.layout(metrics: .mbp14Default, state: .expanded))
        let phones = FakeModule("phones", title: "Phones", placement: .page(order: 55))
        phones.homeSizes = HomeSizes(minimums: [.tall, .wide])
        model.modules = [phones]
        model.editing = true
        let grid = HomeSize(columns: 4, rows: 3)
        model.arrangement = HomeArrangement(boxes: [("phones", box(1, 0, .wide))], grid: grid)
        var saved: [HomeBox?] = []
        model.onArrange = { saved.append($0.box("phones")); model.arrangement = $0 }
        var buttonDown = true
        var done = 0
        let band: CGFloat = 40
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            Button("Done") { done += 1 }.frame(height: band)
            HomeEditView(model: model, grid: grid, buttonIsDown: { buttonDown })
        })
        let size = host.fittingSize
        let window = NSWindow(
            contentRect: CGRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        var timestamp = ProcessInfo.processInfo.systemUptime
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            timestamp += 0.01
            window.sendEvent(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: point.x, y: size.height - point.y), modifierFlags: [], timestamp: timestamp,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!)
            spin(0.01)
        }
        spin(0.2)
        // The grip, just inside the resting box's bottom trailing corner; pulled down a row, toward 2×2.
        let frame = HomeGrid.frame(for: box(1, 0, .wide))
        let scale = Tokens.Arranging.restScale
        let grip = CGPoint(
            x: PanelLayout.arrangingMargins.width + frame.midX + frame.width / 2 * scale - 4,
            y: band + frame.midY + frame.height / 2 * scale - 4
        )
        send(.leftMouseDown, grip)
        for step in 1...10 { send(.leftMouseDragged, CGPoint(x: grip.x, y: grip.y + CGFloat(step) * HomeGrid.pitch.height / 10)) }
        // Let go, and the mouse-up never arrives.
        buttonDown = false
        // The other suites keep the main actor busy: wait for the box to land rather than for a fixed time.
        let deadline = ContinuousClock.now + .seconds(10)
        while saved.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: ButtonRelease.interval)
            spin(0.01)
        }
        #expect(saved == [box(1, 0, .large)])
        spin(0.1)
        send(.leftMouseDown, CGPoint(x: size.width / 2, y: band / 2))
        send(.leftMouseUp, CGPoint(x: size.width / 2, y: band / 2))
        spin(0.1)
        #expect(done == 1)
    }

    /// A widget with a repeating effect on Home (a working Claude session's pulse, a playing track's bars) still lets
    /// arranging take over from Home, so its boxes can be moved. The effect started in the handover's own animation,
    /// which was then never over, so Home's inert boxes stayed in front and no press reached arranging's.
    @Test(.enabled(if: ViewSnapshot.enabled, "draws in a real window; set NICHE_SNAPSHOTS to run it"))
    func aBoxWithARepeatingEffectCanBeMovedOnceArrangingIsUp() async throws {
        let model = NotchViewModel(layout: NotchGeometry.layout(metrics: .mbp14Default, state: .expanded))
        let pulsing = FakeModule("pulsing", title: "Pulsing", placement: .page(order: 1), view: AnyView(
            Image(systemName: "circle.fill").symbolEffect(.pulse, options: .repeating, isActive: true)
        ))
        pulsing.homeSizes = HomeSizes(minimum: .small)
        model.modules = [pulsing]
        let start = HomeArrangement(boxes: [("pulsing", box(0, 0, .small))])
        model.arrangement = start
        var saved: [HomeBox?] = []
        model.onArrange = { saved.append($0.box("pulsing")); model.arrangement = $0 }
        let grid = start.grid
        let margins = PanelLayout.arrangingMargins
        let insets = PanelLayout.contentInsets
        let page = PanelLayout.pageSize(for: grid)
        let band: CGFloat = 38
        let host = NSHostingView(rootView: ExpandedView(
            model: model, notchWidth: 200, bodyWidth: page.width + 2 * margins.width + insets.leading + insets.trailing,
            bandHeight: band, grid: grid, arranging: true
        ))
        let size = host.fittingSize
        let window = NSWindow(
            contentRect: CGRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        var timestamp = ProcessInfo.processInfo.systemUptime
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            timestamp += 0.01
            window.sendEvent(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: point.x, y: size.height - point.y), modifierFlags: [], timestamp: timestamp,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!)
            spin(0.01)
        }
        spin(0.2)
        model.editing = true
        // The box's centre, dragged one cell to the right. Until Home hands over, a press lands on nothing, so the
        // drag is tried again until it lands: the other suites keep the main actor busy.
        let frame = HomeGrid.frame(for: box(0, 0, .small))
        let press = CGPoint(x: (size.width - page.width) / 2 + frame.midX, y: band + insets.top + frame.midY)
        let pitch = HomeGrid.pitch.width
        let deadline = ContinuousClock.now + .seconds(10)
        while saved.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            send(.leftMouseDown, press)
            for step in 1...10 { send(.leftMouseDragged, CGPoint(x: press.x + pitch * CGFloat(step) / 10, y: press.y)) }
            send(.leftMouseUp, CGPoint(x: press.x + pitch, y: press.y))
            spin(0.1)
        }
        #expect(saved == [box(1, 0, .small)])
    }

    /// Home hands its boxes over to arranging, and takes them back, without a fade: the two views draw a box in its
    /// cell alike, to the pixel, so nothing is seen to change. Compared where the boxes are; arranging alone draws
    /// the empty cells. The off-screen renderer leaves the system's glass out of both, the "–" with it.
    @Test(.enabled(if: ViewSnapshot.enabled, "draws the two views; set NICHE_SNAPSHOTS to run it"))
    func homesBoxesInTheirCellsLookAsArrangingsDo() throws {
        let model = NotchViewModel(layout: NotchGeometry.layout(metrics: .mbp14Default, state: .expanded))
        let small = FakeModule("a", title: "Alpha", placement: .page(order: 1))
        small.homeSizes = HomeSizes(minimums: [.small, .tall])
        let tall = FakeModule("b", title: "Beta", placement: .page(order: 2))
        tall.homeSizes = HomeSizes(minimums: [.tall])
        model.modules = [small, tall]
        model.editing = true
        let arrangement = HomeArrangement(boxes: [("a", box(0, 0, .small)), ("b", box(1, 0, .tall))])
        model.arrangement = arrangement
        let page = PanelLayout.pageSize(for: HomeGrid.standard)
        func drawn(_ view: some View) throws -> NSBitmapImageRep {
            let png = try #require(ViewSnapshot.png(of: view.background(.black), size: page, scale: 1))
            return try #require(NSBitmapImageRep(data: png))
        }
        let home = try drawn(HomeView(modules: model.modules, arrangement: arrangement).environment(\.homeFilled, false))
        let arranging = try drawn(HomeEditView(model: model, margins: .zero))
        var differing = 0
        for id in ["a", "b"] as [ModuleID] {
            // The box and the controls past its corners, in the picture's pixels (12 pt of backdrop around the page).
            let frame = HomeGrid.frame(for: try #require(arrangement.box(id))).insetBy(dx: -4, dy: -4).offsetBy(dx: 12, dy: 12)
            for x in Int(frame.minX)..<Int(frame.maxX) {
                for y in Int(frame.minY)..<Int(frame.maxY) where home.colorAt(x: x, y: y) != arranging.colorAt(x: x, y: y) {
                    differing += 1
                }
            }
        }
        #expect(differing == 0)
    }
}
