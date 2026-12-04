import NotchCore
import SwiftUI

/// The compact layouts by `HomeFit`: the newest pick beside its value on one row (`.small`, with the earlier picks
/// along the row in a `.strip`), or a wide swatch of it over its value with the earlier picks under it (`.column`, and
/// `.large` with all of them).
extension HomeFit {
    /// How many earlier picks show as swatches beside or under the newest. A 2×2 has room for every one the history
    /// keeps (`EarlierSwatches.width`); a column for five.
    var earlierCount: Int {
        switch self {
        case .small, .page: 0
        case .strip, .column: 5
        case .large: ColourHistory.defaultCapacity - 1
        }
    }

    /// Whether the newest pick shows as a wide swatch over its value rather than a small one beside it.
    var showsWideSwatch: Bool { self == .column || self == .large }
}

/// What a compact box shows: the newest pick, and as many earlier ones as its fit has room for. Pure.
struct ColourBoxContent: Equatable, Sendable {
    var newest: ColourPick?
    var earlier: [ColourPick]

    /// `picks` newest first, as `ColourHistory` keeps them.
    init(picks: [ColourPick], fit: HomeFit) {
        newest = picks.first
        earlier = Array(picks.dropFirst().prefix(fit.earlierCount))
    }
}

/// The words before the first pick, the same on Home and on the tab.
enum ColourCopy {
    static let emptyTitle = "No colours picked yet"
    static let pickButton = "Pick a Colour"

    static func emptyMessage(format: ColourFormat, copiesOnPick: Bool) -> String {
        copiesOnPick ? "Each colour you pick is copied as \(format.label) and kept here." : "Each colour you pick is kept here."
    }
}

/// The module's view: the compact box in a Home box smaller than the whole grid, the page on its own tab or across
/// all of Home.
struct ColourPanel: View {
    let module: ColourModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    /// The page on the tab and across the whole 3×2 grid, else the box's own fit.
    static func fit(for size: HomeSize?) -> HomeFit {
        size == .full ? .page : HomeFit(size)
    }

    var body: some View {
        let fit = Self.fit(for: size)
        if fit == .page {
            ColourPage(module: module, scrolls: scrolls)
        } else {
            ColourBoxContentView(
                picks: module.picks, format: module.format, copiesOnPick: module.copiesOnPick, copiedID: module.copiedID,
                isPicking: module.isPicking, fit: fit, pick: { Task { await module.pick() } }, copy: module.copy(_:as:)
            )
        }
    }
}

/// The compact box drawn from the module's state: a pick button in the header, the newest pick, earlier picks as
/// swatches. A click on a pick copies it in the chosen format, its menu in any format; comparing stays on the tab.
struct ColourBoxContentView: View {
    let picks: [ColourPick]
    let format: ColourFormat
    var copiesOnPick = true
    let copiedID: ColourPick.ID?
    var isPicking = false
    let fit: HomeFit
    let pick: () -> Void
    let copy: (ColourPick, ColourFormat) -> Void

    var body: some View {
        let content = ColourBoxContent(picks: picks, fit: fit)
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Colour", symbol: "eyedropper") {
                // Before the first pick the prompt's button is the one way to pick.
                if content.newest != nil {
                    GlassIconButton("eyedropper", label: "Pick a colour", kind: .plain, size: 20, tint: .secondary, action: pick)
                        .disabled(isPicking)
                }
            }
            if let newest = content.newest {
                let copyNewest = { (format: ColourFormat) in copy(newest, format) }
                if fit.showsWideSwatch {
                    WideSwatch(pick: newest, format: format, copied: copiedID == newest.id, copy: copyNewest)
                    EarlierSwatches(picks: content.earlier, format: format, copy: copy)
                } else {
                    HStack(spacing: Tokens.Spacing.s) {
                        NewestRow(pick: newest, format: format, copied: copiedID == newest.id, swatchSize: 32, copy: copyNewest)
                        if fit == .strip { EarlierSwatches(picks: content.earlier, format: format, copy: copy) }
                    }
                }
            } else {
                StatePrompt(
                    symbol: "eyedropper", title: ColourCopy.emptyTitle,
                    message: ColourCopy.emptyMessage(format: format, copiesOnPick: copiesOnPick),
                    action: StateAction(ColourCopy.pickButton, symbol: "eyedropper", perform: pick)
                )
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
    /// Copies the pick in the format given.
    let copy: (ColourFormat) -> Void

    var body: some View {
        let value = pick.colour.formatted(format)
        Button { copy(format) } label: {
            HStack(spacing: Tokens.Spacing.s) {
                Swatch(colour: pick.colour).frame(width: swatchSize, height: swatchSize).notchHero(.colour)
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
        .copyAsMenu(copy)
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
    /// Copies the pick in the format given.
    let copy: (ColourFormat) -> Void

    var body: some View {
        let value = pick.colour.formatted(format)
        Button { copy(format) } label: {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                // Fills what the value and the earlier picks leave of the box.
                Swatch(colour: pick.colour).frame(maxWidth: .infinity, minHeight: 32, maxHeight: .infinity).notchHero(.colour)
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
        .copyAsMenu(copy)
        .help("Copy \(value.text)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.text)
        .accessibilityHint("Copies the value")
        .accessibilityAddTraits(.isButton)
    }
}

/// Earlier picks as small swatches, newest first; a click copies one, its menu in any format.
struct EarlierSwatches: View {
    let picks: [ColourPick]
    let format: ColourFormat
    let copy: (ColourPick, ColourFormat) -> Void

    static let size: CGFloat = 22
    /// In line with a row's content under `RowButtonStyle`.
    static let inset: CGFloat = 6

    /// The row's width with `count` swatches, its insets included.
    static func width(count: Int) -> CGFloat {
        CGFloat(count) * size + CGFloat(max(0, count - 1)) * Tokens.Spacing.xs + 2 * inset
    }

    var body: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            ForEach(Array(picks.enumerated()), id: \.element.id) { index, pick in
                let value = pick.colour.formatted(format)
                Button { copy(pick, format) } label: {
                    Swatch(colour: pick.colour).frame(width: Self.size, height: Self.size)
                }
                .buttonStyle(CardPressStyle())
                .copyAsMenu { copy(pick, $0) }
                .help("Copy \(value.text)")
                .accessibilityLabel(value.text)
                .accessibilityHint("Copies the value")
                .motionAppear(index)
            }
        }
        .padding(.horizontal, Self.inset)
    }
}
