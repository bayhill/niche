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
        module.homeSizes = sizes
        return module
    }
    return [
        make(.convert, .dashboard(.trailing), [.tall, .large, .full]),
        make(.shelf, .page(order: 10), [.full, .large]),
        make(.clipboard, .page(order: 20), [.full, .large]),
        make(.nowPlaying, .dashboard(.center), [.tall, .large, .full]),
        make(.calendar, .dashboard(.leadingTop), [.small, .wide, .banner]),
        make(.claudeAgents, .dashboard(.leadingBottom), [.small, .tall, .wide, .large]),
        make(.colour, .page(order: 40), [.full]),
        make(.phones, .page(order: 55), [.large, .full]),
    ]
}

@Suite("Arranged Home")
@MainActor
struct HomeContentTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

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
        #expect(!PanelContent.pages(modules, arrangement: arrangement).contains { $0.id == .phones })
    }

    @Test func everyModuleOffHomeIsATabPagesFirstThenFormerCards() {
        let modules = appModules()
        let arrangement = HomeArrangement(boxes: [(.phones, box(1, 0, .large))], tabs: [.calendar])
        let tabs = PanelContent.pages(modules, arrangement: arrangement).map(\.id)
        #expect(tabs == [.shelf, .clipboard, .colour, .convert, .nowPlaying, .calendar])
        #expect(PanelContent.pageModule(.nowPlaying, in: modules, arrangement: arrangement)?.id == .nowPlaying)
        #expect(PanelContent.pageModule(nil, in: modules, arrangement: arrangement) == nil)
        // Without an arrangement, as before.
        #expect(PanelContent.pages(modules, arrangement: nil).map(\.id) == [.shelf, .clipboard, .colour, .phones])
    }

    /// Double-clicking a box opens its module's page: every module has one, and while it is open its icon joins the
    /// tabs, last, so Home's icon is the way back.
    @Test func aModuleOnHomeHasAPageWithATabOnlyWhileItIsOpen() {
        let modules = appModules()
        let arrangement = HomeArrangement(boxes: [(.phones, box(1, 0, .large))], tabs: [.calendar])
        for module in modules {
            #expect(PanelContent.pageModule(module.id, in: modules, arrangement: arrangement)?.id == module.id)
            #expect(PanelContent.pageModule(module.id, in: modules, arrangement: nil)?.id == module.id)
        }
        #expect(!PanelContent.pages(modules, arrangement: arrangement).contains { $0.id == .phones })
        let open = PanelContent.pages(modules, arrangement: arrangement, open: .phones).map(\.id)
        #expect(open == [.shelf, .clipboard, .colour, .convert, .nowPlaying, .calendar, .phones])
        // A module that already has a tab keeps its place; Home itself adds nothing.
        #expect(PanelContent.pages(modules, arrangement: arrangement, open: .shelf) == PanelContent.pages(modules, arrangement: arrangement))
        #expect(PanelContent.pages(modules, arrangement: arrangement, open: nil) == PanelContent.pages(modules, arrangement: arrangement))
        // Today's Home too: Now Playing's card opens its page.
        #expect(PanelContent.pages(modules, arrangement: nil, open: .nowPlaying).last?.id == .nowPlaying)
        // A hidden module has none.
        let hidden = FakeModule("hidden", placement: .hidden)
        #expect(PanelContent.pageModule("hidden", in: modules + [hidden], arrangement: arrangement) == nil)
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
        #expect(!PanelContent.pages(modules, arrangement: arrangement).contains { $0.id == .convert })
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
        let tabs = PanelContent.pages(modules, arrangement: stored).map(\.id)
        #expect(tabs == [.shelf, .clipboard, .colour, .convert, .nowPlaying])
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

    // MARK: Snapshots

    @Test func snapshots() throws {
        let size = PanelLayout.pageSize
        let modules = Self.cards()
        try ViewSnapshot.write(HomeView(modules: modules, arrangement: nil), size: size, to: Self.dir.appending(path: "home-today.png"))
        let custom = HomeArrangement(
            boxes: [("phones", box(0, 0, .large)), (.claudeAgents, box(2, 0, .tall))], tabs: [.calendar, .nowPlaying, .convert]
        )
        try ViewSnapshot.write(HomeView(modules: modules, arrangement: custom), size: size, to: Self.dir.appending(path: "home-custom.png"))
        let banner = HomeArrangement(boxes: [(.calendar, box(0, 0, .banner)), (.nowPlaying, box(0, 1, .small))])
        try ViewSnapshot.write(HomeView(modules: modules, arrangement: banner), size: size, to: Self.dir.appending(path: "home-banner.png"))
        print("snapshots in \(Self.dir.path)")
    }

    /// Cards that show the size they were given.
    static func cards() -> [FakeModule] {
        func card(_ id: ModuleID, _ title: String, _ symbol: String, _ placement: PanelPlacement, _ sizes: [HomeSize]) -> FakeModule {
            let module = FakeModule(id, title: title, symbol: symbol, placement: placement, view: AnyView(SizeCard(title: title, symbol: symbol)))
            module.homeSizes = sizes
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
