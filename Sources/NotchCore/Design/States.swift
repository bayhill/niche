import SwiftUI

/// The one button a `StatePrompt` offers: the next step, in title case ("Connect Calendar", "Allow Access").
public struct StateAction {
    public let title: String
    public let symbol: String
    public let prominence: GlassProminence
    public let perform: () -> Void

    /// - Parameters:
    ///   - symbol: what the button shows in a one-cell widget, where it is an icon whose tooltip is `title`.
    ///   - prominence: `.accent` takes the accent on the feature's own tab only; on Home every prompt is standard
    ///     glass, so a Home of empty widgets never has more than one accent button.
    public init(
        _ title: String, symbol: String = "arrow.forward", prominence: GlassProminence = .standard,
        perform: @escaping () -> Void
    ) {
        self.title = title; self.symbol = symbol; self.prominence = prominence; self.perform = perform
    }
}

/// Every state a widget or page can be in before it has content: not connected, not allowed, nothing yet, can't
/// read. A symbol, a title, one message and at most one button, the same words on Home and on the tab.
///
/// - The title is the next action where there is one ("Connect Calendar", "Drop images on the notch"), else the
///   state ("No sessions running").
/// - The message is one sentence on what appears here, or what stays private.
/// - No "Try Again" button: recheck when the panel opens.
///
/// It reads `\.homeBoxSize` and lays itself out by `Form`, so the title always keeps the room to be read.
public struct StatePrompt: View {
    /// How a prompt lays itself out. The rule: the title never gives way to the button.
    public enum Form: Sendable, Equatable {
        /// The symbol, title, message and button stacked: in a box two or more rows high, and on the tab.
        case stack
        /// The title, then the button beside it, on one line: in a box one row high and two or more columns wide,
        /// where both fit. Asked for, a line under other content, taking only its own height.
        case line
        /// The title on up to two lines, then the button as an icon of glass whose tooltip is its title: in one cell,
        /// where a title beside a button such as "Open System Settings" would get a third of the width.
        case compact

        /// The form for a Home box of `size`, or the tab with `nil`.
        public init(_ size: HomeSize?) {
            guard let size, size.rows == 1 else { self = .stack; return }
            self = size.columns == 1 ? .compact : .line
        }
    }

    private let symbol: String
    private let title: String
    private let message: String?
    private let action: StateAction?
    private let form: Form?
    @Environment(\.homeBoxSize) private var boxSize

    /// - Parameter form: `nil` lays it out for the box it is in. `.line` puts it under other content, as one line
    ///   in its own height, wherever it is.
    public init(symbol: String, title: String, message: String? = nil, action: StateAction? = nil, form: Form? = nil) {
        self.symbol = symbol; self.title = title; self.message = message; self.action = action; self.form = form
    }

    public var body: some View {
        Group {
            switch form ?? Form(boxSize) {
            case .stack: stack
            case .line: line
            case .compact: compact
            }
        }
        // Asked for as a line, it takes its own height under the content above it; otherwise it fills its box.
        .frame(maxWidth: .infinity, maxHeight: form == .line ? nil : .infinity)
        .motionAppear()
    }

    private var line: some View {
        HStack(spacing: Tokens.Spacing.s) {
            Text(title).notchStyle(.body).lineLimit(2).multilineTextAlignment(.leading)
            if action != nil { Spacer(minLength: 0) }
            button
        }
    }

    private var compact: some View {
        HStack(spacing: Tokens.Spacing.s) {
            Text(title).notchStyle(.body).lineLimit(2).multilineTextAlignment(.leading)
            if let action {
                Spacer(minLength: 0)
                GlassIconButton(action.symbol, label: action.title, action: action.perform)
            }
        }
    }

    private var stack: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(Tokens.Colors.textTertiary)
                .accessibilityHidden(true)
            Text(title).notchStyle(.body).fontWeight(.medium).multilineTextAlignment(.center).lineLimit(2)
            if let message {
                Text(message).notchStyle(.caption).multilineTextAlignment(.center).lineLimit(2)
            }
            button.padding(.top, Tokens.Spacing.xs)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Tokens.Spacing.s)
    }

    @ViewBuilder private var button: some View {
        if let action {
            GlassButton(action.title, prominence: boxSize == nil ? action.prominence : .standard, action: action.perform)
                .fixedSize()
        }
    }
}

/// "now", "4m", "1h": how long ago, kept fresh every 30 seconds, in `.captionNumeric`.
public struct AgeText: View {
    private let date: Date

    public init(since date: Date) { self.date = date }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(Format.age(seconds: context.date.timeIntervalSince(date)))
                .notchStyle(.captionNumeric)
                .contentTransition(.numericText())
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// One row of cards that scrolls sideways, settling on a card, when it overflows. `scrolls: false` lays the row out
/// clipped instead, for off-screen snapshots, which draw no scroll view.
public struct CardRow<Content: View>: View {
    /// Room at either end of a scrolling row, so the first and last cards' outlines are not cut by its bounds. A
    /// constant, so pure fit types can read it off the main actor.
    public nonisolated static var margin: CGFloat { 1 }

    private let scrolls: Bool
    private let content: Content

    public init(scrolls: Bool, @ViewBuilder content: () -> Content) { self.scrolls = scrolls; self.content = content() }

    public var body: some View {
        let row = HStack(alignment: .top, spacing: Tokens.Spacing.s) { content }
        if scrolls {
            ScrollView(.horizontal, showsIndicators: false) { row.scrollTargetLayout() }
                .contentMargins(.horizontal, Self.margin, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollEdgeEffectStyle(.soft, for: .horizontal)
        } else {
            Color.clear.overlay(alignment: .topLeading) { row.fixedSize(horizontal: true, vertical: false) }.clipped()
        }
    }
}

/// A colour as a filled tile, edged with a hairline so dark and light colours both keep an outline. Fills its frame.
public struct Swatch: View {
    private let color: Color

    /// Components from 0 to 1, in `space` (sRGB unless the colour was measured in Display P3).
    public init(red: Double, green: Double, blue: Double, in space: Color.RGBColorSpace = .sRGB) {
        color = Color(space, red: red, green: green, blue: blue)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous)
        shape.fill(color).overlay { shape.strokeBorder(Tokens.Colors.hairline, lineWidth: 1) }
    }
}

public extension View {
    /// A small label that names an icon button under it while the pointer rests on it, as a toolbar's labels do. For
    /// the band, whose icons carry no text; elsewhere `.help` is enough.
    /// - Parameter anchor: which edge of the label lines up with the button's: `.trailing` for a button at the
    ///   panel's trailing edge, so its label stays inside the panel.
    func hoverLabel(_ text: String, anchor: HorizontalAlignment = .center) -> some View {
        modifier(HoverLabel(text: text, anchor: anchor))
    }
}

private struct HoverLabel: ViewModifier {
    let text: String
    let anchor: HorizontalAlignment
    @State private var hovering = false
    @State private var shown = false

    /// How long the pointer rests before the label appears, so sweeping across the band does not flash every name.
    static let delay: Duration = .milliseconds(450)

    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .overlay(alignment: Alignment(horizontal: anchor, vertical: .bottom)) {
                if shown {
                    Text(text)
                        .font(NotchTextStyle.caption.font)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, Tokens.Spacing.s)
                        .padding(.vertical, 3)
                        .background(Tokens.Colors.notchBlack.opacity(0.85), in: .capsule)
                        .overlay { Capsule().strokeBorder(Tokens.Colors.cardStroke, lineWidth: 1) }
                        .alignmentGuide(.bottom) { $0[.top] - Tokens.Spacing.xs }
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .zIndex(shown ? 1 : 0)
            .task(id: hovering) {
                if hovering {
                    try? await Task.sleep(for: Self.delay)
                    guard !Task.isCancelled else { return }
                }
                Motion.animate(Motion.quick) { shown = hovering }
            }
    }
}
