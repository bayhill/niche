import NotchCore
import SwiftUI

/// Which of the compact layouts a Home box gets.
enum ColourBoxFit: Equatable, Sendable {
    /// 1×1: the newest pick, its swatch beside its value and age.
    case small
    /// One row of Home, two cells or more: the newest pick, then the earlier ones as swatches along the row.
    case strip
    /// Two rows: a wide swatch of the newest pick over its value, the earlier ones as swatches under it.
    case column

    init(_ size: HomeSize) {
        self = size.rows >= 2 ? .column : size.columns >= 2 ? .strip : .small
    }

    /// How many earlier picks show as swatches beside or under the newest.
    var earlierCount: Int {
        switch self {
        case .small: 0
        case .strip, .column: 5
        }
    }

    /// Before the first pick. The whole sentence is cut short in one cell; the action alone fits.
    var emptyTitle: String {
        self == .small ? "Pick a colour" : "Pick a colour anywhere on screen"
    }

    /// Under the title where two rows leave room for a second line; the one-row fits have none.
    var emptyMessage: String? {
        self == .column ? "Picks are kept here, newest first." : nil
    }
}

/// What a compact box shows: the newest pick, and as many earlier ones as its fit has room for. Pure.
struct ColourBoxContent: Equatable, Sendable {
    var newest: ColourPick?
    var earlier: [ColourPick]

    /// `picks` newest first, as `ColourHistory` keeps them.
    init(picks: [ColourPick], fit: ColourBoxFit) {
        newest = picks.first
        earlier = Array(picks.dropFirst().prefix(fit.earlierCount))
    }
}

/// The module's view: the compact box in a Home box smaller than the whole grid, the page on its own tab or across
/// all of Home.
struct ColourPanel: View {
    let module: ColourModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        if let size, size != .full {
            ColourBoxContentView(
                picks: module.picks, format: module.format, copiedID: module.copiedID, isPicking: module.isPicking,
                fit: ColourBoxFit(size), pick: { Task { await module.pick() } }, copy: module.copy
            )
        } else {
            ColourPage(module: module, scrolls: scrolls)
        }
    }
}

/// The compact box drawn from the module's state: "Pick a colour" in the header, the newest pick, earlier picks as
/// swatches. A click on a pick copies it in the chosen format; comparing stays on the tab.
struct ColourBoxContentView: View {
    let picks: [ColourPick]
    let format: ColourFormat
    let copiedID: ColourPick.ID?
    var isPicking = false
    let fit: ColourBoxFit
    let pick: () -> Void
    let copy: (ColourPick) -> Void

    var body: some View {
        let content = ColourBoxContent(picks: picks, fit: fit)
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Colour", symbol: "eyedropper") {
                GlassIconButton("plus", label: "Pick a colour", kind: .plain, size: 20, tint: .secondary, action: pick)
                    .disabled(isPicking)
            }
            if let newest = content.newest {
                switch fit {
                case .small:
                    NewestRow(pick: newest, format: format, copied: copiedID == newest.id, swatchSize: 32) { copy(newest) }
                case .strip:
                    HStack(spacing: Tokens.Spacing.s) {
                        NewestRow(pick: newest, format: format, copied: copiedID == newest.id, swatchSize: 32) { copy(newest) }
                        EarlierSwatches(picks: content.earlier, format: format, copy: copy)
                    }
                case .column:
                    WideSwatch(pick: newest, format: format, copied: copiedID == newest.id) { copy(newest) }
                    EarlierSwatches(picks: content.earlier, format: format, copy: copy)
                }
            } else {
                EmptyState(symbol: "eyedropper", title: fit.emptyTitle, message: fit.emptyMessage, compact: fit != .column)
                    .transition(.opacity)
            }
        }
        .motion(Motion.morph, value: content.newest?.id)
    }
}

/// The newest pick on one line: its swatch, its value and, under it, its age or "Copied".
private struct NewestRow: View {
    let pick: ColourPick
    let format: ColourFormat
    let copied: Bool
    let swatchSize: CGFloat
    let copy: () -> Void

    var body: some View {
        let value = pick.colour.formatted(format)
        Button(action: copy) {
            HStack(spacing: Tokens.Spacing.s) {
                Swatch(colour: pick.colour).frame(width: swatchSize, height: swatchSize).modifier(HeroIf(active: true))
                VStack(alignment: .leading, spacing: 1) {
                    ViewThatFits(in: .horizontal) {
                        Text(value.text).notchStyle(.numeric).lineLimit(1).fixedSize()
                        Text(value.compact).notchStyle(.numeric).lineLimit(1)
                    }
                    PickDetail(pick: pick, value: value, copied: copied)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .help("Copy \(value.text)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.text)
        .accessibilityHint("Copies the value")
        .accessibilityAddTraits(.isButton)
    }
}

/// The newest pick across the box: a wide swatch, then its value and, under it, its age or "Copied".
private struct WideSwatch: View {
    let pick: ColourPick
    let format: ColourFormat
    let copied: Bool
    let copy: () -> Void

    var body: some View {
        let value = pick.colour.formatted(format)
        Button(action: copy) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                // Fills what the value and the earlier picks leave of the box.
                Swatch(colour: pick.colour).frame(maxWidth: .infinity, minHeight: 32, maxHeight: .infinity).modifier(HeroIf(active: true))
                VStack(alignment: .leading, spacing: 1) {
                    ViewThatFits(in: .horizontal) {
                        Text(value.text).notchStyle(.numeric).lineLimit(1).fixedSize()
                        Text(value.compact).notchStyle(.numeric).lineLimit(1)
                    }
                    PickDetail(pick: pick, value: value, copied: copied)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .help("Copy \(value.text)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.text)
        .accessibilityHint("Copies the value")
        .accessibilityAddTraits(.isButton)
    }
}

/// Earlier picks as small swatches, newest first; a click copies one.
private struct EarlierSwatches: View {
    let picks: [ColourPick]
    let format: ColourFormat
    let copy: (ColourPick) -> Void

    static let size: CGFloat = 22

    var body: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            ForEach(Array(picks.enumerated()), id: \.element.id) { index, pick in
                let value = pick.colour.formatted(format)
                Button { copy(pick) } label: {
                    Swatch(colour: pick.colour).frame(width: Self.size, height: Self.size)
                }
                .buttonStyle(CardPressStyle())
                .help("Copy \(value.text)")
                .accessibilityLabel(value.text)
                .accessibilityHint("Copies the value")
                .motionAppear(index)
            }
        }
        .padding(.horizontal, 6)
    }
}
