import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing
@testable import NotchUI

private func box(_ column: Int, _ row: Int, _ size: HomeSize) -> HomeBox { HomeBox(column: column, row: row, size: size) }

/// Stand-ins for the app's modules, in the app's module order, with the sizes they offer.
@MainActor
private func appModules() -> [FakeModule] {
    func make(_ id: ModuleID, _ placement: PanelPlacement, _ sizes: [HomeSize]) -> FakeModule {
        let module = FakeModule(id, placement: placement)
        module.homeSizes = HomeSizes(minimums: sizes)
        return module
    }
    return [
        make(.convert, .dashboard(.trailing), [.tall, .large, .full]),
        make(.shelf, .page(order: 10), [.full, .large]),
        make(.clipboard, .page(order: 20), [.full, .large]),
        make(.nowPlaying, .dashboard(.center), [.tall, .large, .full]),
        make(.calendar, .dashboard(.leadingTop), [.small, .tall, .wide, .banner]),
        make(.claudeAgents, .dashboard(.leadingBottom), [.small, .tall, .wide, .large]),
        make(.colour, .page(order: 40), [.full]),
        make("phones", .page(order: 55), [.large, .full]),
    ]
}

@Suite("Arranged Home")
@MainActor
struct HomeContentTests {
    @Test func theSeedIsTodaysHome() {
        let modules = appModules()
        let seed = PanelContent.seed(modules)
        #expect(seed.box(.calendar) == box(0, 0, .small) && seed.box(.claudeAgents) == box(0, 1, .small))
        #expect(seed.box(.nowPlaying) == box(1, 0, .tall) && seed.box(.convert) == box(2, 0, .tall))
        #expect(seed.onHome.count == 4 && seed.entries.count == modules.count)
    }

    /// Every set of dashboard cards today's Home can have is a valid seed, which Home draws filling its width: the
    /// boxes reach from the grid's leading edge to its trailing one, and arranging starts and ends with the panel
    /// under the notch's centre, so the grid it shows is where Home's is.
    @Test func everyTodaysHomeFillsItsWidth() {
        let slots = DashboardSlot.allCases
        let grid = PanelLayout.boxSize(for: HomeGrid.standard).width
        let resting = NotchGeometry.layout(metrics: .mbp14Default, state: .expanded).homeGridRect.minX
        let arranging = NotchGeometry.layout(metrics: .mbp14Default, state: .expanded, arranging: true).homeGridRect.minX
        #expect(arranging == resting)
        for mask in 1..<(1 << slots.count) {
            let present = slots.indices.filter { mask & (1 << $0) != 0 }.map { slots[$0] }
            let modules = present.map { FakeModule(ModuleID("\($0)"), placement: .dashboard($0)) }
            let seed = PanelContent.seed(modules)
            #expect(seed.isValid(sizes: Dictionary(uniqueKeysWithValues: modules.map { ($0.id, $0.homeSizes) })))
            let cards = PanelContent.drawnHome(modules, arrangement: nil)
            #expect(cards.count == present.count, "\(present)")
            #expect(cards.map(\.frame.minX).min() == HomeGrid.inset, "\(present)")
            #expect(cards.map(\.frame.maxX).max() == HomeGrid.inset + grid, "\(present)")
            for card in cards {
                let cell = HomeGrid.frame(for: seed.box(card.id)!)
                #expect(card.frame.minY == cell.minY && card.frame.height == cell.height, "\(present): rows as on the grid")
            }
        }
    }

    // MARK: Filling the width

    /// Arrange and Done cross-fade Home and arranging while the boxes go between filling the width and their cells:
    /// unfilled, Home's boxes are the editor's, and the editor draws its arriving or leaving boxes where Home draws
    /// them filled, for a one- and a two-column Home, seeded and stored.
    @Test func homeAndArrangingMeetAtBothEndsOfTheMorph() {
        let one = [FakeModule("mid", placement: .dashboard(.center))]
        let two = [FakeModule("left", placement: .dashboard(.leadingTop)), FakeModule("mid", placement: .dashboard(.center))]
        for modules in [one, two] {
            for stored in [nil, PanelContent.seed(modules)] {
                func frames(_ cards: [HomeCard]) -> [ModuleID: CGRect] {
                    Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0.frame) })
                }
                let editable = PanelContent.editable(modules, arrangement: stored)
                let cells = frames(PanelContent.homeCards(modules, arrangement: editable, all: true, filled: false))
                #expect(frames(PanelContent.drawnHome(modules, arrangement: stored, filled: false)) == cells)
                let filled = frames(PanelContent.drawnHome(modules, arrangement: stored))
                #expect(Set(filled.keys) == Set(cells.keys))
                #expect(filled != cells, "\(modules.count) column(s): the boxes move")
            }
        }
    }

    /// The frames Home draws `boxes` in, by module, in a grid of `columns` columns.
    private func filled(_ boxes: [(ModuleID, HomeBox)], columns: Int = 3) -> [ModuleID: CGRect] {
        let modules = boxes.map { id, _ in
            let module = FakeModule(id, placement: .page(order: 1))
            module.homeSizes = HomeSizes(minimum: .small)
            return module
        }
        let arrangement = HomeArrangement(boxes: boxes, grid: HomeSize(columns: columns, rows: 2))
        return Dictionary(uniqueKeysWithValues: PanelContent.homeCards(modules, arrangement: arrangement).map { ($0.id, $0.frame) })
    }

    private var gridWidth: CGFloat { PanelLayout.boxSize(for: HomeGrid.standard).width }

    /// One widget alone gets the whole width, at its own rows.
    @Test func oneWidgetFillsTheWidth() {
        let frame = filled([("a", box(1, 0, .tall))])["a"]!
        #expect(frame == CGRect(x: HomeGrid.inset, y: 0, width: gridWidth, height: HomeGrid.frame(for: box(1, 0, .tall)).height))
        let small = filled([("a", box(2, 1, .small))])["a"]!
        #expect(small.minX == HomeGrid.inset && small.width == gridWidth)
        #expect(small.minY == HomeGrid.frame(for: box(2, 1, .small)).minY && small.height == PanelLayout.cellSize.height)
    }

    /// Two widgets side by side, one column each, get half the width each, the gap between them as on the grid.
    @Test func twoSideBySideShareTheWidth() {
        let frames = filled([("a", box(0, 0, .tall)), ("b", box(1, 0, .tall))])
        let a = frames["a"]!, b = frames["b"]!
        #expect(a.minX == HomeGrid.inset && b.maxX == HomeGrid.inset + gridWidth)
        #expect(b.minX - a.maxX == PanelLayout.gap)
        #expect(abs(a.width - b.width) <= 1)
        #expect(a.height == HomeGrid.frame(for: box(0, 0, .tall)).height)
    }

    /// Two stacked in one column both get the whole width, each in its own row.
    @Test func twoStackedBothGetTheWholeWidth() {
        let frames = filled([("a", box(1, 0, .small)), ("b", box(1, 1, .small))])
        for id: ModuleID in ["a", "b"] {
            #expect(frames[id]!.minX == HomeGrid.inset && frames[id]!.width == gridWidth)
        }
        #expect(frames["a"]!.minY == 0 && frames["b"]!.minY == HomeGrid.pitch.height)
    }

    /// Three columns in use are the grid itself, unchanged.
    @Test func threeColumnsAreTheGrid() {
        let boxes: [(ModuleID, HomeBox)] = [("a", box(0, 0, .small)), ("b", box(0, 1, .small)), ("c", box(1, 0, .tall)), ("d", box(2, 0, .tall))]
        let frames = filled(boxes)
        for (id, box) in boxes { #expect(frames[id] == HomeGrid.frame(for: box)) }
    }

    /// An empty column between used ones is dropped too, and the columns left share the width by their spans: a box
    /// two columns wide gets two shares. Rows no box uses stay.
    @Test func emptyColumnsAreDroppedWhereverTheyAre() {
        let between = filled([("a", box(0, 0, .tall)), ("b", box(2, 0, .tall))])
        #expect(between == filled([("a", box(0, 0, .tall)), ("b", box(1, 0, .tall))]))
        let spans = filled([("a", box(0, 0, .large)), ("b", box(3, 0, .tall))], columns: 4)
        let grid4 = PanelLayout.boxSize(for: HomeSize(columns: 4, rows: 1)).width
        let share = (grid4 - 2 * PanelLayout.gap) / 3
        #expect(abs(spans["a"]!.width - (2 * share + PanelLayout.gap)) <= 1)
        #expect(spans["b"]!.maxX == HomeGrid.inset + grid4)
        #expect(filled([("a", box(0, 1, .small))])["a"]!.minY == HomeGrid.pitch.height)
    }

    @Test func homeCardsAreTheBoxesWhereTheyWerePut() {
        let modules = appModules()
        let arrangement = HomeArrangement(boxes: [(.shelf, box(0, 0, .large)), (.calendar, box(2, 0, .small))], tabs: [.claudeAgents])
        let cards = PanelContent.homeCards(modules, arrangement: arrangement)
        // In module order; Convert and Now Playing lost their default cells, Claude is a tab by choice.
        #expect(cards.map(\.id) == [.shelf, .calendar])
        #expect(cards[0].frame == CGRect(x: 1, y: 0, width: 430, height: 184))
        #expect(cards[1].frame == CGRect(x: 441, y: 0, width: 210, height: 87))
    }

    @Test func aModuleWithNothingToShowLeavesItsCellsEmpty() {
        let modules = appModules()
        let phones = modules.first { $0.id == "phones" }!
        let arrangement = HomeArrangement(boxes: [("phones", box(1, 0, .large))])
        #expect(PanelContent.homeCards(modules, arrangement: arrangement).map(\.id) == [.calendar, .claudeAgents, "phones"])
        phones.hasHomeContent = false
        #expect(PanelContent.homeCards(modules, arrangement: arrangement).map(\.id) == [.calendar, .claudeAgents])
        #expect(PanelContent.homeCards(modules, arrangement: arrangement, all: true).map(\.id) == [.calendar, .claudeAgents, "phones"])
        // Its cells stay its own: nothing else moves in.
        #expect(PanelContent.resolved(arrangement, modules).box(.nowPlaying) == nil)
        // A hidden placement wins too.
        phones.hasHomeContent = true
        phones.placement = .hidden
        #expect(PanelContent.homeCards(modules, arrangement: arrangement).map(\.id) == [.calendar, .claudeAgents])
        #expect(!PanelContent.pages(modules).contains { $0.id == "phones" })
    }

    /// Going to arranging and back, Home moves the boxes it draws and arranging leaves exactly those out: one more
    /// and a box would be missing as Home goes, one fewer and it would be drawn twice.
    @Test func arrangingLeavesOutExactlyTheBoxesHomeDraws() {
        let modules = appModules()
        let phones = modules.first { $0.id == "phones" }!
        let arrangement = HomeArrangement(boxes: [("phones", box(1, 0, .large))])
        #expect(PanelContent.drawnOnHome(modules, arrangement: arrangement) == [.calendar, .claudeAgents, "phones"])
        phones.hasHomeContent = false
        #expect(PanelContent.drawnOnHome(modules, arrangement: arrangement) == [.calendar, .claudeAgents])
        // Arranging draws it too, and it comes and goes with the grid.
        let editable = PanelContent.editable(modules, arrangement: arrangement)
        #expect(PanelContent.homeCards(modules, arrangement: editable, all: true, filled: false).map(\.id).contains("phones"))
        // With nothing stored Home draws every card of today's, with content or not.
        #expect(PanelContent.drawnOnHome(modules, arrangement: nil) == Set(PanelContent.seed(modules).boxes.map(\.id)))
    }

    /// Home's box in its cell and arranging's are the same size in the same place, and get a grip by the same rule,
    /// so one can stand in for the other unseen.
    @Test func homesBoxInItsCellIsWhereAndWhatArrangingDraws() {
        let modules = appModules()
        let arrangement = HomeArrangement(boxes: [(.calendar, box(0, 0, .small)), (.nowPlaying, box(1, 0, .tall))])
        let editable = PanelContent.editable(modules, arrangement: arrangement)
        let home = PanelContent.drawnHome(modules, arrangement: arrangement, filled: false)
        let editor = PanelContent.homeCards(modules, arrangement: editable, all: true, filled: false)
        #expect(!home.isEmpty)
        for card in home {
            let twin = editor.first { $0.id == card.id }
            #expect(twin?.frame == card.frame)
            #expect(card.frame.size == PanelLayout.boxSize(for: card.box.size))
            #expect(twin.map { PanelContent.resizable($0, in: editable) } == PanelContent.resizable(card, in: editable))
        }
    }

    /// Home is an extra: every module that is switched on has its tab, on Home or not, in the same order either way.
    @Test func everyModuleSwitchedOnHasATabOnHomeOrNot() {
        let modules = appModules()
        let expected: [ModuleID] = [.shelf, .clipboard, .colour, "phones", .convert, .nowPlaying, .calendar, .claudeAgents]
        let tabs = PanelContent.pages(modules).map(\.id)
        #expect(tabs == expected)
        for arrangement in [
            HomeArrangement(boxes: [("phones", box(1, 0, .large))], tabs: [.calendar]),
            HomeArrangement(boxes: [(.shelf, box(0, 0, .full))]),
            PanelContent.seed(modules),
        ] {
            let onHome = PanelContent.homeCards(modules, arrangement: arrangement).map(\.id)
            #expect(!onHome.isEmpty)
            #expect(onHome.allSatisfy(tabs.contains), "\(onHome)")
        }
        for module in modules { #expect(PanelContent.pageModule(module.id, in: modules)?.id == module.id) }
        #expect(PanelContent.pageModule(nil, in: modules) == nil)
    }

    /// Double-clicking a box selects its module's tab, the one it always has: the tab row stays as it was, with that
    /// tab once, and the state machine opens its page.
    @Test func doubleClickingABoxSelectsItsExistingTab() {
        let modules = appModules()
        let arrangement = HomeArrangement(boxes: [("phones", box(1, 0, .large))])
        #expect(PanelContent.homeCards(modules, arrangement: arrangement).contains { $0.id == "phones" })
        let tabs = PanelContent.pages(modules)
        #expect(tabs.filter { $0.id == "phones" }.count == 1)
        var machine = NotchStateMachine()
        _ = machine.send(.click, now: .now)
        _ = machine.send(.selectPage("phones"), now: .now)
        #expect(machine.page == "phones")
        #expect(PanelContent.pages(modules) == tabs)
    }

    /// "–" takes a box off Home and nothing else: the module keeps its tab.
    @Test func takingABoxOffHomeKeepsItsTab() {
        let modules = appModules()
        let arrangement = PanelContent.resolved(HomeArrangement(boxes: [("phones", box(1, 0, .large))]), modules)
        let off = arrangement.removing("phones")
        #expect(off.box("phones") == nil && off.entry("phones") != nil)
        #expect(!PanelContent.homeCards(modules, arrangement: off).contains { $0.id == "phones" })
        #expect(PanelContent.pages(modules).contains { $0.id == "phones" })
    }

    /// Arrangements stored when a module off Home was "a tab instead" read as "not on Home": the module keeps its tab
    /// and stays switched on. A module switched off then stays off, with its entry kept for when it comes back.
    @Test func storedTabOnlyEntriesReadAsNotOnHome() throws {
        let modules = appModules()
        let json = #"{"entries":[{"id":"calendar"},{"id":"phones","box":{"column":1,"row":0,"size":{"columns":2,"rows":2}}}]}"#
        let stored = try JSONDecoder().decode(HomeArrangement.self, from: Data(json.utf8))
        let resolved = PanelContent.resolved(stored, modules)
        #expect(resolved.box(.calendar) == nil && resolved.box("phones") == box(1, 0, .large))
        #expect(PanelContent.pages(modules).contains { $0.id == .calendar })
        // Switched off: neither a box nor a tab, and the entry stays.
        let on = PanelContent.enabled(modules, disabled: ["phones"])
        #expect(!PanelContent.homeCards(on, arrangement: stored).contains { $0.id == "phones" })
        #expect(!PanelContent.pages(on).contains { $0.id == "phones" })
        // An edit saved meanwhile keeps its entry: its box while the cells are free, else off Home (here the cards
        // whose default boxes it covered came back into them).
        #expect(PanelContent.resolved(stored, on).keeping(othersFrom: stored).entry("phones") != nil)
        let freed = HomeArrangement(boxes: [(.calendar, box(0, 0, .small))], tabs: [.nowPlaying, .convert, .claudeAgents])
        #expect(freed.keeping(othersFrom: stored).box("phones") == box(1, 0, .large))
    }

    @Test func plusListsEveryModuleThatIsNotOnHome() {
        let modules = appModules()
        let arrangement = HomeArrangement(boxes: [("phones", box(1, 0, .large)), (.calendar, box(0, 0, .small))])
        let listed: [ModuleID] = PanelContent.addable(modules, to: arrangement).map(\.id)
        let onHome: Set<ModuleID> = ["phones", .calendar]
        let rest: [ModuleID] = modules.map(\.id).filter { !onHome.contains($0) }
        #expect(listed == rest)
    }

    @Test func aModuleSwitchedOffIsNeitherDrawnNorInTheWay() {
        let modules = appModules().filter { $0.id != .convert }
        let arrangement = HomeArrangement(boxes: [(.convert, box(2, 0, .tall)), (.calendar, box(0, 0, .small))])
        #expect(!PanelContent.homeCards(modules, arrangement: arrangement).contains { $0.id == .convert })
        #expect(!PanelContent.pages(modules).contains { $0.id == .convert })
    }

    @Test func theArrangementIsStoredUnderItsKey() {
        #expect(NotchSettings.homeArrangement.name == "notch.homeArrangement" && NotchSettings.homeArrangement.defaultValue == nil)
    }

    // MARK: First run

    /// A fresh install's Home, as drawn: three 1×2 columns, Claude's only when Claude Code is set up, else Convert's;
    /// the one left out keeps its tab, and every other module is off Home.
    @Test func aFreshInstallStartsWithThreeColumns() throws {
        let modules = appModules()
        for hasClaudeCode in [true, false] {
            let settings = SettingsStore.ephemeral()
            FirstRun.prepareHome(settings, hasClaudeCode: hasClaudeCode)
            let drawn = PanelContent.resolved(try #require(settings.get(NotchSettings.homeArrangement)), modules)
            let third: ModuleID = hasClaudeCode ? .claudeAgents : .convert
            #expect(Set(drawn.boxes.map(\.id)) == [.calendar, .nowPlaying, third])
            #expect(drawn.box(.calendar) == box(0, 0, .tall))
            #expect(drawn.box(.nowPlaying) == box(1, 0, .tall))
            #expect(drawn.box(third) == box(2, 0, .tall))
            #expect(drawn.box(hasClaudeCode ? .convert : .claudeAgents) == nil)
            #expect(PanelContent.pages(modules).count == modules.count, "every module keeps its tab")
        }
    }

    /// Only a fresh install: an arrangement already stored is never replaced, and an install that answered the welcome
    /// (or its Settings note) keeps the Home it has.
    @Test func theStartingHomeNeverReplacesAnother() {
        let stored = HomeArrangement(boxes: [(.shelf, box(0, 0, .full))])
        let arranged = SettingsStore.ephemeral()
        arranged.set(NotchSettings.homeArrangement, stored)
        FirstRun.prepareHome(arranged, hasClaudeCode: true)
        #expect(arranged.get(NotchSettings.homeArrangement) == stored)

        let onboarded = SettingsStore.ephemeral()
        onboarded.set(FirstRun.onboarded, true)
        FirstRun.prepareHome(onboarded, hasClaudeCode: true)
        #expect(onboarded.get(NotchSettings.homeArrangement) == nil)
        #expect(FirstRun.onboarded.name == "app.onboarded")
    }

    // MARK: Band

    @Test func tabsThatDoNotFitTheLeadingSideGoInTheMoreMenu() {
        #expect(BandLayout.capacity(26) == 1)
        #expect(BandLayout.capacity(55) == 1 && BandLayout.capacity(56) == 2)
        #expect(BandLayout.capacity(0) == 0)
        let side: CGFloat = 233
        #expect(BandLayout.capacity(side) == 7)
        #expect(BandLayout.leadingTabs(4, leadingWidth: side) == (4, false))
        #expect(BandLayout.leadingTabs(6, leadingWidth: side) == (6, false), "Home and six tabs fill it exactly")
        #expect(BandLayout.leadingTabs(7, leadingWidth: side) == (5, true), "one more, and the last place is More")
        #expect(BandLayout.leadingTabs(9, leadingWidth: side) == (5, true))
        #expect(BandLayout.leadingTabs(3, leadingWidth: 10) == (0, true))
    }

    /// All eleven modules on, every one a tab: on each display, at the standard grid (the narrowest panel), the leading side
    /// holds Home, what fits and More, and nothing goes across the notch.
    @Test func elevenTabsFitTheBand() {
        let air = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1024, height: 665), visibleFrame: CGRect(x: 0, y: 0, width: 1024, height: 632),
            safeTop: 33, auxLeft: CGRect(x: 0, y: 632, width: 437, height: 33), auxRight: CGRect(x: 587, y: 632, width: 437, height: 33)
        )
        for metrics in [ScreenMetrics.mbp14Default, .mbp14MoreSpace, air] {
            let layout = NotchGeometry.layout(metrics: metrics, state: .expanded)
            let notch = layout.notchRect.size
            let body = NotchGeometry.bodyWidth(.expanded, notch: notch, hasActivity: true, grid: HomeGrid.standard, arranging: false)
            let side = (body - notch.width) / 2
            let width = side - PanelLayout.contentInsets.leading
            let split = BandLayout.leadingTabs(11, leadingWidth: width)
            let places = 1 + split.shown + (split.more ? 1 : 0)
            #expect(places <= BandLayout.capacity(width), "\(metrics.frame.width): \(split)")
            #expect(split.shown >= 3, "\(metrics.frame.width): a few tabs still show beside Home")
        }
    }

    /// Cards that show the size they were given.
    static func cards() -> [FakeModule] {
        func card(_ id: ModuleID, _ title: String, _ symbol: String, _ placement: PanelPlacement, _ sizes: [HomeSize]) -> FakeModule {
            let module = FakeModule(id, title: title, symbol: symbol, placement: placement, view: AnyView(SizeCard(title: title, symbol: symbol)))
            module.homeSizes = HomeSizes(minimums: sizes)
            return module
        }
        return [
            card(.convert, "Convert", "photo", .dashboard(.trailing), [.tall, .large]),
            card(.nowPlaying, "Now Playing", "music.note", .dashboard(.center), [.tall, .large, .small]),
            card(.calendar, "Next meeting", "calendar", .dashboard(.leadingTop), [.small, .wide, .banner]),
            card(.claudeAgents, "Claude", "sparkles", .dashboard(.leadingBottom), [.small, .tall]),
            card("phones", "Phones", "iphone.gen3", .page(order: 55), [.large, .full]),
        ]
    }
}

/// A card that prints the box size it was given.
private struct SizeCard: View {
    let title: String
    let symbol: String
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        GlassCard {
            SectionHeader(title, symbol: symbol)
            Text(verbatim: size?.description ?? "tab").notchStyle(.caption)
            Spacer(minLength: 0)
        }
    }
}
