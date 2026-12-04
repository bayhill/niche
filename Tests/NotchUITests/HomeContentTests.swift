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
        make(.phones, .page(order: 55), [.large, .full]),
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
        // A wide card wins the center and trailing columns, as it does on today's Home.
        let wide = FakeModule("w", placement: .dashboard(.wide))
        let withWide = PanelContent.seed(modules + [wide])
        #expect(withWide.box("w") == box(1, 0, .large) && withWide.box(.convert) == nil && withWide.box(.nowPlaying) == nil)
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
        let phones = modules.first { $0.id == .phones }!
        let arrangement = HomeArrangement(boxes: [(.phones, box(1, 0, .large))])
        #expect(PanelContent.homeCards(modules, arrangement: arrangement).map(\.id) == [.calendar, .claudeAgents, .phones])
        phones.hasHomeContent = false
        #expect(PanelContent.homeCards(modules, arrangement: arrangement).map(\.id) == [.calendar, .claudeAgents])
        #expect(PanelContent.homeCards(modules, arrangement: arrangement, all: true).map(\.id) == [.calendar, .claudeAgents, .phones])
        // Its cells stay its own: nothing else moves in.
        #expect(PanelContent.resolved(arrangement, modules).box(.nowPlaying) == nil)
        // A hidden placement wins too.
        phones.hasHomeContent = true
        phones.placement = .hidden
        #expect(PanelContent.homeCards(modules, arrangement: arrangement).map(\.id) == [.calendar, .claudeAgents])
        #expect(!PanelContent.pages(modules).contains { $0.id == .phones })
    }

    /// Home is an extra: every module that is switched on has its tab, on Home or not, in the same order either way.
    @Test func everyModuleSwitchedOnHasATabOnHomeOrNot() {
        let modules = appModules()
        let expected: [ModuleID] = [.shelf, .clipboard, .colour, .phones, .convert, .nowPlaying, .calendar, .claudeAgents]
        let tabs = PanelContent.pages(modules).map(\.id)
        #expect(tabs == expected)
        for arrangement in [
            HomeArrangement(boxes: [(.phones, box(1, 0, .large))], tabs: [.calendar]),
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
        let arrangement = HomeArrangement(boxes: [(.phones, box(1, 0, .large))])
        #expect(PanelContent.homeCards(modules, arrangement: arrangement).contains { $0.id == .phones })
        let tabs = PanelContent.pages(modules)
        #expect(tabs.filter { $0.id == .phones }.count == 1)
        var machine = NotchStateMachine()
        _ = machine.send(.click, now: .now)
        _ = machine.send(.selectPage(.phones), now: .now)
        #expect(machine.page == .phones)
        #expect(PanelContent.pages(modules) == tabs)
    }

    /// "–" takes a box off Home and nothing else: the module keeps its tab.
    @Test func takingABoxOffHomeKeepsItsTab() {
        let modules = appModules()
        let arrangement = PanelContent.resolved(HomeArrangement(boxes: [(.phones, box(1, 0, .large))]), modules)
        let off = arrangement.removing(.phones)
        #expect(off.box(.phones) == nil && off.entry(.phones) != nil)
        #expect(!PanelContent.homeCards(modules, arrangement: off).contains { $0.id == .phones })
        #expect(PanelContent.pages(modules).contains { $0.id == .phones })
    }

    /// Arrangements stored when a module off Home was "a tab instead" read as "not on Home": the module keeps its tab
    /// and stays switched on. A module switched off then stays off, with its entry kept for when it comes back.
    @Test func storedTabOnlyEntriesReadAsNotOnHome() throws {
        let modules = appModules()
        let json = #"{"entries":[{"id":"calendar"},{"id":"phones","box":{"column":1,"row":0,"size":{"columns":2,"rows":2}}}]}"#
        let stored = try JSONDecoder().decode(HomeArrangement.self, from: Data(json.utf8))
        let resolved = PanelContent.resolved(stored, modules)
        #expect(resolved.box(.calendar) == nil && resolved.box(.phones) == box(1, 0, .large))
        #expect(PanelContent.pages(modules).contains { $0.id == .calendar })
        // Switched off: neither a box nor a tab, and the entry stays.
        let on = PanelContent.enabled(modules, disabled: ["phones"])
        #expect(!PanelContent.homeCards(on, arrangement: stored).contains { $0.id == .phones })
        #expect(!PanelContent.pages(on).contains { $0.id == .phones })
        // An edit saved meanwhile keeps its entry: its box while the cells are free, else off Home (here the cards
        // whose default boxes it covered came back into them).
        #expect(PanelContent.resolved(stored, on).keeping(othersFrom: stored).entry(.phones) != nil)
        let freed = HomeArrangement(boxes: [(.calendar, box(0, 0, .small))], tabs: [.nowPlaying, .convert, .claudeAgents])
        #expect(freed.keeping(othersFrom: stored).box(.phones) == box(1, 0, .large))
    }

    @Test func plusListsEveryModuleThatIsNotOnHome() {
        let modules = appModules()
        let arrangement = HomeArrangement(boxes: [(.phones, box(1, 0, .large)), (.calendar, box(0, 0, .small))])
        let listed: [ModuleID] = PanelContent.addable(modules, to: arrangement).map(\.id)
        let onHome: Set<ModuleID> = [.phones, .calendar]
        let rest: [ModuleID] = modules.map(\.id).filter { !onHome.contains($0) }
        #expect(listed == rest)
    }

    @Test func aModuleSwitchedOffIsNeitherDrawnNorInTheWay() {
        let modules = appModules().filter { $0.id != .convert }
        let arrangement = HomeArrangement(boxes: [(.convert, box(2, 0, .tall)), (.calendar, box(0, 0, .small))])
        #expect(!PanelContent.homeCards(modules, arrangement: arrangement).contains { $0.id == .convert })
        #expect(!PanelContent.pages(modules).contains { $0.id == .convert })
    }

    // MARK: Migration

    @Test func theOldPhonesSettingBecomesAnArrangementOnce() throws {
        let settings = SettingsStore.ephemeral()
        let modules = appModules()
        settings.set(HomeMigration.phonesOnHome, true)
        HomeMigration.run(settings: settings, modules: modules)
        let stored = try #require(settings.get(NotchSettings.homeArrangement))
        #expect(stored.box(.phones) == box(1, 0, .large))
        #expect(stored.entry(.nowPlaying)?.box == nil && stored.entry(.convert)?.box == nil && stored.entry(.convert) != nil)
        #expect(stored.box(.calendar) == box(0, 0, .small) && stored.box(.claudeAgents) == box(0, 1, .small))
        #expect(!settings.get(HomeMigration.phonesOnHome))
        #expect(PanelContent.pages(modules).count == modules.count)
        // A second run changes nothing.
        settings.set(NotchSettings.homeArrangement, HomeArrangement(boxes: [(.shelf, box(0, 0, .full))]))
        HomeMigration.run(settings: settings, modules: modules)
        #expect(settings.get(NotchSettings.homeArrangement)?.box(.shelf) == box(0, 0, .full))
    }

    @Test func withoutTheOldSettingOrWithPhonesOffHomeStaysAsItWas() {
        let settings = SettingsStore.ephemeral()
        HomeMigration.run(settings: settings, modules: appModules())
        #expect(settings.get(NotchSettings.homeArrangement) == nil)
        settings.set(HomeMigration.phonesOnHome, true)
        HomeMigration.run(settings: settings, modules: appModules().filter { $0.id != .phones })
        #expect(settings.get(NotchSettings.homeArrangement) == nil)
        #expect(!settings.get(HomeMigration.phonesOnHome), "removed either way")
        #expect(HomeMigration.phonesOnHome.name == "phones.showOnHome")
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

    @Test func tabsThatDoNotFitTheLeadingSideGoToTheTrailingSide() {
        #expect(BandLayout.capacity(26) == 1)
        #expect(BandLayout.capacity(55) == 1 && BandLayout.capacity(56) == 2)
        #expect(BandLayout.capacity(0) == 0)
        let side: CGFloat = 233
        #expect(BandLayout.capacity(side) == 7)
        #expect(BandLayout.leadingTabs(4, leadingWidth: side) == 4)
        #expect(BandLayout.leadingTabs(6, leadingWidth: side) == 6)
        #expect(BandLayout.leadingTabs(9, leadingWidth: side) == 6)
        #expect(BandLayout.leadingTabs(3, leadingWidth: 10) == 0)
    }

    /// All eleven modules on, every one a tab: on each display, at the standard grid (the narrowest panel), the leading side
    /// holds Home and what fits, and the trailing side the rest with Edit and Settings.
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
            let leading = BandLayout.leadingTabs(11, leadingWidth: side - PanelLayout.contentInsets.leading)
            let trailing = 11 - leading
            #expect(trailing + 2 <= BandLayout.capacity(side - PanelLayout.contentInsets.trailing), "\(metrics.frame.width): \(leading) + \(trailing)")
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
