import SwiftUI

/// The heading at the top of a card: a tertiary symbol, the feature's name in sentence case, an optional count, then
/// at most one trailing accessory (a caption or one 20 pt plain icon button).
public struct SectionHeader<Trailing: View>: View {
    private let title: String
    private let symbol: String?
    private let count: String?
    private let trailing: Trailing

    /// - Parameter count: how many there are, as a figure ("3"); "2 of 4" only where it means shown of total.
    public init(_ title: String, symbol: String? = nil, count: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title; self.symbol = symbol; self.count = count; self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            Label {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(title).font(Self.font).foregroundStyle(Tokens.Colors.textSecondary).lineLimit(1)
                    if let count {
                        Text(count).notchStyle(.footnote).monospacedDigit().lineLimit(1).contentTransition(.numericText())
                    }
                }
            } icon: {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Tokens.Colors.textTertiary)
                }
            }
            .labelStyle(HeaderLabelStyle())
            Spacer(minLength: Tokens.Spacing.xs)
            trailing
        }
        .frame(height: 16)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isHeader)
    }

    /// 11 pt semibold: the size of a list's section header on macOS.
    static var font: Font { .system(size: 11, weight: .semibold) }

    private struct HeaderLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: Tokens.Spacing.xs) { configuration.icon; configuration.title }
        }
    }
}

public extension SectionHeader where Trailing == EmptyView {
    init(_ title: String, symbol: String? = nil, count: String? = nil) {
        self.init(title, symbol: symbol, count: count) { EmptyView() }
    }
}

/// One line item: thumbnail or symbol, title over detail, trailing figure, then an optional accessory (one icon
/// button). 30 pt high. The leading 26 pt slot shows a thumbnail, else a symbol, or any custom view (a `ProgressRing`
/// while working).
public struct ResultRow<Leading: View, Accessory: View>: View {
    private let leading: Leading?
    private let thumbnail: SendableImage?
    private let symbol: String
    private let symbolTint: TintRole
    private let title: String
    private let detail: String?
    private let trailing: String?
    private let trailingTint: TintRole
    private let truncation: Text.TruncationMode
    private let accessory: Accessory

    /// A row whose leading slot holds a custom view, centred in the 26 pt square.
    /// - Parameter truncation: where a long title is cut: `.middle` keeps a file name's extension, `.tail` suits text.
    public init(
        title: String, detail: String? = nil, trailing: String? = nil, trailingTint: TintRole = .secondary,
        truncation: Text.TruncationMode = .middle,
        @ViewBuilder leading: () -> Leading, @ViewBuilder accessory: () -> Accessory
    ) {
        self.leading = leading(); self.thumbnail = nil; self.symbol = "doc"; self.symbolTint = .secondary
        self.title = title; self.detail = detail; self.trailing = trailing; self.trailingTint = trailingTint
        self.truncation = truncation; self.accessory = accessory()
    }

    fileprivate init(
        thumbnail: SendableImage?, symbol: String, symbolTint: TintRole, title: String, detail: String?, trailing: String?,
        trailingTint: TintRole, truncation: Text.TruncationMode, accessory: Accessory
    ) {
        self.leading = nil; self.thumbnail = thumbnail; self.symbol = symbol; self.symbolTint = symbolTint
        self.title = title; self.detail = detail; self.trailing = trailing; self.trailingTint = trailingTint
        self.truncation = truncation; self.accessory = accessory
    }

    public var body: some View {
        HStack(spacing: Tokens.Spacing.s) {
            Group {
                if let leading {
                    leading.frame(maxWidth: .infinity, maxHeight: .infinity).background(Tokens.Colors.cardFill)
                } else if let thumbnail {
                    Image(decorative: thumbnail.cgImage, scale: 2).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(symbolTint.color)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Tokens.Colors.cardFill)
                }
            }
            .frame(width: 26, height: 26)
            .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(title).notchStyle(.body).lineLimit(1).truncationMode(truncation)
                if let detail { Text(detail).notchStyle(.caption).lineLimit(1) }
            }
            Spacer(minLength: Tokens.Spacing.xs)
            if let trailing {
                Text(trailing).font(NotchTextStyle.numeric.font).foregroundStyle(trailingTint.color)
                    .contentTransition(.numericText()).lineLimit(1).fixedSize()
            }
            accessory
        }
        .frame(height: 30)
    }
}

public extension ResultRow where Accessory == EmptyView {
    /// A row whose leading slot holds a custom view, with no accessory.
    init(
        title: String, detail: String? = nil, trailing: String? = nil, trailingTint: TintRole = .secondary,
        truncation: Text.TruncationMode = .middle, @ViewBuilder leading: () -> Leading
    ) {
        self.init(
            title: title, detail: detail, trailing: trailing, trailingTint: trailingTint, truncation: truncation,
            leading: leading, accessory: { EmptyView() }
        )
    }
}

public extension ResultRow where Leading == EmptyView {
    /// A row whose leading slot shows `thumbnail`, or `symbol` when there is none, then `accessory`.
    init(
        thumbnail: SendableImage? = nil, symbol: String = "doc", symbolTint: TintRole = .secondary,
        title: String, detail: String? = nil, trailing: String? = nil, trailingTint: TintRole = .secondary,
        truncation: Text.TruncationMode = .middle, @ViewBuilder accessory: () -> Accessory
    ) {
        self.init(
            thumbnail: thumbnail, symbol: symbol, symbolTint: symbolTint, title: title, detail: detail, trailing: trailing,
            trailingTint: trailingTint, truncation: truncation, accessory: accessory()
        )
    }
}

public extension ResultRow where Leading == EmptyView, Accessory == EmptyView {
    /// A row whose leading slot shows `thumbnail`, or `symbol` when there is none.
    init(
        thumbnail: SendableImage? = nil, symbol: String = "doc", symbolTint: TintRole = .secondary,
        title: String, detail: String? = nil, trailing: String? = nil, trailingTint: TintRole = .secondary,
        truncation: Text.TruncationMode = .middle
    ) {
        self.init(
            thumbnail: thumbnail, symbol: symbol, symbolTint: symbolTint, title: title, detail: detail, trailing: trailing,
            trailingTint: trailingTint, truncation: truncation, accessory: EmptyView()
        )
    }
}

/// Centred placeholder for one empty part of a view that shows more (a section under its header, a line above rows):
/// `ContentUnavailableView`'s anatomy at the notch's size, with no button, shrinking to leave the rest its room. A state
/// that is the whole widget or page, before it has content, is a `StatePrompt`.
public struct EmptyState: View {
    private let symbol: String
    private let title: String
    private let message: String?
    private let compact: Bool

    /// - Parameter compact: one line (symbol beside the title, no message), for half-height cards.
    public init(symbol: String, title: String, message: String? = nil, compact: Bool = false) {
        self.symbol = symbol; self.title = title; self.message = message; self.compact = compact
    }

    public var body: some View {
        if compact {
            HStack(spacing: Tokens.Spacing.s) {
                Image(systemName: symbol).font(.system(size: 13, weight: .regular)).foregroundStyle(Tokens.Colors.textTertiary)
                Text(title).notchStyle(.caption).lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            regular
        }
    }

    private var regular: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            Image(systemName: symbol).font(.system(size: 18, weight: .regular)).foregroundStyle(Tokens.Colors.textTertiary)
            Text(title).notchStyle(.caption).multilineTextAlignment(.center)
            if let message {
                Text(message).font(NotchTextStyle.caption.font).foregroundStyle(Tokens.Colors.textTertiary)
                    .multilineTextAlignment(.center).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Determinate progress ring. Drawn by the kit: the system's `Gauge` only reaches 16 pt by scaling, which thins its
/// stroke, and keeps no tint of its own.
public struct ProgressRing: View {
    private let progress: Double
    private let size: CGFloat
    private let lineWidth: CGFloat
    private let tint: TintRole

    public init(progress: Double, size: CGFloat = 16, lineWidth: CGFloat = 2.5, tint: TintRole = .accent) {
        self.progress = min(1, max(0, progress)); self.size = size; self.lineWidth = lineWidth; self.tint = tint
    }

    public var body: some View {
        ZStack {
            Circle().stroke(Tokens.Colors.cardStroke, lineWidth: lineWidth)
            Circle().trim(from: 0, to: progress)
                .stroke(tint.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .motion(Motion.morph, value: progress)
        .accessibilityElement()
        .accessibilityValue("\(Int((progress * 100).rounded())) percent")
    }
}

/// The system spinner, for work whose progress is unknown (a single file converting): small at 16 pt, mini below.
public struct SpinnerRing: View {
    private let size: CGFloat

    public init(size: CGFloat = 16) { self.size = size }

    public var body: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .controlSize(size >= 16 ? .small : .mini)
            .frame(width: size, height: size)
            .accessibilityLabel("In progress")
    }
}

/// A position in time (a track's playhead): the system's linear progress bar, mini. Not a control.
public struct PositionBar: View {
    private let progress: Double

    public init(progress: Double) { self.progress = min(1, max(0, progress.isFinite ? progress : 0)) }

    public var body: some View {
        ProgressView(value: progress)
            .progressViewStyle(.linear)
            .controlSize(.mini)
            .tint(Tokens.Colors.textPrimary)
            .accessibilityLabel("Position")
    }
}

/// A small coloured dot; it pulses (the system's `.pulse` symbol effect) to ask for attention. Rests under Reduce
/// Motion. One pulsing element per panel.
public struct StatusDot: View {
    private let tint: TintRole
    private let pulsing: Bool
    private let size: CGFloat
    private let symbol: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// - Parameter symbol: a filled circular SF Symbol to show in place of the plain dot, such as
    ///   `hourglass.circle.fill`, at the same size and tint.
    public init(_ tint: TintRole, pulsing: Bool = false, size: CGFloat = 7, symbol: String = "circle.fill") {
        self.tint = tint; self.pulsing = pulsing; self.size = size; self.symbol = symbol
    }

    public var body: some View {
        Image(systemName: symbol)
            .resizable()
            .frame(width: size, height: size)
            .foregroundStyle(tint.color)
            .symbolEffect(.pulse, options: .repeating, isActive: pulsing && !reduceMotion)
            .accessibilityHidden(true)
    }
}

/// "Audio is playing": Apple's `waveform` with the variable-colour effect while `playing`, still otherwise.
public struct EqualizerBars: View {
    private let playing: Bool
    private let tint: TintRole
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(playing: Bool, tint: TintRole = .primary) { self.playing = playing; self.tint = tint }

    public var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tint.color)
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: playing && !reduceMotion)
            .frame(width: 14, height: 14)
            .accessibilityLabel(playing ? "Playing" : "Paused")
    }
}

/// Live countdown to a date: "1h 5m", "12m", "45s", "now".
public struct CountdownText: View {
    private let target: Date
    private let style: NotchTextStyle

    public init(to target: Date, style: NotchTextStyle = .numeric) { self.target = target; self.style = style }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Format.countdown(seconds: target.timeIntervalSince(context.date)))
                .notchStyle(style).contentTransition(.numericText(countsDown: true))
        }
    }
}

public extension View {
    /// Lets the view be dragged out of the notch as a file (to Finder, a browser upload field, Slack...).
    /// One view drags one file: only the first URL is offered.
    @ViewBuilder func fileDragSource(_ urls: [URL]) -> some View {
        if let first = urls.first {
            onDrag { FileDrag.provider(for: first) }
        } else {
            self
        }
    }
}

public enum FileDrag {
    /// The item provider for dragging a file out. The receiver gets a copy of the file's contents, so the original
    /// is never moved. `NSItemProvider(contentsOf:)` leaves `suggestedName` empty, and Finder then names the copy
    /// after its type ("PNG image.png"); carrying the file's own name keeps it.
    public static func provider(for url: URL) -> NSItemProvider {
        let provider = NSItemProvider(contentsOf: url) ?? NSItemProvider()
        provider.suggestedName = suggestedName(for: url)
        return provider
    }

    /// The name to offer for `url`: its own name without the extension. The receiver appends the extension of the
    /// file's type itself, so offering "report.pdf" lands as "report.pdf.pdf". A name with no extension is offered
    /// whole, since nothing is appended to it.
    public static func suggestedName(for url: URL) -> String {
        url.pathExtension.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    }
}
