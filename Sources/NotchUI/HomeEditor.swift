import NotchCore
import SwiftUI

/// Home while it is being arranged: every box, with "–" to take it off Home and a handle to resize it; dragging a box
/// moves it. Free cells are outlined. The cards' own controls are off. Every change is stored at once.
struct HomeEditView: View {
    let model: NotchViewModel
    /// The box being moved or resized, and how far the pointer has gone.
    @State private var gesture: EditGesture?
    /// The box whose "–" was pressed: it asks "Own tab" or "Off".
    @State private var removing: ModuleID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// - Parameter removing: a box already asking "Own tab" or "Off" (for snapshots).
    init(model: NotchViewModel, removing: ModuleID? = nil) {
        self.model = model
        _removing = State(initialValue: removing)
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
            if let target = target(in: current) {
                let frame = HomeGrid.frame(for: target)
                RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
                    .fill(Tokens.Colors.accentWash)
                    .overlay {
                        RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
                            .strokeBorder(Tokens.Colors.accent, lineWidth: 1.5)
                    }
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .motion(Motion.quick, value: target)
            }
            ForEach(cards) { card in
                box(card, in: current)
            }
            if model.addingToHome {
                AddList(entries: PanelContent.addable(model.modules, to: current)) { id in
                    guard let sizes = model.modules.first(where: { $0.id == id })?.homeSizes,
                          let added = current.adding(id, sizes: sizes) else { return }
                    Haptics.tick()
                    model.addingToHome = false
                    model.onArrange(added)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .transition(.notchContent(reduceMotion: reduceMotion))
            }
        }
        .frame(width: PanelLayout.pageSize.width, height: PanelLayout.pageSize.height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
        .motion(Motion.morph, value: current)
    }

    static let space = "home.edit"

    private func box(_ card: HomeCard, in current: HomeArrangement) -> some View {
        let size = shownBox(card, in: current)
        let frame = HomeGrid.frame(for: size)
        let moving = gesture?.id == card.id && gesture?.kind == .move ? gesture?.translation ?? .zero : .zero
        let active = gesture?.id == card.id
        return EditableBox(
            card: card, size: size.size, removing: removing == card.id, lifted: active,
            onRemove: { removing = removing == card.id ? nil : card.id },
            onOwnTab: {
                removing = nil
                model.onArrange(current.removing(card.id))
            },
            onOff: {
                removing = nil
                model.onArrange(current.removing(card.id))
                model.onSwitchOff(card.id)
            },
            resize: resizeGesture(card, in: current)
        )
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX + moving.width, y: frame.minY + moving.height)
        .zIndex(active ? 1 : 0)
        .gesture(moveGesture(card, in: current))
    }

    /// The box as drawn: while its handle is dragged, the size it would snap to (if allowed).
    private func shownBox(_ card: HomeCard, in current: HomeArrangement) -> HomeBox {
        guard let gesture, gesture.id == card.id, gesture.kind == .resize,
              let resized = resized(card, by: gesture.translation, in: current)
        else { return card.box }
        return resized.box(card.id) ?? card.box
    }

    /// Where a dragged box would land, outlined while it is allowed.
    private func target(in current: HomeArrangement) -> HomeBox? {
        guard let gesture, gesture.kind == .move, let from = current.box(gesture.id) else { return nil }
        let origin = HomeGrid.frame(for: from).origin
        let cell = HomeGrid.snappedCell(
            origin: CGPoint(x: origin.x + gesture.translation.width, y: origin.y + gesture.translation.height), size: from.size
        )
        guard current.moving(gesture.id, toColumn: cell.column, row: cell.row) != nil else { return nil }
        return HomeBox(column: cell.column, row: cell.row, size: from.size)
    }

    private func resized(_ card: HomeCard, by translation: CGSize, in current: HomeArrangement) -> HomeArrangement? {
        let frame = HomeGrid.frame(for: card.box)
        let toward = HomeGrid.snappedSize(CGSize(width: frame.width + translation.width, height: frame.height + translation.height))
        return current.resizing(card.id, toward: toward, supported: card.module.homeSizes)
    }

    private func moveGesture(_ card: HomeCard, in current: HomeArrangement) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
            .onChanged { value in
                removing = nil
                gesture = EditGesture(id: card.id, kind: .move, translation: value.translation)
            }
            .onEnded { value in
                defer { Motion.animate(Motion.morph) { gesture = nil } }
                guard let target = target(in: current) else { return }
                if let moved = current.moving(card.id, toColumn: target.column, row: target.row), moved != current {
                    Haptics.tick()
                    model.onArrange(moved)
                }
            }
    }

    private func resizeGesture(_ card: HomeCard, in current: HomeArrangement) -> AnyGesture<DragGesture.Value> {
        AnyGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    removing = nil
                    gesture = EditGesture(id: card.id, kind: .resize, translation: value.translation)
                }
                .onEnded { value in
                    defer { Motion.animate(Motion.morph) { gesture = nil } }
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
        return (0..<HomeGrid.rows).flatMap { row in
            (0..<HomeGrid.columns).compactMap { column in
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

/// One box in edit mode: the module's own view, inert, with "–" at the top leading corner and the resize handle at
/// the bottom trailing one.
private struct EditableBox: View {
    let card: HomeCard
    let size: HomeSize
    let removing: Bool
    let lifted: Bool
    let onRemove: () -> Void
    let onOwnTab: () -> Void
    let onOff: () -> Void
    let resize: AnyGesture<DragGesture.Value>

    var body: some View {
        card.module.panelView()
            .environment(\.homeBoxSize, size)
            .allowsHitTesting(false)
            .opacity(removing ? 0.35 : 1)
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
                    .strokeBorder(lifted ? Tokens.Colors.accent : Tokens.Colors.cardStroke, lineWidth: lifted ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous))
            .overlay {
                if removing {
                    VStack(spacing: Tokens.Spacing.s) {
                        Text("Take \(card.module.title) off Home").notchStyle(.title).lineLimit(1)
                        HStack(spacing: Tokens.Spacing.s) {
                            GlassButton("Own tab", prominence: .accent, action: onOwnTab).fixedSize()
                            GlassButton("Off", action: onOff).fixedSize()
                        }
                    }
                    // Below the "–", which stays to cancel: room for both in a one-row box.
                    .padding(EdgeInsets(top: 26, leading: Tokens.Spacing.s, bottom: Tokens.Spacing.s, trailing: Tokens.Spacing.s))
                    .transition(.opacity)
                }
            }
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
            .motion(Motion.quick, value: removing)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(card.module.title), \(size.description)")
    }
}

/// The "+" list: modules that are not on Home and have room on it.
private struct AddList: View {
    let entries: [PageEntry]
    let onAdd: (ModuleID) -> Void

    var body: some View {
        GlassCard(padding: Tokens.Spacing.s, spacing: Tokens.Spacing.xs) {
            if entries.isEmpty {
                EmptyState(symbol: "square.grid.2x2", title: "No room on Home", message: "Remove or shrink a box first.", compact: true)
            } else {
                SectionHeader("Add to Home", symbol: "plus")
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
                Button { onAdd(entry.id) } label: {
                    Label(entry.title, systemImage: entry.symbol)
                        .notchStyle(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }
}
