import CoreGraphics
import NotchCore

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

    /// The tabs: every module given (the switched-on ones) that has a panel, whether or not it is also on Home, by
    /// `tabOrder`, ties keeping module order. Home is an extra; only switching a module off takes its tab away.
    static func pages(_ modules: [any NotchModule]) -> [PageEntry] {
        modules.enumerated()
            .compactMap { index, module -> (Int, Int, PageEntry)? in
                guard module.placement != .hidden else { return nil }
                return (module.tabOrder, index, PageEntry(id: module.id, title: module.title, symbol: module.symbol))
            }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            .map(\.2)
    }

    /// The first module claiming each slot, in slot order.
    static func dashboard(_ modules: [any NotchModule]) -> [DashboardCard] {
        var taken: [DashboardSlot: any NotchModule] = [:]
        for module in modules {
            if case .dashboard(let slot) = module.placement, taken[slot] == nil { taken[slot] = module }
        }
        return DashboardSlot.allCases.compactMap { slot in
            taken[slot].map { DashboardCard(id: $0.id, slot: slot, module: $0) }
        }
    }

    /// The module whose tab `id` names: any module given that has a panel.
    static func pageModule(_ id: ModuleID?, in modules: [any NotchModule]) -> (any NotchModule)? {
        guard let id, let module = modules.first(where: { $0.id == id }), module.placement != .hidden else { return nil }
        return module
    }

    // MARK: Arranged Home

    /// What resolving an arrangement needs from each module, in module order.
    static func homeModules(_ modules: [any NotchModule]) -> [HomeArrangement.Module] {
        modules.map { HomeArrangement.Module(id: $0.id, defaultBox: $0.placement.defaultHomeBox, sizes: $0.homeSizes) }
    }

    /// The stored arrangement as drawn for these (switched-on) modules: every one a box or not on Home.
    static func resolved(_ arrangement: HomeArrangement, _ modules: [any NotchModule]) -> HomeArrangement {
        arrangement.resolved(for: homeModules(modules))
    }

    /// Today's Home as an arrangement, for the first edit: each card in its slot's row and size, and every other module
    /// not on Home. The columns that have no card are closed up: three fill the grid, two take the first two, and one
    /// takes the middle one. Home fills its width with whichever columns they are (`homeCards`), so where they sit in
    /// the grid only shows while arranging.
    static func seed(_ modules: [any NotchModule]) -> HomeArrangement {
        let cards = dashboard(modules)
        let columns = [[DashboardSlot.leadingTop, .leadingBottom], [.center], [.trailing]]
            .filter { column in cards.contains { column.contains($0.slot) } }
        let first = columns.count == 1 ? 1 : 0
        var boxes: [ModuleID: HomeBox] = [:]
        for card in cards {
            guard let index = columns.firstIndex(where: { $0.contains(card.slot) }),
                var box = PanelPlacement.dashboard(card.slot).defaultHomeBox
            else { continue }
            box.column = first + index
            boxes[card.id] = box
        }
        return HomeArrangement(entries: modules.map { HomeArrangement.Entry(id: $0.id, box: boxes[$0.id]) })
    }

    /// What the editor starts from: the stored arrangement as drawn, or today's Home when nothing is stored yet.
    static func editable(_ modules: [any NotchModule], arrangement: HomeArrangement?) -> HomeArrangement {
        arrangement.map { resolved($0, modules) } ?? seed(modules)
    }

    /// Modules "+" can put on Home: every one that is not on it yet and allows some size. Room is made on a pick.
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

    /// One item in the band's "+" menu while arranging: a module not on Home, and Home with it added (`adding`), or
    /// `nil` when there is no room for it even after making some, so the item is offered but cannot be picked.
    struct AddChoice: Identifiable {
        let entry: PageEntry
        let added: HomeArrangement?
        var id: ModuleID { entry.id }
    }

    /// The "+" menu's items, decided before it opens: a menu closes on a pick, so a refusal cannot be said after one.
    static func addChoices(_ modules: [any NotchModule], to arrangement: HomeArrangement) -> [AddChoice] {
        addable(modules, to: arrangement).map { AddChoice(entry: $0, added: adding($0.id, to: arrangement, modules: modules)) }
    }

    /// Home is full: something could be added, but nothing has room even after making some.
    static func homeIsFull(_ choices: [AddChoice]) -> Bool {
        !choices.isEmpty && choices.allSatisfy { $0.added == nil }
    }

    /// The boxes Home draws: the stored arrangement's, or with nothing stored today's Home (`seed`), every card of
    /// which is drawn, as it always was, whether or not it has content now. `filled` false draws them on the grid
    /// instead, as arranging does, for the moment one turns into the other.
    static func drawnHome(_ modules: [any NotchModule], arrangement: HomeArrangement?, filled: Bool = true) -> [HomeCard] {
        if let arrangement { return homeCards(modules, arrangement: arrangement, filled: filled) }
        return homeCards(modules, arrangement: seed(modules), all: true, filled: filled)
    }

    /// The modules whose boxes Home draws itself. Going to arranging and back, these are the boxes Home moves, so
    /// arranging leaves its own out while Home is in view; the ones only arranging draws (a widget with nothing for
    /// Home now) come and go with its grid.
    static func drawnOnHome(_ modules: [any NotchModule], arrangement: HomeArrangement?) -> Set<ModuleID> {
        Set(drawnHome(modules, arrangement: arrangement, filled: false).map(\.id))
    }

    /// Whether `card` has another size to go to from where it is in `arrangement`: only then does it get a grip.
    static func resizable(_ card: HomeCard, in arrangement: HomeArrangement) -> Bool {
        card.module.homeSizes.spans(upTo: arrangement.room(card.box)).count > 1
    }

    /// The boxes to draw. A module that is hidden, or has nothing for Home now, is left out, and its cells stay empty;
    /// `all` keeps them (the editor shows every box). Home fills its width (`filledFrame`); the editor draws them on
    /// its grid (`filled` false).
    static func homeCards(
        _ modules: [any NotchModule], arrangement: HomeArrangement, all: Bool = false, filled: Bool = true
    ) -> [HomeCard] {
        let resolved = resolved(arrangement, modules)
        let used = filled ? usedColumns(resolved) : []
        return modules.compactMap { module in
            guard let box = resolved.box(module.id) else { return nil }
            if !all, module.placement == .hidden || !module.hasHomeContent { return nil }
            let frame = filled ? filledFrame(box, usedColumns: used, grid: resolved.grid) : HomeGrid.frame(for: box)
            return HomeCard(id: module.id, box: box, frame: frame, module: module)
        }
    }

    /// The columns some box covers, in order: every box drawn for the modules that are on, whether or not it has
    /// content now, so a widget with nothing to show leaves its cells empty rather than making the others jump.
    static func usedColumns(_ resolved: HomeArrangement) -> [Int] {
        Array(Set(resolved.boxes.flatMap { Array($0.box.columns) })).sorted()
    }

    /// Where Home draws `box`: the columns no box covers (`usedColumns`) are dropped, wherever they are, and the rest
    /// share the grid's width evenly, so a box is as wide as its share of the columns it spans. With every column
    /// used this is the grid's own frame. Rows are the grid's, unchanged. The box keeps its size in cells, which is
    /// what its widget lays out by (`\.homeBoxSize`); it only gets more width.
    static func filledFrame(_ box: HomeBox, usedColumns used: [Int], grid: HomeSize) -> CGRect {
        let onGrid = HomeGrid.frame(for: box)
        guard let first = used.firstIndex(of: box.column), used.count < grid.columns else { return onGrid }
        let gap = PanelLayout.gap
        let width = PanelLayout.boxSize(for: HomeSize(columns: grid.columns, rows: 1)).width
        let column = (width - gap * CGFloat(used.count - 1)) / CGFloat(used.count)
        // Rounded at each edge, so neighbours keep the gap exactly and the last box ends on the grid's edge.
        func edge(_ index: Int) -> CGFloat { (CGFloat(index) * (column + gap)).rounded() }
        let minX = HomeGrid.inset + edge(first)
        let maxX = HomeGrid.inset + edge(first + box.size.columns) - gap
        return CGRect(x: minX, y: onGrid.minY, width: maxX - minX, height: onGrid.height)
    }
}

/// How the band's icons share its two sides: Home and the tabs on the leading side, as many as fit, and the rest in a
/// "More" menu at its end; the trailing side has only the panel's own buttons, so no tab is ever across the notch.
enum BandLayout {
    static let iconSize: CGFloat = 26
    static let spacing = Tokens.Spacing.xs

    /// How many icons fit in `width`.
    static func capacity(_ width: CGFloat) -> Int {
        max(0, Int(((width + spacing) / (iconSize + spacing)).rounded(.down)))
    }

    /// How many of `tabs` show on the leading side after Home, and whether the rest are in the "More" menu, which then
    /// takes the last place. Home and More always fit: every display's leading side holds Home and at least three tabs
    /// (`elevenTabsFitTheBand`), so `(0, true)`, for a side with room for Home alone, is never drawn.
    static func leadingTabs(_ tabs: Int, leadingWidth: CGFloat) -> (shown: Int, more: Bool) {
        let room = max(0, capacity(leadingWidth) - 1)
        if tabs <= room { return (tabs, false) }
        return (max(0, room - 1), true)
    }
}
