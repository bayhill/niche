import SwiftUI

/// The notch's background: pure black where it meets the hardware, melting into dark Liquid Glass below.
/// NotchUI draws exactly one of these behind everything; modules never use it.
public struct NotchSurface<S: Shape>: View {
    private let shape: S
    private let capHeight: CGFloat
    private let glassAmount: Double
    /// Distance over which the black cap fades into glass.
    public static var fadeHeight: CGFloat { 56 }

    /// - Parameters:
    ///   - shape: the animated notch outline.
    ///   - capHeight: height of the solid black band at the top (the notch height).
    ///   - glassAmount: 0 = solid black everywhere (closed notch), 1 = full glass below the cap (expanded).
    public init(shape: S, capHeight: CGFloat, glassAmount: Double) {
        self.shape = shape; self.capHeight = capHeight; self.glassAmount = min(1, max(0, glassAmount))
    }

    public var body: some View {
        let floor = 1 - glassAmount * (1 - Tokens.Colors.glassFloor)
        ZStack(alignment: .top) {
            Color.clear
                .glassEffect(.regular.tint(Tokens.Colors.glassTint), in: shape)
                .opacity(glassAmount > 0 ? 1 : 0)
            // One gradient with stops placed in points, so the surface can be any height (down to the bare notch).
            GeometryReader { proxy in
                let height = max(proxy.size.height, 1)
                let capStop = min(1, capHeight / height)
                let fadeStop = min(1, (capHeight + Self.fadeHeight) / height)
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: capStop),
                        .init(color: .black.opacity(floor), location: fadeStop),
                        .init(color: .black.opacity(floor), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .clipShape(shape)
        }
    }
}

/// The standard container for a module's content: a faint lifted layer on the panel's glass.
/// Lays its children out as a leading-aligned `VStack`.
public struct GlassCard<Content: View>: View {
    /// `nil`: the margins for where the card is drawn (`PanelLayout.cardInsets(for:)`).
    private let padding: CGFloat?
    private let spacing: CGFloat
    private let highlighted: Bool
    private let ambient: SendableImage?
    private let hoverable: Bool
    private let content: Content
    @State private var hovering = false
    @Environment(\.homeBoxSize) private var homeBoxSize

    /// Children are stacked vertically, leading-aligned, and the card fills the frame it is given.
    /// - Parameters:
    ///   - padding: the same margin all round. Leave it out for a widget's or a page's own card, which takes the
    ///     margins for where it is drawn: wider at the sides in a Home widget. Give it for a tile among others.
    ///   - spacing: vertical gap between children.
    ///   - highlighted: draws the accent outline (active drop target, selected item).
    ///   - hoverable: the card lifts to `cardFillHover` under the pointer, for cards that act on click.
    ///   - ambient: artwork whose colour blooms through the card, blurred and veiled so text stays readable.
    ///     The only place content colour may tint a surface; reserved for Now Playing.
    public init(
        padding: CGFloat? = nil, spacing: CGFloat = Tokens.Spacing.s, highlighted: Bool = false,
        ambient: SendableImage? = nil, hoverable: Bool = false, @ViewBuilder content: () -> Content
    ) {
        self.padding = padding; self.spacing = spacing; self.highlighted = highlighted
        self.ambient = ambient; self.hoverable = hoverable; self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
        let insets = padding.map { EdgeInsets(top: $0, leading: $0, bottom: $0, trailing: $0) }
            ?? PanelLayout.cardInsets(for: homeBoxSize)
        VStack(alignment: .leading, spacing: spacing) { content }
            .environment(\.cardMargin, insets.leading)
            .environment(\.cardEdges, PanelLayout.cardEdgeBleed(insets: insets, spacing: spacing))
            .padding(insets)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                ZStack {
                    (highlighted ? Tokens.Colors.accentWash : (hovering ? Tokens.Colors.cardFillHover : Tokens.Colors.cardFill))
                    if let ambient, !highlighted {
                        // Drawn as an overlay of a flexible clear view so the aspect-fill image never sizes the card.
                        Color.clear
                            .overlay {
                                Image(decorative: ambient.cgImage, scale: 1)
                                    .resizable().aspectRatio(contentMode: .fill)
                                    .blur(radius: 30, opaque: true).saturation(1.7)
                            }
                            .clipped()
                            .opacity(Tokens.Colors.ambientOpacity)
                            .overlay(Tokens.Colors.ambientVeil)
                            .transition(.opacity)
                            .id(ObjectIdentifier(ambient.cgImage))
                    }
                }
                .clipShape(shape)
                .motion(Motion.appear, value: ambient)
            }
            .overlay {
                shape.strokeBorder(highlighted ? Tokens.Colors.accent : Tokens.Colors.cardStroke, lineWidth: highlighted ? 1.5 : 1)
            }
            .scaleEffect(highlighted ? 1.015 : 1)
            .motion(Motion.morph, value: highlighted)
            .motion(Motion.quick, value: hovering)
            .onHover { if hoverable { hovering = $0 } }
            .contentShape(shape)
    }
}

public extension EnvironmentValues {
    /// How far a card's last child reaches to the card's edges (`PanelLayout.cardEdgeBleed`): set by `GlassCard`.
    @Entry var cardEdges: EdgeInsets = PanelLayout.cardEdgeBleed(insets: PanelLayout.cardInsets(for: nil), spacing: Tokens.Spacing.s)
}

public extension PanelLayout {
    /// The room between a card's last child and the card's edges: its margins at the sides and below, and the gap
    /// under the child before it above. A list that scrolls reaches through it (`scrollsToEdges()`).
    static func cardEdgeBleed(insets: EdgeInsets, spacing: CGFloat) -> EdgeInsets {
        EdgeInsets(top: spacing, leading: insets.leading, bottom: insets.bottom, trailing: insets.trailing)
    }

    /// The room between a page's last child, laid out without a card, and the panel's edges: the panel's margins on
    /// `edges` of the sides and the bottom on the page's own tab, and `spacing`, the gap under the child before it,
    /// above. In a box on Home (`box` not `nil`) only the gap, as the box's sides are not the panel's. Leave a side out
    /// of `edges` where something else sits beside the child.
    static func panelEdgeBleed(box: HomeSize?, spacing: CGFloat, edges: Edge.Set = .all) -> EdgeInsets {
        let panel = box == nil
        return EdgeInsets(
            top: edges.contains(.top) ? spacing : 0,
            leading: panel && edges.contains(.leading) ? contentInsets.leading : 0,
            bottom: panel && edges.contains(.bottom) ? contentInsets.bottom : 0,
            trailing: panel && edges.contains(.trailing) ? contentInsets.trailing : 0
        )
    }
}

/// What a scroll view reaches to (`scrollsToEdges(_:)`).
public enum ScrollReach: Sendable, Equatable {
    /// The edges of the `GlassCard` it is the last child of, clipped by the card's rounded corners.
    case card
    /// The panel's edges, for a page drawn without a card, clipped by the panel; `spacing` is the gap above it, and
    /// `edges` the sides it reaches (`PanelLayout.panelEdgeBleed`).
    case panel(spacing: CGFloat, edges: Edge.Set = .all)
}

public extension View {
    /// For a scroll view that is the last child of a `GlassCard` (or of a page with no card, `.panel`): it runs to the
    /// edges, out through the margins at the sides and below and up to the child above it, so its content is cut by
    /// the card or the panel, as a list is by its window, not short of it. The margins go back to its content as
    /// content margins, so the first and last rows rest where they would without it, lined up with the header.
    /// Room the rows need of their own (for an outline) goes on the content as padding, not as more content margins.
    func scrollsToEdges(_ reach: ScrollReach = .card) -> some View { modifier(EdgeScroll(reach: reach)) }
}

private struct EdgeScroll: ViewModifier {
    let reach: ScrollReach
    @Environment(\.cardEdges) private var cardEdges
    @Environment(\.homeBoxSize) private var box

    func body(content: Content) -> some View {
        let edges = switch reach {
        case .card: cardEdges
        case .panel(let spacing, let sides): PanelLayout.panelEdgeBleed(box: box, spacing: spacing, edges: sides)
        }
        // The panel clips by its own shape; a card does not clip its content, so the list takes the card's corners.
        let corner = reach == .card ? Tokens.Radius.card : 0
        content
            .contentMargins(.top, edges.top, for: .scrollContent)
            .contentMargins(.leading, edges.leading, for: .scrollContent)
            .contentMargins(.bottom, edges.bottom, for: .scrollContent)
            .contentMargins(.trailing, edges.trailing, for: .scrollContent)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: corner, bottomTrailingRadius: corner, style: .continuous))
            .padding(EdgeInsets(top: -edges.top, leading: -edges.leading, bottom: -edges.bottom, trailing: -edges.trailing))
    }
}

// MARK: - Shared element ("hero") transitions between a wing glyph and a module's card

public extension EnvironmentValues {
    /// Set by NotchUI on the whole notch hierarchy. `nil` outside it (previews, Settings).
    @Entry var notchNamespace: Namespace.ID? = nil
    /// Set by NotchUI on a panel view that has just come in with a tab, until it has settled: what it names it by,
    /// which keeps its heroes apart from the twins on the view it replaces. `nil` once settled.
    @Entry var notchHeroArriving: String? = nil
}

private struct NotchHero: ViewModifier {
    let module: ModuleID
    var active = true
    @Environment(\.notchNamespace) private var namespace
    @Environment(\.notchHeroArriving) private var arriving
    func body(content: Content) -> some View {
        if active, let namespace {
            // Only the id changes, never the view's structure, so nothing in the view starts over when it settles.
            content.matchedGeometryEffect(id: NotchHeroID.id(module, arriving: arriving), in: namespace)
        } else {
            content
        }
    }
}

enum NotchHeroID {
    /// The glyph's own id, or, on a view that is arriving with a tab, one no other view shares: a Home box and its
    /// tab's page mark the same element, and while one fades into the other the glyph would fly across between them.
    static func id(_ module: ModuleID, arriving: String?) -> String {
        guard let arriving else { return "hero.\(module.rawValue)" }
        return "hero.\(module.rawValue).arriving.\(arriving)"
    }
}

public extension View {
    /// Marks the one element in a module's panel view (album art, progress ring, status badge) that its live-activity
    /// glyph should fly into when the notch expands. NotchUI applies the same id to the wing's leading glyph.
    func notchHero(_ module: ModuleID) -> some View { modifier(NotchHero(module: module)) }

    /// `notchHero(_:)` on one of several like elements: the newest row's mark, the first tile's picture. Only the one
    /// whose `active` is true takes the id, so two never share it.
    func notchHero(_ module: ModuleID, if active: Bool) -> some View { modifier(NotchHero(module: module, active: active)) }
}
