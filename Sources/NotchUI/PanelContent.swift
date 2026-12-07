import CoreGraphics
import NotchCore

/// Positions of the Home dashboard cards inside `PanelLayout.pageSize`.
///
/// Cards always get exactly `PanelLayout.cardSize(for:)`. Columns that have no card are removed and the remaining
/// columns are centred; a lone leading card keeps its own (top or bottom) position.
public enum DashboardLayout {
    public static func frames(for slots: Set<DashboardSlot>, in area: CGSize = PanelLayout.pageSize) -> [DashboardSlot: CGRect] {
        let gap = PanelLayout.gap
        var columns: [[DashboardSlot]] = []
        let leading = [DashboardSlot.leadingTop, .leadingBottom].filter(slots.contains)
        if !leading.isEmpty { columns.append(leading) }
        if slots.contains(.center) { columns.append([.center]) }
        if slots.contains(.trailing) { columns.append([.trailing]) }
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

    /// Today's Home as an arrangement, for the first edit: each card in its slot's row and size, in the column today's
    /// Home draws it in, and every other module not on Home. Home closes up the columns that have no card and centres
    /// the rest (`DashboardLayout`): three fill the grid, and one is centred on its middle column. Two cannot be centred
    /// on whole cells, so they take the first two, and are drawn half a column right (`homeOffset`), where they were.
    static func seed(_ modules: [any NotchModule]) -> HomeArrangement {
        let cards = dashboard(modules)
        let columns = [[DashboardSlot.leadingTop, .leadingBottom], [.center], [.trailing]]
            .filter { column in cards.contains { column.contains($0.slot) } }
        let first = columns.count == 1 ? 1 : 0
        var boxes: [ModuleID: HomeBox] = [:]
        for card in cards {
            guard let index = columns.firstIndex(where: { $0.contains(card.slot) }) else { continue }
            var box = card.slot.homeBox
            box.column = first + index
            boxes[card.id] = box
        }
        return HomeArrangement(entries: modules.map { HomeArrangement.Entry(id: $0.id, box: boxes[$0.id]) })
    }

    /// `homeOffset` with nothing stored: half a column with two columns of cards, else none.
    static func seedOffset(_ modules: [any NotchModule]) -> CGFloat {
        homeOffset(modules, arrangement: nil)
    }

    /// How far right Home draws its boxes, so the columns they cover sit in the middle of the grid, as today's Home
    /// centres its cards: half a column for each empty column more on the right than on the left (left when negative),
    /// at most half a column either way. Arranging starts with the panel moved by as much, so no box moves; on Done
    /// the panel is centred again and Home draws them here.
    ///
    /// Drawn, not stored: two columns of a three-column grid cannot be centred on whole cells, and a stored offset would
    /// change what an arrangement means. The boxes counted are those drawn for the modules that are on, whether or not
    /// they have content now, so a widget with nothing to show does not move the others. Half a column is the room the
    /// window keeps beyond the columns arranging can add (`NotchGeometry.maxArrangingOffset`); a wider gap, only
    /// possible where one widget was left at the edge of three columns or a module was switched off, is centred as far
    /// as that goes.
    static func homeOffset(_ modules: [any NotchModule], arrangement: HomeArrangement?) -> CGFloat {
        let drawn = editable(modules, arrangement: arrangement)
        let columns = drawn.boxes.map(\.box.columns)
        guard let first = columns.map(\.lowerBound).min(), let last = columns.map(\.upperBound).max() else { return 0 }
        let halves = max(-1, min(1, (drawn.grid.columns - last) - first))
        return CGFloat(halves) * HomeGrid.pitch.width / 2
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

    /// The boxes to draw. A module that is hidden, or has nothing for Home now, is left out, and its cells stay empty;
    /// `all` keeps them (the editor shows every box). Home centres them (`homeOffset`); the editor draws them on its
    /// grid (`centred` false), in a panel moved by as much.
    static func homeCards(
        _ modules: [any NotchModule], arrangement: HomeArrangement, all: Bool = false, centred: Bool = true
    ) -> [HomeCard] {
        let resolved = resolved(arrangement, modules)
        let offset = centred ? homeOffset(modules, arrangement: arrangement) : 0
        return modules.compactMap { module in
            guard let box = resolved.box(module.id) else { return nil }
            if !all, module.placement == .hidden || !module.hasHomeContent { return nil }
            return HomeCard(id: module.id, box: box, frame: HomeGrid.frame(for: box).offsetBy(dx: offset, dy: 0), module: module)
        }
    }
}

/// How the band's icons share its two sides: Home and the tabs on the leading side, as many as fit, and the rest on
/// the trailing side before the panel's own buttons.
enum BandLayout {
    static let iconSize: CGFloat = 26
    static let spacing = Tokens.Spacing.xs
    /// Between the last tab and the panel's own buttons (Arrange and Settings).
    static let groupGap = Tokens.Spacing.s

    /// How many icons fit in `width`.
    static func capacity(_ width: CGFloat) -> Int {
        max(0, Int(((width + spacing) / (iconSize + spacing)).rounded(.down)))
    }

    /// How many of `tabs` go on the leading side (after Home); the rest go on the trailing side.
    static func leadingTabs(_ tabs: Int, leadingWidth: CGFloat) -> Int {
        min(tabs, max(0, capacity(leadingWidth) - 1))
    }
}
