import NotchCore
import SwiftUI

/// Home while it is being arranged: every box, with "–" to take it off Home and a handle to resize it; dragging a box
/// moves it. Free cells are outlined. The cards' own controls are off. Every change is stored at once.
///
/// Past the grid's left, right and bottom edges, in the room the panel makes while arranging, a "+" shows while the
/// pointer is there: it adds an empty column there, or a row below (up to `HomeGrid.maximum`), which stays until
/// arranging ends. A column grows the panel to its own side, so the boxes stay under the pointer.
struct HomeEditView: View {
    let model: NotchViewModel
    /// The grid the page is sized for.
    let grid: HomeSize
    /// The room around the grid the panel made for the "+" buttons (`PanelLayout.arrangingMargins`), or none.
    let margins: CGSize
    /// The box being moved or resized, and how far the pointer has gone.
    @State private var gesture: EditGesture?
    /// The tap on reaching a resize's smallest or largest size.
    @State private var stopFeedback = ResizeStopFeedback()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Both "+" past the edges, shown without the pointer there (for snapshots).
    private let showsAddButtons: Bool

    init(
        model: NotchViewModel, grid: HomeSize = HomeGrid.standard, margins: CGSize = PanelLayout.arrangingMargins,
        showsAddButtons: Bool = false
    ) {
        self.model = model
        self.grid = grid
        self.margins = margins
        self.showsAddButtons = showsAddButtons
    }

    var body: some View {
        let current = PanelContent.editable(model.modules, arrangement: model.arrangement)
        let cards = PanelContent.homeCards(model.modules, arrangement: current, all: true)
        ZStack(alignment: .topLeading) {
            ForEach(Self.freeCells(current), id: \.self) { cell in
                let frame = HomeGrid.frame(for: cell)
                RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
                    .strokeBorder(Tokens.Colors.cardStroke, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
            // Where the dragged box lands, filled; where the boxes it moves go, outlined.
            ForEach(moveTargets(in: current), id: \.id) { item in
                let frame = HomeGrid.frame(for: item.box)
                let shape = RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
                shape.fill(item.id == gesture?.id ? Tokens.Colors.accentWash : .clear)
                    .overlay { shape.strokeBorder(Tokens.Colors.accent, lineWidth: item.id == gesture?.id ? 1.5 : 1) }
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .motion(Motion.quick, value: item.box)
            }
            if let preview = resizePreview(in: current) {
                ResizeTarget(preview: preview)
            }
            ForEach(cards) { card in
                box(card, in: current)
            }
            if model.addingToHome {
                AddList(entries: PanelContent.addable(model.modules, to: current)) { id in
                    guard let added = PanelContent.adding(id, to: current, modules: model.modules) else { return false }
                    Haptics.tick()
                    model.addingToHome = false
                    model.onArrange(added)
                    return true
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .transition(.notchContent(reduceMotion: reduceMotion))
            }
        }
        .frame(width: PanelLayout.pageSize(for: grid).width, height: PanelLayout.pageSize(for: grid).height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
        .motion(Motion.morph, value: current)
        .padding(.horizontal, margins.width)
        .padding(.bottom, margins.height)
        .overlay(alignment: .topLeading) {
            if margins.width > 0, let wider = current.addingColumnAtLeft() {
                AddEdge(label: "Add a column on the left", shown: showsAddButtons) { addColumn(wider, leading: true) }
                    .frame(width: margins.width, height: page.height)
            }
        }
        .overlay(alignment: .topTrailing) {
            if margins.width > 0, let wider = current.addingColumn() {
                AddEdge(label: "Add a column on the right", shown: showsAddButtons) { addColumn(wider, leading: false) }
                    .frame(width: margins.width, height: page.height)
            }
        }
        .overlay(alignment: .bottom) {
            if margins.height > 0, let taller = current.addingRow() {
                AddEdge(label: "Add a row", shown: showsAddButtons) { add(taller) }
                    .frame(width: page.width, height: margins.height)
            }
        }
    }

    static let space = "home.edit"

    private var page: CGSize { PanelLayout.pageSize(for: grid) }
    private func add(_ grown: HomeArrangement) {
        Haptics.tick()
        model.onArrange(grown)
    }

    private func addColumn(_ grown: HomeArrangement, leading: Bool) {
        Haptics.tick()
        model.onAddColumn(grown, leading)
    }

    private func box(_ card: HomeCard, in current: HomeArrangement) -> some View {
        var frame = HomeGrid.frame(for: card.box)
        // Resizing: the box's corner follows the pointer; the snapped size shows behind it.
        if let gesture, gesture.id == card.id, gesture.kind == .resize,
           let preview = current.resizePreview(card.id, dragging: gesture.translation, supported: card.module.homeSizes) {
            frame.size = preview.free
        }
        let moving = gesture?.id == card.id && gesture?.kind == .move ? gesture?.translation ?? .zero : .zero
        let active = gesture?.id == card.id
        return EditableBox(
            card: card, size: card.box.size, lifted: active,
            onRemove: {
                Haptics.tick()
                model.onArrange(current.removing(card.id))
            },
            resize: resizeGesture(card, in: current)
        )
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX + moving.width, y: frame.minY + moving.height)
        .zIndex(active ? 1 : 0)
        .gesture(moveGesture(card, in: current))
    }

    /// The resize in progress, if any: the box's free size and where it would snap.
    private func resizePreview(in current: HomeArrangement) -> HomeResizePreview? {
        guard let gesture, gesture.kind == .resize,
              let module = model.modules.first(where: { $0.id == gesture.id })
        else { return nil }
        return current.resizePreview(gesture.id, dragging: gesture.translation, supported: module.homeSizes)
    }

    /// The arrangement a dragged box would make if let go now: `nil` when refused.
    private func moved(in current: HomeArrangement) -> HomeArrangement? {
        guard let gesture, gesture.kind == .move, let from = current.box(gesture.id) else { return nil }
        let origin = HomeGrid.frame(for: from).origin
        let cell = HomeGrid.snappedCell(
            origin: CGPoint(x: origin.x + gesture.translation.width, y: origin.y + gesture.translation.height),
            size: from.size, grid: current.grid
        )
        return current.moving(gesture.id, toColumn: cell.column, row: cell.row)
    }

    /// Before release, every box the drop would put somewhere new: the dragged one (by a move or a swap) and the
    /// ones it moves, at their new places.
    private func moveTargets(in current: HomeArrangement) -> [(id: ModuleID, box: HomeBox)] {
        guard let moved = moved(in: current) else { return [] }
        return moved.boxes.filter { current.box($0.id) != $0.box }
    }

    /// The arrangement after a resize released with the corner `translation` from where it was grabbed; `nil` when
    /// refused (the snapped size would overlap another box).
    private func resized(_ card: HomeCard, by translation: CGSize, in current: HomeArrangement) -> HomeArrangement? {
        guard let preview = current.resizePreview(card.id, dragging: translation, supported: card.module.homeSizes),
              preview.allowed
        else { return nil }
        return current.resizing(card.id, toward: preview.target.size, supported: card.module.homeSizes)
    }

    private func moveGesture(_ card: HomeCard, in current: HomeArrangement) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
            .onChanged { value in
                gesture = EditGesture(id: card.id, kind: .move, translation: value.translation)
            }
            .onEnded { value in
                defer { Motion.animate(Motion.morph) { gesture = nil } }
                if let moved = moved(in: current), moved != current {
                    Haptics.tick()
                    model.onArrange(moved)
                }
            }
    }

    private func resizeGesture(_ card: HomeCard, in current: HomeArrangement) -> AnyGesture<DragGesture.Value> {
        AnyGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    gesture = EditGesture(id: card.id, kind: .resize, translation: value.translation)
                    let preview = current.resizePreview(card.id, dragging: value.translation, supported: card.module.homeSizes)
                    stopFeedback.update(atStop: preview?.atStop ?? false, perform: Haptics.tick)
                }
                .onEnded { value in
                    // From the pointer's free size to the snapped one (or back, when refused), with the kit's spring.
                    defer {
                        stopFeedback = ResizeStopFeedback()
                        Motion.animate(Motion.morph) { gesture = nil }
                    }
                    if let resized = resized(card, by: value.translation, in: current), resized != current {
                        Haptics.tick()
                        model.onArrange(resized)
                    }
                }
        )
    }

    /// The cells no box covers.
    static func freeCells(_ arrangement: HomeArrangement) -> [HomeBox] {
        let taken = arrangement.boxes.map(\.box)
        return (0..<arrangement.grid.rows).flatMap { row in
            (0..<arrangement.grid.columns).compactMap { column in
                let cell = HomeBox(column: column, row: row, size: .small)
                return taken.contains { $0.overlaps(cell) } ? nil : cell
            }
        }
    }
}

private struct EditGesture: Equatable {
    enum Kind { case move, resize }
    let id: ModuleID
    let kind: Kind
    let translation: CGSize
}

/// Behind a box being resized, the size it will snap to on release: tinted with the accent, or, when that size would
/// overlap another box and release will change nothing, dashed in the warning colour.
private struct ResizeTarget: View {
    let preview: HomeResizePreview

    var body: some View {
        let frame = HomeGrid.frame(for: preview.target)
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
        Group {
            if preview.allowed {
                shape.fill(Tokens.Colors.accentWash)
                    .overlay { shape.strokeBorder(Tokens.Colors.accent, lineWidth: 1.5) }
            } else {
                shape.fill(Tokens.Colors.warningWash)
                    .overlay { shape.strokeBorder(Tokens.Colors.warning, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
        .motion(Motion.morph, value: preview.target)
        .motion(Motion.quick, value: preview.allowed)
        .accessibilityHidden(true)
    }
}

/// The room past one edge of the grid while arranging: a quiet "+" while the pointer is in it, brighter on its own
/// hover, that adds a column or row.
private struct AddEdge: View {
    let label: String
    /// Shown without the pointer there (for snapshots).
    let shown: Bool
    let action: () -> Void
    @State private var hovering = false
    @State private var onButton = false

    var body: some View {
        Color.clear
            .contentShape(.rect)
            .overlay {
                if hovering || shown {
                    GlassIconButton("plus", label: label, size: PanelLayout.addButtonSize, tint: onButton ? .primary : .secondary, action: action)
                        .onHover { onButton = $0 }
                        .transition(.opacity)
                }
            }
            .onHover { hovering = $0 }
            .motion(Motion.quick, value: hovering)
            .motion(Motion.quick, value: onButton)
    }
}

/// One box in edit mode: the module's own view, inert, with "–" at the top leading corner and the resize handle at
/// the bottom trailing one.
private struct EditableBox: View {
    let card: HomeCard
    let size: HomeSize
    let lifted: Bool
    let onRemove: () -> Void
    let resize: AnyGesture<DragGesture.Value>

    var body: some View {
        card.module.panelView()
            .environment(\.homeBoxSize, size)
            .allowsHitTesting(false)
            // While its corner is dragged the box is drawn at the pointer's free size, its content still at its own.
            .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
                    .strokeBorder(lifted ? Tokens.Colors.accent : Tokens.Colors.cardStroke, lineWidth: lifted ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous))
            .overlay(alignment: .topLeading) {
                GlassIconButton("minus", label: "Take off Home", size: 22, action: onRemove)
                    .padding(Tokens.Spacing.xs)
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(NotchTextStyle.label.font)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .frame(width: 22, height: 22)
                    .background(Tokens.Colors.cardFillHover, in: .circle)
                    .overlay { Circle().strokeBorder(Tokens.Colors.cardStroke, lineWidth: 1) }
                    .padding(Tokens.Spacing.xs)
                    .contentShape(.rect)
                    .gesture(resize)
                    .help("Drag to resize")
                    .accessibilityLabel("Resize \(card.module.title)")
            }
            .scaleEffect(lifted ? 1.02 : 1)
            .motion(Motion.press, value: lifted)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(card.module.title), \(size.description)")
    }
}

/// The "+" list: every module that is not on Home. A pick makes room for itself; only when Home is full of boxes at
/// their smallest does the list say so.
private struct AddList: View {
    let entries: [PageEntry]
    /// Puts the module on Home; false when there was no room even after making some.
    let onAdd: (ModuleID) -> Bool
    @State private var full = false

    var body: some View {
        GlassCard(padding: Tokens.Spacing.s, spacing: Tokens.Spacing.xs) {
            if entries.isEmpty {
                EmptyState(symbol: "square.grid.2x2", title: "Everything is on Home", message: "Every module has a box.", compact: true)
            } else {
                SectionHeader("Add to Home", symbol: "plus")
                if full {
                    Text("Home is full. Remove a box to add another.")
                        .notchStyle(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
                if entries.count > Self.unscrolledRows {
                    ScrollView(.vertical, showsIndicators: false) { rows }
                } else {
                    rows
                }
            }
        }
        // Opaque under the glass, so the boxes beneath do not show through the list.
        .background(Tokens.Colors.notchBlack, in: RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous))
        .frame(width: 220)
        .frame(maxHeight: PanelLayout.pageSize.height)
        .fixedSize(horizontal: true, vertical: entries.count <= Self.unscrolledRows)
    }

    /// Rows that fit under the header in the grid's height without scrolling.
    static let unscrolledRows = 4

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                Button { full = !onAdd(entry.id) } label: {
                    Label(entry.title, systemImage: entry.symbol)
                        .notchStyle(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }
}
