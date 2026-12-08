import NotchCore
import SwiftUI

/// Home while it is being arranged: every box, a little smaller and hushed, with "–" on its top leading corner to
/// take it off Home and a grip on its bottom trailing one to resize it; dragging a box moves it. The cells no box
/// covers are faint placeholders. The cards' own controls are off. Every change is stored at once.
///
/// A box lifts under the pointer as it is pressed and follows it without delay. While it is moved the others are
/// drawn where a drop would put them (`HomeArrangement.moving(_:draggedBy:)`, the same answer the drop uses), so
/// they make way as the pointer goes, and a slot shows where the box lands. With Reduce Motion nothing makes way:
/// the places a drop would change are outlined instead (`displayed`).
///
/// Past the grid's left, right and bottom edges, in the room the panel makes while arranging, a quiet "+" adds an
/// empty column there, or a row below (up to `HomeGrid.maximum`), which stays until arranging ends. A column grows
/// the panel to its own side, so the boxes stay under the pointer.
struct HomeEditView: View {
    let model: NotchViewModel
    /// The grid the page is sized for.
    let grid: HomeSize
    /// The room around the grid the panel made for the "+" buttons (`PanelLayout.arrangingMargins`), or none.
    let margins: CGSize
    /// The box being moved or resized, and how far the pointer has gone.
    @State private var gesture: EditGesture?
    /// The box last picked up: it stays above the others while it settles into its cell.
    @State private var lastLifted: ModuleID?
    /// The tap on reaching a resize's smallest or largest size.
    @State private var stopFeedback = ResizeStopFeedback()
    /// The tap as a moved box snaps to a new place.
    @State private var snapFeedback: MoveSnapFeedback?
    /// Bumped when a gesture is ended for SwiftUI (`endStrandedGesture`): the boxes are made anew, so SwiftUI lets go of
    /// the gesture it still holds, which would otherwise keep every other click in the panel from landing.
    @State private var boxGeneration = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Home is in view over this one, moving its boxes to their cells or away from them (`PageContainer`): the boxes
    /// Home draws are left out here.
    @Environment(\.homeArrangingBoxesHidden) private var boxesHidden

    /// Both "+" past the edges, shown in full without the pointer there (for snapshots).
    private let showsAddButtons: Bool
    /// Whether the primary mouse button is down now; tests hand in their own.
    private let buttonIsDown: @MainActor () -> Bool

    init(
        model: NotchViewModel, grid: HomeSize = HomeGrid.standard, margins: CGSize = PanelLayout.arrangingMargins,
        showsAddButtons: Bool = false,
        buttonIsDown: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    ) {
        self.model = model
        self.grid = grid
        self.margins = margins
        self.showsAddButtons = showsAddButtons
        self.buttonIsDown = buttonIsDown
    }

    var body: some View {
        let current = PanelContent.editable(model.modules, arrangement: model.arrangement)
        let cards = PanelContent.homeCards(model.modules, arrangement: current, all: true, filled: false)
        let dropped = gesture?.dropped
        let shown = Self.displayed(current, dropped: dropped, reduceMotion: reduceMotion)
        let onHome = boxesHidden ? PanelContent.drawnOnHome(model.modules, arrangement: model.arrangement) : []
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(Self.freeCells(shown), id: \.self) { cell in
                    Placeholder(frame: HomeGrid.frame(for: cell))
                }
                if reduceMotion {
                    // Nothing makes way: where the dragged box lands, filled; where the boxes it moves go, outlined.
                    ForEach(Self.changes(from: current, to: dropped), id: \.id) { item in
                        MoveOutline(frame: HomeGrid.frame(for: item.box), landing: item.id == gesture?.id)
                    }
                } else if let id = gesture?.id, let landing = dropped?.box(id) {
                    LandingSlot(frame: HomeGrid.frame(for: landing))
                }
            }
            .motion(Motion.morph, value: shown)
            .motion(Motion.morph, value: dropped)
            if let preview = resizePreview(in: current) {
                ResizeTarget(preview: preview)
            }
            ForEach(cards) { card in
                let hidden = onHome.contains(card.id)
                box(card, at: shown.box(card.id) ?? card.box, in: current, waits: hidden)
                    .id(boxGeneration)
                    // At once, whatever else the same update animates: Home's box is exactly over this one as they
                    // trade places, so nothing is seen to change.
                    .animation(nil) { $0.opacity(hidden ? 0 : 1) }
                    .allowsHitTesting(!hidden)
            }
        }
        // A box is held only while the button is: should the release never reach the gesture, the box still lands.
        .task(id: gesture?.id) {
            guard gesture != nil, await ButtonRelease.wait(isDown: buttonIsDown) else { return }
            endStrandedGesture()
        }
        .frame(width: PanelLayout.pageSize(for: grid).width, height: PanelLayout.pageSize(for: grid).height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
        .motion(Motion.morph, value: current)
        .padding(.horizontal, margins.width)
        .padding(.bottom, margins.height)
        // Behind the grid: a box's controls reach a little past its corners, and stay above the rooms' hover areas.
        .background(alignment: .topLeading) {
            if margins.width > 0, let wider = current.addingColumnAtLeft() {
                AddEdge(label: "Add Column on Left", shown: showsAddButtons) { addColumn(wider, leading: true) }
                    .frame(width: margins.width, height: page.height)
                    .offset(x: -PanelLayout.addButtonShift(margin: margins.width, inset: PanelLayout.contentInsets.leading))
            }
        }
        .background(alignment: .topTrailing) {
            if margins.width > 0, let wider = current.addingColumn() {
                AddEdge(label: "Add Column on Right", shown: showsAddButtons) { addColumn(wider, leading: false) }
                    .frame(width: margins.width, height: page.height)
                    .offset(x: PanelLayout.addButtonShift(margin: margins.width, inset: PanelLayout.contentInsets.trailing))
            }
        }
        .background(alignment: .bottom) {
            if margins.height > 0, let taller = current.addingRow() {
                AddEdge(label: "Add Row Below", shown: showsAddButtons) { add(taller) }
                    .frame(width: page.width, height: margins.height)
                    .offset(y: PanelLayout.addButtonShift(margin: margins.height, inset: PanelLayout.contentInsets.bottom))
            }
        }
    }

    static let space = "home.edit"

    /// What is above what: the box under the pointer, then the one settling into its cell, then the rest.
    private enum Layer {
        static let resting = 0.0
        static let settling = 1.0
        static let lifted = 2.0
    }

    /// The arrangement the boxes are drawn in while one is moved: the one a drop would make now (`dropped`; `nil`
    /// when nothing is moved or the place is refused), so the others make way as it goes. With Reduce Motion they
    /// stay where they are until the drop.
    static func displayed(_ current: HomeArrangement, dropped: HomeArrangement?, reduceMotion: Bool) -> HomeArrangement {
        reduceMotion ? current : dropped ?? current
    }

    /// Every box `next` puts somewhere new: the moved one and the ones it moves, at their new places.
    static func changes(from current: HomeArrangement, to next: HomeArrangement?) -> [(id: ModuleID, box: HomeBox)] {
        next?.boxes.filter { current.box($0.id) != $0.box } ?? []
    }

    private var page: CGSize { PanelLayout.pageSize(for: grid) }
    private func add(_ grown: HomeArrangement) {
        Haptics.tick()
        model.onArrange(grown)
    }

    private func addColumn(_ grown: HomeArrangement, leading: Bool) {
        Haptics.tick()
        model.onAddColumn(grown, leading)
    }

    /// One box, at `place`: its own, or where it makes way to while another is moved. Always in its cells, and in its
    /// resting look: Home's own boxes do the moving between Home and here (`PageContainer`), and `waits` is true
    /// while this one is left out under Home's.
    private func box(_ card: HomeCard, at place: HomeBox, in current: HomeArrangement, waits: Bool) -> some View {
        let lift = gesture?.id == card.id ? gesture?.kind : nil
        // The box under the pointer stays at its own place plus the pointer's travel: only a drop puts it elsewhere.
        var frame = HomeGrid.frame(for: lift == nil ? place : card.box)
        // Resizing: the box's corner follows the pointer, and its content is drawn at the size it lands on.
        var landing = card.box.size
        let resting = frame.size
        if lift == .resize, let gesture,
           let preview = current.resizePreview(card.id, dragging: gesture.translation, supported: card.module.homeSizes) {
            frame.size = preview.free
            landing = preview.landing.size
        }
        let travel = lift == .move ? gesture?.translation ?? .zero : .zero
        // Scaled about the resting box's centre, wherever the dragged corner takes the frame: about the frame's own
        // centre, its top-left corner would drift as the frame grew.
        let anchor = UnitPoint(x: resting.width / 2 / frame.width, y: resting.height / 2 / frame.height)
        return EditableBox(
            card: card, size: landing, waits: waits, lift: lift, scaleAnchor: anchor,
            resizable: PanelContent.resizable(card, in: current),
            onRemove: {
                Haptics.tick()
                model.onArrange(current.removing(card.id))
            },
            move: moveGesture(card, in: current), resize: resizeGesture(card, in: current)
        )
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX + travel.width, y: frame.minY + travel.height)
        // Springs a box that makes way, and never the pointer's travel: the lifted box's place does not change.
        .motion(Motion.morph, value: lift == nil ? place : card.box)
        .zIndex(lift != nil ? Layer.lifted : lastLifted == card.id ? Layer.settling : Layer.resting)
    }

    /// The resize in progress, if any: the box's free size and where it would snap.
    private func resizePreview(in current: HomeArrangement) -> HomeResizePreview? {
        guard let gesture, gesture.kind == .resize,
              let module = model.modules.first(where: { $0.id == gesture.id })
        else { return nil }
        return current.resizePreview(gesture.id, dragging: gesture.translation, supported: module.homeSizes)
    }

    /// The arrangement after a resize released with the corner `translation` from where it was grabbed; `nil` when
    /// refused (the snapped size would overlap another box).
    private func resized(_ card: HomeCard, by translation: CGSize, in current: HomeArrangement) -> HomeArrangement? {
        guard let preview = current.resizePreview(card.id, dragging: translation, supported: card.module.homeSizes),
              preview.allowed
        else { return nil }
        return current.resizing(card.id, toward: preview.target.size, supported: card.module.homeSizes)
    }

    /// From the press itself, so the box lifts under the pointer before it has moved.
    private func moveGesture(_ card: HomeCard, in current: HomeArrangement) -> AnyGesture<DragGesture.Value> {
        AnyGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    let dropped = current.moving(card.id, draggedBy: value.translation)
                    if gesture?.id != card.id {
                        lastLifted = card.id
                        snapFeedback = MoveSnapFeedback(at: card.box)
                    }
                    gesture = EditGesture(id: card.id, kind: .move, translation: value.translation, dropped: dropped)
                    snapFeedback?.update(landing: dropped?.box(card.id), perform: Haptics.tick)
                }
                .onEnded { value in
                    // Already ended for SwiftUI (`endStrandedGesture`), or another box's.
                    guard gesture?.id == card.id else { return }
                    endMove(card.id, by: value.translation, in: current)
                }
        )
    }

    /// A move let go with the pointer `translation` from where it was pressed: from under the pointer into its cell
    /// (or back, when refused), with the kit's spring.
    private func endMove(_ id: ModuleID, by translation: CGSize, in current: HomeArrangement) {
        defer {
            snapFeedback = nil
            Motion.animate(Motion.morph) { gesture = nil }
        }
        if let moved = current.moving(id, draggedBy: translation), moved != current {
            Haptics.tick()
            model.onArrange(moved)
        }
    }

    private func resizeGesture(_ card: HomeCard, in current: HomeArrangement) -> AnyGesture<DragGesture.Value> {
        AnyGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    lastLifted = card.id
                    gesture = EditGesture(id: card.id, kind: .resize, translation: value.translation, dropped: nil)
                    let preview = current.resizePreview(card.id, dragging: value.translation, supported: card.module.homeSizes)
                    stopFeedback.update(atStop: preview?.atStop ?? false, perform: Haptics.tick)
                }
                .onEnded { value in
                    // Already ended for SwiftUI (`endStrandedGesture`), or another box's.
                    guard gesture?.id == card.id else { return }
                    endResize(card, by: value.translation, in: current)
                }
        )
    }

    /// A resize let go with the corner `translation` from where it was grabbed: from the pointer's free size to the
    /// snapped one (or back, when refused), with the kit's spring.
    private func endResize(_ card: HomeCard, by translation: CGSize, in current: HomeArrangement) {
        defer {
            stopFeedback = ResizeStopFeedback()
            Motion.animate(Motion.morph) { gesture = nil }
        }
        if let resized = resized(card, by: translation, in: current), resized != current {
            Haptics.tick()
            model.onArrange(resized)
        }
    }

    /// The button is up but the gesture never heard: the release went to another window, or SwiftUI dropped the
    /// gesture. The box lands where it was last shown, as on a release there, and the boxes are made anew so SwiftUI
    /// lets go too. Until then the box stayed lifted under a pointer that had let go, and no click in the panel landed,
    /// Done included.
    private func endStrandedGesture() {
        guard let gesture else { return }
        let current = PanelContent.editable(model.modules, arrangement: model.arrangement)
        switch gesture.kind {
        case .move:
            endMove(gesture.id, by: gesture.translation, in: current)
        case .resize:
            if let card = PanelContent.homeCards(model.modules, arrangement: current, all: true, filled: false).first(where: { $0.id == gesture.id }) {
                endResize(card, by: gesture.translation, in: current)
            } else {
                self.gesture = nil
            }
        }
        boxGeneration += 1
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

/// The wait for the primary button to be let go while a box is held, for a release that never reaches its gesture.
enum ButtonRelease {
    /// How long the button must have been up before a gesture SwiftUI has not ended is ended for it. A release that
    /// does reach the gesture ends it well within this.
    static let grace: Duration = .milliseconds(250)
    static let interval: Duration = .milliseconds(30)

    /// `true` once `isDown` has said no for `grace`; `false` when cancelled first, as when the gesture ends.
    @MainActor static func wait(isDown: () -> Bool) async -> Bool {
        await wait(isDown: isDown, clock: ContinuousClock())
    }

    /// `wait(isDown:)` timed by `clock`, which tests step by hand.
    @MainActor static func wait<C: Clock<Duration>>(isDown: () -> Bool, clock: C) async -> Bool {
        var upSince: C.Instant?
        while !Task.isCancelled {
            if isDown() {
                upSince = nil
            } else if let upSince {
                if upSince.duration(to: clock.now) >= grace { return true }
            } else {
                upSince = clock.now
            }
            do { try await clock.sleep(for: interval) } catch { return false }
        }
        return false
    }
}

extension View {
    /// Takes exactly the room it is offered and draws the view from its top-left corner, however large the view is.
    ///
    /// While a box's corner is dragged its content is laid out at the size a release lands on, which is larger than
    /// the box until the pointer gets there. A plain `.frame(maxWidth: .infinity, maxHeight: .infinity)` grows to a
    /// larger child, and the box's own frame then centred the box: past half a cell, as the snap went to the next size,
    /// the box jumped up and left, then slid back as the pointer caught up, so a resize felt like a move.
    func inBoxFromTopLeading() -> some View {
        frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct EditGesture: Equatable {
    enum Kind { case move, resize }
    let id: ModuleID
    let kind: Kind
    let translation: CGSize
    /// A move: the arrangement a drop would make now; `nil` when the place is refused, and for a resize.
    let dropped: HomeArrangement?
}

extension EnvironmentValues {
    /// Home's boxes fill its width as themselves (true), or sit in their cells looking as arranging draws them at
    /// rest (`ArrangedLook`; false). Going from one to the other is the whole move to arranging and back
    /// (`PageContainer`).
    @Entry var homeFilled = true
    /// True while Home is in view over arranging: the boxes Home draws are left out of arranging, which has them
    /// again the moment Home, with its boxes in their cells, goes (`PageContainer`).
    @Entry var homeArrangingBoxesHidden = false
}

/// The "–" on a box's top leading corner, past the corner by `badgeOverhang`.
private struct RemoveBadge: View {
    let title: String
    let action: () -> Void

    var body: some View {
        let look = Tokens.Arranging.self
        GlassIconButton("minus", label: "Remove \(title) from Home", size: look.badgeSize, action: action)
            .offset(x: -look.badgeOverhang, y: -look.badgeOverhang)
    }
}

/// On one of Home's own boxes: how arranging draws a box at rest (`EditableBox`), reached with whatever moves the
/// box to its cell. The content hushes, the outline comes up and the box shrinks with the move; the "–" and the grip
/// follow a moment later, so they land as the box does, and go first on the way back. Only a picture of the
/// controls: the working ones are arranging's, which takes over from a box that looks the same.
struct ArrangedLook: ViewModifier {
    let arranged: Bool
    let title: String
    /// The box has another size to go to: it shows a grip.
    let resizable: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far past a box Home's content may draw at rest: further than anything does.
    private static let unclipped: CGFloat = 1000

    func body(content: Content) -> some View {
        let look = Tokens.Arranging.self
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
        let arrival = Motion.resolve(
            arranged ? Motion.lift.delay(look.controlsDelay) : Motion.quick, reduceMotion: reduceMotion
        )
        content
            .opacity(arranged ? look.hush : 1)
            // Arranging clips a box to its outline, which softens the outline's edge; Home at rest clips nothing.
            .clipShape(arranged ? AnyShape(shape) : AnyShape(Rectangle().inset(by: -Self.unclipped)))
            .overlay { shape.strokeBorder(Tokens.Colors.cardStroke, lineWidth: 1).opacity(arranged ? 1 : 0) }
            .overlay(alignment: .topLeading) {
                ZStack {
                    if arranged {
                        RemoveBadge(title: title, action: {})
                            .transition(reduceMotion ? .opacity : .scale(scale: look.badgeArrival).combined(with: .opacity))
                    }
                }
                .animation(arrival, value: arranged)
            }
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    if arranged, resizable { ResizeGrip().transition(.opacity) }
                }
                .animation(arrival, value: arranged)
            }
            .scaleEffect(arranged && !reduceMotion ? look.restScale : 1)
            .allowsHitTesting(!arranged)
            .accessibilityHidden(arranged)
    }
}

/// A cell no box covers: faint, so the grid reads without competing with the boxes.
private struct Placeholder: View {
    let frame: CGRect

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
        shape.fill(Tokens.Arranging.placeholderFill)
            .overlay { shape.strokeBorder(Tokens.Colors.hairline, lineWidth: 1) }
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .transition(.opacity)
            .accessibilityHidden(true)
    }
}

/// Where the box being moved lands if let go now. It slides from place to place as the pointer goes.
private struct LandingSlot: View {
    let frame: CGRect

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
        shape.fill(Tokens.Arranging.slotFill)
            .overlay { shape.strokeBorder(Tokens.Colors.cardStroke, lineWidth: 1) }
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .transition(.opacity)
            .accessibilityHidden(true)
    }
}

/// With Reduce Motion, a place a drop would change: the moved box's filled, the others' outlined. It fades in and out.
private struct MoveOutline: View {
    let frame: CGRect
    let landing: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
        shape.fill(landing ? Tokens.Colors.accentWash : .clear)
            .overlay { shape.strokeBorder(Tokens.Colors.accent, lineWidth: landing ? Tokens.Arranging.targetLine : 1) }
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .transition(.opacity)
            .accessibilityHidden(true)
    }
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
                    .overlay { shape.strokeBorder(Tokens.Colors.accent, lineWidth: Tokens.Arranging.targetLine) }
            } else {
                shape.fill(Tokens.Colors.warningWash)
                    .overlay {
                        shape.strokeBorder(
                            Tokens.Colors.warning,
                            style: StrokeStyle(lineWidth: Tokens.Arranging.targetLine, dash: Tokens.Arranging.refusedDash)
                        )
                    }
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
        .motion(Motion.morph, value: preview.target)
        .motion(Motion.lift, value: preview.allowed)
        .accessibilityHidden(true)
    }
}

/// The room past one edge of the grid while arranging: a "+" that adds a column or row, quiet until the pointer is in
/// the room and brighter on its own hover.
private struct AddEdge: View {
    let label: String
    /// Shown in full without the pointer there (for snapshots).
    let shown: Bool
    let action: () -> Void
    @State private var hovering = false
    @State private var onButton = false

    var body: some View {
        Color.clear
            .contentShape(.rect)
            .overlay {
                GlassIconButton("plus", label: label, size: PanelLayout.addButtonSize, tint: onButton ? .primary : .secondary, action: action)
                    .onHover { onButton = $0 }
                    .opacity(hovering || shown ? 1 : Tokens.Arranging.quiet)
            }
            .onHover { hovering = $0 }
            .motion(Motion.lift, value: hovering)
            .motion(Motion.lift, value: onButton)
    }
}

/// One box in edit mode: the module's own view, inert and hushed, with "–" on the top leading corner and the resize
/// grip on the bottom trailing one. Pressed, it lifts: full strength, a brighter rim, and larger while it is moved.
private struct EditableBox: View {
    let card: HomeCard
    /// The size its content is drawn at: its own, or while its corner is dragged the size a release lands on.
    let size: HomeSize
    /// It is left out for now, under Home's own box (`homeArrangingBoxesHidden`): what its content does as it first
    /// appears is done at once, so it is at rest when it is shown.
    var waits = false
    /// How the pointer holds it, if it does.
    let lift: EditGesture.Kind?
    /// The point it scales about: the resting box's centre, so a resize keeps its top-left corner still.
    let scaleAnchor: UnitPoint
    /// It has another size to go to from where it is.
    let resizable: Bool
    let onRemove: () -> Void
    let move: AnyGesture<DragGesture.Value>
    let resize: AnyGesture<DragGesture.Value>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let look = Tokens.Arranging.self
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
        let lifted = lift != nil
        // Not while it is moved: the box alone is under the pointer, and its controls come back as it lands.
        let controls = lift != .move
        let content = PanelLayout.boxSize(for: size)
        card.module.panelView()
            .environment(\.homeBoxSize, size)
            .environment(\.homeBoxRoom, content)
            .allowsHitTesting(false)
            .transaction { if waits { $0.animation = nil } }
            .opacity(lifted ? 1 : look.hush)
            .frame(width: content.width, height: content.height)
            .background(lifted ? look.liftBacking : .clear, in: shape)
            .clipShape(shape)
            // While its corner is dragged the outline follows the pointer, and the content is laid out at the size a
            // release lands on, from the box's top-left corner, springing to each new size as the snap changes.
            .motion(Motion.morph, value: size)
            .inBoxFromTopLeading()
            .overlay { shape.strokeBorder(lifted ? look.liftRim : Tokens.Colors.cardStroke, lineWidth: 1) }
            .shadow(
                color: lift == .move ? look.liftShadow : .clear, radius: look.liftShadowRadius, y: look.liftShadowDrop
            )
            .contentShape(shape)
            .gesture(move)
            // Beside the box's own gesture, not inside it: a press on a control never lifts the box.
            .overlay(alignment: .topLeading) {
                RemoveBadge(title: card.module.title, action: onRemove)
                    .scaleEffect(controls || reduceMotion ? 1 : look.badgeArrival)
                    .opacity(controls ? 1 : 0)
                    .allowsHitTesting(controls)
            }
            .overlay(alignment: .bottomTrailing) {
                // Only a box with another size to go to has a grip.
                if resizable {
                    ResizeGrip(active: lift == .resize)
                        .gesture(resize)
                        // A drawn arc, not a control: made one element so the label lands on it.
                        .accessibilityElement()
                        .accessibilityLabel("Resize \(card.module.title)")
                        .opacity(controls ? 1 : 0)
                        .allowsHitTesting(controls)
                }
            }
            .scaleEffect(scale, anchor: scaleAnchor)
            .motion(Motion.lift, value: lift)
            .accessibilityElement(children: .contain)
            // "1 by 2", as it is said: `HomeSize.description`'s "×" is read aloud as "times".
            .accessibilityLabel("\(card.module.title) widget")
            .accessibilityValue("\(size.columns) by \(size.rows)")
    }

    /// Smaller than on Home while arranging, larger while moved; a resize keeps the resting scale, so the corner
    /// stays under the pointer. With Reduce Motion the box keeps its size.
    private var scale: CGFloat {
        if reduceMotion { return 1 }
        return lift == .move ? Tokens.Arranging.liftScale : Tokens.Arranging.restScale
    }
}
