import CoreGraphics
import NotchCore

/// Positions of the Home dashboard cards inside `PanelLayout.pageSize`.
///
/// Cards always get exactly `PanelLayout.cardSize(for:)`. Columns that have no card are removed and the remaining
/// columns are centred; a lone leading card keeps its own (top or bottom) position. A `wide` card takes the place
/// of the center and trailing columns, which then get no frame.
public enum DashboardLayout {
    public static func frames(for slots: Set<DashboardSlot>, in area: CGSize = PanelLayout.pageSize) -> [DashboardSlot: CGRect] {
        let gap = PanelLayout.gap
        var columns: [[DashboardSlot]] = []
        let leading = [DashboardSlot.leadingTop, .leadingBottom].filter(slots.contains)
        if !leading.isEmpty { columns.append(leading) }
        if slots.contains(.wide) {
            columns.append([.wide])
        } else {
            if slots.contains(.center) { columns.append([.center]) }
            if slots.contains(.trailing) { columns.append([.trailing]) }
        }
        guard !columns.isEmpty else { return [:] }

        let widths = columns.map { PanelLayout.cardSize(for: $0[0]).width }
        let total = widths.reduce(0, +) + gap * CGFloat(columns.count - 1)
        var x = ((area.width - total) / 2).rounded(.down)
        var frames: [DashboardSlot: CGRect] = [:]
        for (column, width) in zip(columns, widths) {
            var y: CGFloat = 0
            for slot in column {
                let size = PanelLayout.cardSize(for: slot)
                // A lone bottom card still sits at the bottom so it lines up with where it would normally be.
                if slot == .leadingBottom && column.count == 1 { y = area.height - size.height }
                frames[slot] = CGRect(x: x, y: y, width: size.width, height: size.height)
                y += size.height + gap
            }
            x += width + gap
        }
        return frames
    }
}

/// One card on Home.
struct DashboardCard: Identifiable {
    let id: ModuleID
    let slot: DashboardSlot
    let module: any NotchModule
}

/// One box on Home, from the user's arrangement.
struct HomeCard: Identifiable {
    let id: ModuleID
    let box: HomeBox
    let frame: CGRect
    let module: any NotchModule
}

/// One icon in the band.
struct PageEntry: Identifiable, Equatable {
    let id: ModuleID
    let title: String
    let symbol: String
}

@MainActor
enum PanelContent {
    /// Modules not switched off in `CoreSettings.disabledModules`, in the order given.
    static func enabled(_ modules: [any NotchModule], disabled: [String]) -> [any NotchModule] {
        let off = Set(disabled)
        return modules.filter { !off.contains($0.id.rawValue) }
    }

    /// `.page` modules by `order`, ties keeping module order.
    static func pages(_ modules: [any NotchModule]) -> [PageEntry] {
        modules.enumerated()
            .compactMap { index, module -> (Int, Int, PageEntry)? in
                guard case .page(let order) = module.placement else { return nil }
                return (order, index, PageEntry(id: module.id, title: module.title, symbol: module.symbol))
            }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            .map(\.2)
    }

    /// The first module claiming each slot, in slot order. When a module claims `wide`, the `center` and `trailing`
    /// cards are left out: the wide card covers both columns.
    static func dashboard(_ modules: [any NotchModule]) -> [DashboardCard] {
        var taken: [DashboardSlot: any NotchModule] = [:]
        for module in modules {
            if case .dashboard(let slot) = module.placement, taken[slot] == nil { taken[slot] = module }
        }
        if taken[.wide] != nil {
            taken[.center] = nil
            taken[.trailing] = nil
        }
        return DashboardSlot.allCases.compactMap { slot in
            taken[slot].map { DashboardCard(id: $0.id, slot: slot, module: $0) }
        }
    }

    static func pageModule(_ id: ModuleID?, in modules: [any NotchModule]) -> (any NotchModule)? {
        guard let id, let module = modules.first(where: { $0.id == id }), case .page = module.placement else { return nil }
        return module
    }

    // MARK: Arranged Home

    /// What resolving an arrangement needs from each module, in module order.
    static func homeModules(_ modules: [any NotchModule]) -> [HomeArrangement.Module] {
        modules.map { HomeArrangement.Module(id: $0.id, defaultBox: $0.placement.defaultHomeBox, sizes: $0.homeSizes) }
    }

    /// The stored arrangement as drawn for these (switched-on) modules: every one a box or a tab.
    static func resolved(_ arrangement: HomeArrangement, _ modules: [any NotchModule]) -> HomeArrangement {
        arrangement.resolved(for: homeModules(modules))
    }

    /// Today's Home as an arrangement, for the first edit: each card's slot as its box (a wide card in place of the
    /// center and trailing ones), and every other module a tab.
    static func seed(_ modules: [any NotchModule]) -> HomeArrangement {
        let cards = dashboard(modules)
        let boxes = Dictionary(cards.map { ($0.id, $0.slot.homeBox) }, uniquingKeysWith: { first, _ in first })
        return HomeArrangement(entries: modules.map { HomeArrangement.Entry(id: $0.id, box: boxes[$0.id]) })
    }

    /// What the editor starts from: the stored arrangement as drawn, or today's Home when nothing is stored yet.
    static func editable(_ modules: [any NotchModule], arrangement: HomeArrangement?) -> HomeArrangement {
        arrangement.map { resolved($0, modules) } ?? seed(modules)
    }

    /// Modules "+" can put on Home: every one that is not on it yet and offers some size. Room is made on a pick.
    static func addable(_ modules: [any NotchModule], to arrangement: HomeArrangement) -> [PageEntry] {
        modules.compactMap { module in
            guard module.placement != .hidden, arrangement.box(module.id) == nil, !module.homeSizes.isEmpty else { return nil }
            return PageEntry(id: module.id, title: module.title, symbol: module.symbol)
        }
    }

    /// A pick from "+": the module on Home, with room made for it (`HomeArrangement.adding(_:sizes:makingRoomWith:)`);
    /// `nil` when Home is full of boxes at their smallest.
    static func adding(_ id: ModuleID, to arrangement: HomeArrangement, modules: [any NotchModule]) -> HomeArrangement? {
        guard let module = modules.first(where: { $0.id == id }) else { return nil }
        let sizes = Dictionary(modules.map { ($0.id, $0.homeSizes) }, uniquingKeysWith: { first, _ in first })
        return arrangement.adding(id, sizes: module.homeSizes, makingRoomWith: sizes)
    }

    /// The boxes to draw. A module that is hidden, or has nothing for Home now, is left out, and its cells stay empty;
    /// `all` keeps them (the editor shows every box).
    static func homeCards(_ modules: [any NotchModule], arrangement: HomeArrangement, all: Bool = false) -> [HomeCard] {
        let resolved = resolved(arrangement, modules)
        return modules.compactMap { module in
            guard let box = resolved.box(module.id) else { return nil }
            if !all, module.placement == .hidden || !module.hasHomeContent { return nil }
            return HomeCard(id: module.id, box: box, frame: HomeGrid.frame(for: box), module: module)
        }
    }

    /// With an arrangement, every module that is not on Home and not hidden is a tab: pages by `order`, then former
    /// dashboard cards in module order. Without one, `.page` modules as before. A module on Home has no tab of its
    /// own, except while its page is `open` (reached by double-clicking its box): then it comes last.
    static func pages(_ modules: [any NotchModule], arrangement: HomeArrangement?, open: ModuleID? = nil) -> [PageEntry] {
        let tabs = tabs(modules, arrangement: arrangement)
        guard let open, !tabs.contains(where: { $0.id == open }),
              let module = modules.first(where: { $0.id == open }), module.placement != .hidden
        else { return tabs }
        return tabs + [PageEntry(id: module.id, title: module.title, symbol: module.symbol)]
    }

    private static func tabs(_ modules: [any NotchModule], arrangement: HomeArrangement?) -> [PageEntry] {
        guard let arrangement else { return pages(modules) }
        let resolved = resolved(arrangement, modules)
        return modules.enumerated()
            .compactMap { index, module -> (Int, Int, PageEntry)? in
                guard module.placement != .hidden, resolved.box(module.id) == nil else { return nil }
                let order = if case .page(let order) = module.placement { order } else { Int.max }
                return (order, index, PageEntry(id: module.id, title: module.title, symbol: module.symbol))
            }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            .map(\.2)
    }

    /// The module whose page `id` names: any module that is switched on and not hidden has one, its tab's or, for a
    /// module on Home, the one double-clicking its box opens.
    static func pageModule(_ id: ModuleID?, in modules: [any NotchModule], arrangement: HomeArrangement?) -> (any NotchModule)? {
        guard let id, let module = modules.first(where: { $0.id == id }), module.placement != .hidden else { return nil }
        return module
    }
}

/// How the band's icons share its two sides: Home and the tabs on the leading side, as many as fit, and the rest on
/// the trailing side before the panel's own buttons.
enum BandLayout {
    static let iconSize: CGFloat = 26
    static let spacing = Tokens.Spacing.xs

    /// How many icons fit in `width`.
    static func capacity(_ width: CGFloat) -> Int {
        max(0, Int(((width + spacing) / (iconSize + spacing)).rounded(.down)))
    }

    /// How many of `tabs` go on the leading side (after Home); the rest go on the trailing side.
    static func leadingTabs(_ tabs: Int, leadingWidth: CGFloat) -> Int {
        min(tabs, max(0, capacity(leadingWidth) - 1))
    }
}

/// Moves the old Phones setting ("Show on Home, in place of Now Playing and Convert") into an arrangement, once.
enum HomeMigration {
    /// The setting the arrangement replaced. Read once, then removed.
    static let phonesOnHome = SettingsKey<Bool>("phones.showOnHome", default: false)

    /// When the old setting was on and Phones is switched on, and nothing has been arranged yet: Phones at 2×2 in the
    /// place of Now Playing and Convert, which get tabs of their own. The old setting is removed either way.
    @MainActor
    static func run(settings: SettingsStore, modules: [any NotchModule]) {
        guard settings.get(phonesOnHome) else { return }
        settings.reset(phonesOnHome)
        guard settings.get(NotchSettings.homeArrangement) == nil, modules.contains(where: { $0.id == .phones }) else { return }
        settings.set(NotchSettings.homeArrangement, phonesOnHome(PanelContent.homeModules(modules)))
    }

    /// Every card in its default box, Phones in the wide card's, and the cards it covers on tabs.
    static func phonesOnHome(_ modules: [HomeArrangement.Module]) -> HomeArrangement {
        let phones = DashboardSlot.wide.homeBox
        var entries = [HomeArrangement.Entry(id: .phones, box: phones)]
        for module in modules where module.id != .phones {
            guard let box = module.defaultBox else { continue }
            entries.append(HomeArrangement.Entry(id: module.id, box: box.overlaps(phones) ? nil : box))
        }
        return HomeArrangement(entries: entries)
    }
}
