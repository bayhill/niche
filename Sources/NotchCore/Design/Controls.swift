import SwiftUI

public enum GlassProminence: Sendable { case standard, accent }

public extension View {
    /// The system Liquid Glass button style, small: `.glass`, or `.glassProminent` in the accent for `.accent`. The
    /// system draws the press, focus and disabled states. At most one accent button per visible panel.
    @ViewBuilder func glassButtonStyle(_ prominence: GlassProminence = .standard) -> some View {
        switch prominence {
        case .standard: buttonStyle(.glass).controlSize(.small)
        case .accent: buttonStyle(.glassProminent).tint(Tokens.Colors.accent).controlSize(.small)
        }
    }
}

/// Borderless icon button with a hover fill, for dense rows and the panel's top band.
public struct PlainIconButtonStyle: ButtonStyle {
    private let size: CGFloat
    private let tint: TintRole
    public init(size: CGFloat = 24, tint: TintRole = .secondary) { self.size = size; self.tint = tint }

    public func makeBody(configuration: Configuration) -> some View {
        PlainIconFace(label: configuration.label, size: size, tint: tint, pressed: configuration.isPressed)
    }
}

/// The plain icon's look: the symbol in its tint, brightening over a hover fill under the pointer.
private struct PlainIconFace<Content: View>: View {
    let label: Content
    let size: CGFloat
    let tint: TintRole
    var pressed = false
    @State private var hovering = false

    var body: some View {
        label
            .labelStyle(.iconOnly)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(hovering ? Tokens.Colors.textPrimary : tint.color)
            .frame(width: size, height: size)
            .background(hovering ? Tokens.Colors.cardFillHover : .clear, in: .circle)
            .scaleEffect(pressed ? 0.88 : 1)
            .motion(Motion.press, value: pressed)
            .motion(Motion.quick, value: hovering)
            .onHover { hovering = $0 }
            .contentShape(.circle)
    }
}

/// The glass icon's label: the symbol in its tint, inside the system's small glass circle.
private struct GlassIconFace: View {
    let symbol: String
    let label: String
    let size: CGFloat
    let tint: TintRole

    var body: some View {
        Label(label, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint.color)
            .frame(width: size - 2 * GlassIconButton.glassInset, height: size - 2 * GlassIconButton.glassInset)
    }
}

/// A text button in the system's Liquid Glass (`glassButtonStyle`). Title case, like any macOS button ("Turn On").
public struct GlassButton: View {
    private let title: String
    private let symbol: String?
    private let prominence: GlassProminence
    private let action: () -> Void

    public init(_ title: String, symbol: String? = nil, prominence: GlassProminence = .standard, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.prominence = prominence; self.action = action
    }

    public var body: some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .glassButtonStyle(prominence)
    }
}

/// A Liquid Glass button that opens a menu: one action with several targets ("Show" one of several branches), so a
/// row holds however many there are.
public struct GlassMenuButton: View {
    public struct Choice: Identifiable {
        public let id: String
        public let title: String
        /// Grey, at the item's right edge: what tells it from another of the same title.
        public let badge: String?
        public let action: () -> Void
        public init(_ title: String, id: String? = nil, badge: String? = nil, action: @escaping () -> Void) {
            self.title = title; self.id = id ?? title; self.badge = badge; self.action = action
        }
    }

    private let title: String
    private let header: String?
    private let choices: [Choice]

    /// - Parameter header: a section header over the choices, saying what choosing one does.
    public init(_ title: String, header: String? = nil, choices: [Choice]) {
        self.title = title; self.header = header; self.choices = choices
    }

    public var body: some View {
        Menu {
            if let header {
                Section(header) { items }
            } else {
                items
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .glassButtonStyle()
        .fixedSize()
    }

    private var items: some View {
        ForEach(choices) { choice in Button(choice.title, action: choice.action).badge(choice.badge.map(Text.init)) }
    }
}

/// An icon button: a circle of the system's Liquid Glass (`.glass`), or `plain`, borderless with a hover fill, for
/// dense rows and headers. Its label is the accessibility label. It has no tooltip, which would cover the icons beside it.
public struct GlassIconButton: View {
    public enum Kind: Sendable { case glass, plain }
    private let symbol: String
    private let label: String
    private let kind: Kind
    private let size: CGFloat
    private let tint: TintRole
    private let action: () -> Void

    /// - Parameters:
    ///   - label: accessibility label: the action, in title case ("Remove from Shelf").
    ///   - size: the button's diameter.
    public init(
        _ symbol: String, label: String, kind: Kind = .glass, size: CGFloat = 28, tint: TintRole = .primary,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol; self.label = label; self.kind = kind; self.size = size; self.tint = tint; self.action = action
    }

    /// The system's small glass circle pads its label by this much on each side.
    static let glassInset: CGFloat = 3

    public var body: some View {
        Group {
            switch kind {
            case .glass:
                Button(action: action) { GlassIconFace(symbol: symbol, label: label, size: size, tint: tint) }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.small)
            case .plain:
                Button(action: action) { Label(label, systemImage: symbol) }
                    .buttonStyle(PlainIconButtonStyle(size: size, tint: tint))
            }
        }
    }
}

/// A `GlassIconButton` that opens a native menu: one symbol for several actions, such as a filter and Clear History,
/// or the features to add to Home. The same circle of glass, or the same plain icon, as the button.
public struct GlassIconMenuButton<Items: View>: View {
    private let symbol: String
    private let label: String
    private let kind: GlassIconButton.Kind
    private let size: CGFloat
    private let tint: TintRole
    private let items: Items

    /// - Parameters:
    ///   - label: accessibility label: what the menu does, in title case ("Filter or Clear History").
    ///   - items: the menu's buttons, sections and pickers.
    public init(
        _ symbol: String, label: String, kind: GlassIconButton.Kind = .glass, size: CGFloat = 28, tint: TintRole = .primary,
        @ViewBuilder items: () -> Items
    ) {
        self.symbol = symbol; self.label = label; self.kind = kind; self.size = size; self.tint = tint
        self.items = items()
    }

    public var body: some View {
        Group {
            switch kind {
            case .glass:
                Menu { items } label: { GlassIconFace(symbol: symbol, label: label, size: size, tint: tint) }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
            case .plain:
                // A menu takes the system's button styles only, so the plain look is drawn in its label.
                Menu { items } label: { PlainIconFace(label: Label(label, systemImage: symbol), size: size, tint: tint) }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
            }
        }
        .fixedSize()
        .accessibilityLabel(label)
    }
}

/// Makes a whole row/card behave like a button: hover fill and press scale. For "click to reveal in Finder" rows.
/// It pads the row by `inset` sideways; `.rowBleed()` takes that back so the row's content lines up with the card's.
/// The fill's corners are concentric with its card's (`fillRadius(cardMargin:)`).
public struct RowButtonStyle: ButtonStyle {
    /// The hover fill's room on each side of the row's content.
    public nonisolated static let inset: CGFloat = 6
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { RowLabel(configuration: configuration) }

    /// The hover fill's corner radius in a card whose content margin is `cardMargin`: the card's radius less the gap
    /// between the fill and the card's edge, so the two curves are concentric. 10 on a tab (a 6 pt gap), 6 in a Home
    /// widget (10 pt); never more than a control's, for a row outside a card.
    public static func fillRadius(cardMargin: CGFloat) -> CGFloat {
        min(Tokens.Radius.control, max(0, Tokens.Radius.card - (cardMargin - inset)))
    }

    private struct RowLabel: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.cardMargin) private var cardMargin
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: RowButtonStyle.fillRadius(cardMargin: cardMargin), style: .continuous)
            configuration.label
                .padding(.horizontal, RowButtonStyle.inset)
                .padding(.vertical, 4)
                .background(hovering ? Tokens.Colors.cardFillHover : .clear, in: shape)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .motion(Motion.press, value: configuration.isPressed)
                .motion(Motion.quick, value: hovering)
                .onHover { hovering = $0 }
                .contentShape(shape)
        }
    }
}

/// Press feedback for a whole card that is a button: the row's scale, without its padding and hover fill (a
/// `GlassCard(hoverable: true)` hovers itself).
public struct CardPressStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .motion(Motion.press, value: configuration.isPressed)
    }
}

extension EnvironmentValues {
    /// The side margin of the card a view is in (`GlassCard`), for the concentric corners of a row's hover fill.
    @Entry var cardMargin: CGFloat = Tokens.Spacing.m
}

public extension View {
    /// Pulls a `RowButtonStyle` row out by its `inset`, so its text lines up with the card's while its hover fill
    /// runs into the card's padding.
    func rowBleed() -> some View { padding(.horizontal, -RowButtonStyle.inset) }
}

/// A setting in a card with a few fixed choices: its name, then the chosen value, which opens a native menu of the
/// others with a check beside the current one.
public struct MenuRow<Value: Hashable>: View {
    public struct Choice: Identifiable {
        public let value: Value
        public let title: String
        public var id: Value { value }
        public init(_ value: Value, _ title: String) { self.value = value; self.title = title }
    }

    private let label: String
    private let value: Binding<Value>
    private let choices: [Choice]

    public init(label: String, value: Binding<Value>, choices: [Choice]) {
        self.label = label; self.value = value; self.choices = choices
    }

    public var body: some View {
        HStack(spacing: Tokens.Spacing.s) {
            Text(label).notchStyle(.body).lineLimit(1)
            Spacer(minLength: Tokens.Spacing.xs)
            Menu {
                Picker(label, selection: value) {
                    ForEach(choices) { choice in Text(choice.title).tag(choice.value) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 3) {
                    Text(choices.first { $0.value == value.wrappedValue }?.title ?? "").notchStyle(.numeric).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
        }
        .frame(height: 22)
        .accessibilityElement(children: .combine)
    }
}

/// A disclosure for a grouped Settings form, as in System Settings. A click anywhere on its row opens or closes it, where
/// a plain `DisclosureGroup` there answers only on its small chevron. Opening it scrolls the form so its row sits at the
/// top, since it is often the last row and its content would otherwise open out of sight below the window.
public struct SettingsDisclosure<Content: View>: View {
    private let title: String
    private let content: Content
    @State private var isExpanded = false

    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        ScrollViewReader { proxy in
            // The chevron and the row both set this, and the scroll waits for the opening to finish: before that the
            // form is no taller, and has nowhere to scroll to.
            let expanded = Binding(get: { isExpanded }, set: { open in
                withAnimation { isExpanded = open } completion: {
                    if open { withAnimation { proxy.scrollTo(title, anchor: .top) } }
                }
            })
            DisclosureGroup(isExpanded: expanded) {
                content
            } label: {
                Text(title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture { expanded.wrappedValue.toggle() }
            }
            .id(title)
        }
    }
}
