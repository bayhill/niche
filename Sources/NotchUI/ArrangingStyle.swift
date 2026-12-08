import NotchCore
import SwiftUI

// What arranging Home looks like: NotchUI's own, as no module draws it.

extension Tokens {
    /// Home while it is arranged (`HomeEditView`): how a box rests, lifts and shows its controls.
    enum Arranging {
        /// Every box, a little smaller than on Home, so the gaps read and the controls on its corners have room.
        static let restScale: CGFloat = 0.97
        /// The box under the pointer while it is moved.
        static let liftScale: CGFloat = 1.03
        /// How much of a box's content shows while it rests: the layout reads, not the data.
        static let hush = 0.70
        /// The outline of a lifted box. The surface is near black, so a brighter rim carries the lift a shadow cannot.
        static let liftRim = Color.white.opacity(0.34)
        /// Under a lifted box, so the boxes it passes over do not show through its glass.
        static let liftBacking = Color.black.opacity(0.60)
        static let liftShadow = Color.black.opacity(0.50)
        static let liftShadowRadius: CGFloat = 12
        static let liftShadowDrop: CGFloat = 6
        /// A cell no box covers.
        static let placeholderFill = Color.white.opacity(0.035)
        /// Where the box being moved lands.
        static let slotFill = Color.white.opacity(0.10)
        /// The outline of a target in the accent or the warning colour: the size a resize snaps to, and with Reduce
        /// Motion where a moved box lands.
        static let targetLine: CGFloat = 1.5
        /// The dashes of a refused target: a resize that would overlap another box.
        static let refusedDash: [CGFloat] = [5, 4]
        /// The "–" on a box's top leading corner, and how far past the corner it sits.
        static let badgeSize: CGFloat = 20
        static let badgeOverhang: CGFloat = 5
        /// The scale the "–" grows from as it arrives.
        static let badgeArrival: CGFloat = 0.5
        /// How long after a box sets off for its cell its controls start to arrive, as Home turns into arranging: with
        /// `Motion.lift` they are there as `Motion.morph` brings the box in (0.10 + 0.28 s, and 0.38 s).
        static let controlsDelay = 0.10
        /// The resize grip (`ResizeGrip`): its hit area, how far outside the box's corner its arc runs, the arc's
        /// width, and how far it reaches along each straight edge.
        static let gripSize: CGFloat = 30
        static let gripOverhang: CGFloat = 5
        static let gripOutset: CGFloat = 2.5
        static let gripLine: CGFloat = 3.5
        static let gripReach: CGFloat = 5
        /// A control that waits quietly until the pointer nears it: the "+" past the grid's edges.
        static let quiet = 0.40
    }
}

extension PanelLayout {
    /// The "+" past an edge of Home's grid while it is arranged.
    static let addButtonSize: CGFloat = 24

    /// The gap on either side of a "+": to the panel's edge, and to the boxes, the same.
    static let addButtonGap: CGFloat = 6
    /// How far an arranged box's resting look (`restScale`) draws it in from its cell, near enough for every size.
    static let arrangedBoxInset: CGFloat = 3

    /// Room around Home's grid while it is arranged, the same on each side and below: what the "+" that adds a column
    /// or a row needs, with `addButtonGap` to the panel's edge and to the boxes, less the room already there (the
    /// panel's `contentInsets`, the grid's inset, and how far a resting box is drawn in). The same at every grid size,
    /// so the grid does not move when the last column or row is added and its "+" goes. None above: there is no "+"
    /// there, and room would move every box down as arranging starts; the band keeps its own gap.
    static let arrangingMargins = CGSize(
        width: addButtonSize + 2 * addButtonGap - contentInsets.leading - HomeGrid.inset - arrangedBoxInset,
        height: addButtonSize + 2 * addButtonGap - contentInsets.bottom - arrangedBoxInset
    )

    /// How far a "+" sits from the middle of its margin towards the panel's edge, so its gap to the edge, across the
    /// panel's inset, matches its gap to the boxes. Across the margin (width, or height below the grid).
    static func addButtonShift(margin: CGFloat, inset: CGFloat) -> CGFloat {
        margin / 2 - (addButtonGap + addButtonSize / 2 - inset)
    }

    /// Expanded panel content for Home with a grid of `grid` cells, with `arrangingMargins` while it is arranged.
    static func expandedSize(for grid: HomeSize, arranging: Bool) -> CGSize {
        let size = expandedSize(for: grid)
        guard arranging else { return size }
        return CGSize(width: size.width + 2 * arrangingMargins.width, height: size.height + arrangingMargins.height)
    }
}

/// The grip on a box that can be resized: an arc hugging the outside of its bottom trailing corner, as on a widget.
/// Place it with `.overlay(alignment: .bottomTrailing)` on a shape of `Tokens.Radius.card`; it brightens under the
/// pointer and while `active` (being dragged). The gesture is the caller's.
struct ResizeGrip: View {
    private let active: Bool
    @State private var hovering = false

    init(active: Bool = false) { self.active = active }

    var body: some View {
        let metrics = Tokens.Arranging.self
        GripArc()
            .stroke(
                active || hovering ? Tokens.Colors.textPrimary : Tokens.Colors.textSecondary,
                style: StrokeStyle(lineWidth: metrics.gripLine, lineCap: .round, lineJoin: .round)
            )
            .frame(width: metrics.gripSize, height: metrics.gripSize)
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .pointerStyle(.frameResize(position: .bottomTrailing))
            .offset(x: metrics.gripOverhang, y: metrics.gripOverhang)
            .motion(Motion.lift, value: active || hovering)
    }

    /// The box's corner is `gripOverhang` in from the rectangle's bottom trailing corner; the arc runs `gripOutset`
    /// outside it, concentric with it, and `gripReach` along each straight edge.
    private struct GripArc: Shape {
        func path(in rect: CGRect) -> Path {
            let metrics = Tokens.Arranging.self
            let corner = CGPoint(x: rect.maxX - metrics.gripOverhang, y: rect.maxY - metrics.gripOverhang)
            let centre = CGPoint(x: corner.x - Tokens.Radius.card, y: corner.y - Tokens.Radius.card)
            let radius = Tokens.Radius.card + metrics.gripOutset
            var path = Path()
            path.move(to: CGPoint(x: centre.x + radius, y: centre.y - metrics.gripReach))
            path.addLine(to: CGPoint(x: centre.x + radius, y: centre.y))
            path.addArc(center: centre, radius: radius, startAngle: .zero, endAngle: .degrees(90), clockwise: false)
            path.addLine(to: CGPoint(x: centre.x - metrics.gripReach, y: centre.y + radius))
            return path
        }
    }
}
