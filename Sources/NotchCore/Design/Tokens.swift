import SwiftUI

/// The only source of colours, radii, spacing and type sizes for anything drawn in the notch.
/// Module views must not introduce their own.
public enum Tokens {
    public enum Colors {
        /// The hardware notch. Everything touching the notch line is exactly this.
        public static let notchBlack = Color.black
        public static let textPrimary = Color.white
        public static let textSecondary = Color.white.opacity(0.62)
        /// 0.50 measures about 5.3:1 on black, clearing the 4.5:1 floor for the 10 pt section labels.
        public static let textTertiary = Color.white.opacity(0.50)
        /// The single accent.
        public static let accent = Color(red: 0.25, green: 0.62, blue: 1.0)
        /// Fill of a highlighted `GlassCard` (active drop target, selected item). Always paired with an accent outline.
        public static let accentWash = accent.opacity(0.14)
        /// Tint of the one accent `GlassButton`.
        public static let accentGlass = accent.opacity(0.75)
        public static let success = Color(red: 0.30, green: 0.85, blue: 0.48)
        public static let warning = Color(red: 1.0, green: 0.66, blue: 0.20)
        /// Behind something refused: a resize that would overlap another box.
        public static let warningWash = warning.opacity(0.10)
        /// What broke: a failed run or check, a conflict. `warning`'s amber stays for what waits or asks for something.
        /// A literal like its neighbours, as the panel is always black: system red's dark-appearance value, rounded
        /// (about 6:1 on black).
        public static let failed = Color(red: 1.0, green: 0.26, blue: 0.27)
        /// What was merged, as GitHub marks a merged pull request. Not a role: only a row's mark and words draw it, and
        /// beside the notch merged takes `success`. A literal like `failed`, for the black panel: system purple's
        /// dark-appearance value, rounded (about 5.8:1 on black).
        public static let merged = Color(red: 0.86, green: 0.20, blue: 0.95)
        /// Tint mixed into the panel's Liquid Glass.
        public static let glassTint = Color.black.opacity(0.55)
        /// How dark the surface stays below the black cap (0 = pure glass, 1 = black).
        public static let glassFloor = 0.30
        public static let cardFill = Color.white.opacity(0.07)
        public static let cardFillHover = Color.white.opacity(0.11)
        public static let cardStroke = Color.white.opacity(0.10)
        public static let hairline = Color.white.opacity(0.08)
        /// Ambient artwork (`GlassCard(ambient:)`): how strongly blurred artwork blooms through a card,
        /// and the dark veil laid over it so `textPrimary`/`textSecondary` stay readable on bright covers.
        public static let ambientOpacity = 0.42
        public static let ambientVeil = Color.black.opacity(0.30)
    }

    public enum Radius {
        public static let card: CGFloat = 16
        public static let control: CGFloat = 10
        public static let thumbnail: CGFloat = 6
        /// Notch shape corner radii (top = the concave ears, bottom = the convex corners).
        public static let notchClosedTop: CGFloat = 6
        public static let notchClosedBottom: CGFloat = 13
        public static let notchOpenTop: CGFloat = 14
        public static let notchOpenBottom: CGFloat = 28
    }

    public enum Spacing {
        public static let xs: CGFloat = 4
        public static let s: CGFloat = 8
        public static let m: CGFloat = 12
        public static let l: CGFloat = 16
        /// A Home widget's content margin at its sides: WidgetKit's standard margin.
        public static let widget: CGFloat = 16
    }
}

public extension TintRole {
    var color: Color {
        switch self {
        case .primary: Tokens.Colors.textPrimary
        case .secondary: Tokens.Colors.textSecondary
        case .accent: Tokens.Colors.accent
        case .success: Tokens.Colors.success
        case .warning: Tokens.Colors.warning
        case .failed: Tokens.Colors.failed
        }
    }
}

/// Type scale. Use `Text(...).notchStyle(.title)`. The system font at pinned sizes, since every frame in the notch is
/// fixed: each style is the macOS text style it stands for, a point or two smaller.
public enum NotchTextStyle: Sendable, CaseIterable {
    /// 13 semibold, primary. A widget's primary line (the meeting, the track). macOS's headline.
    case title
    /// 12 regular, primary. Row titles. macOS's body.
    case body
    /// 11 regular, secondary. Details. macOS's callout.
    case caption
    /// 11 regular with monospaced digits, secondary. Ages and counts in a detail line ("4m").
    case captionNumeric
    /// 11 regular, tertiary. A quiet aside: a header's count, a note under a list. macOS's footnote.
    case footnote
    /// 10 semibold, tertiary, tracked. Small labels inside a widget (not headers: those are `SectionHeader`).
    case label
    /// 12 medium with monospaced digits, primary. Sizes, percentages, countdowns.
    case numeric
    /// 20 semibold rounded, primary. One hero figure per card at most.
    case display
    /// 11 medium. Text in a live-activity wing beside the closed notch; the renderer sets the colour.
    case wing

    public var font: Font {
        switch self {
        case .title: .system(size: 13, weight: .semibold)
        case .body: .system(size: 12)
        case .caption, .footnote: .system(size: 11)
        case .captionNumeric: .system(size: 11).monospacedDigit()
        case .label: .system(size: 10, weight: .semibold)
        case .numeric: .system(size: 12, weight: .medium).monospacedDigit()
        case .display: .system(size: 20, weight: .semibold, design: .rounded).monospacedDigit()
        case .wing: .system(size: 11, weight: .medium)
        }
    }

    public var color: Color {
        switch self {
        case .title, .body, .numeric, .display, .wing: Tokens.Colors.textPrimary
        case .caption, .captionNumeric: Tokens.Colors.textSecondary
        case .label, .footnote: Tokens.Colors.textTertiary
        }
    }
}

public extension View {
    func notchStyle(_ style: NotchTextStyle) -> some View {
        font(style.font).foregroundStyle(style.color).tracking(style == .label ? 0.6 : 0)
    }
}

/// Sizes of the notch's states, in points. The notch band (menu-bar strip, height = notch height) sits on top
/// of the content sizes given here.
public enum PanelLayout {
    /// Width of each live-activity wing beside the closed notch when it holds only a glyph.
    public static let wingWidth: CGFloat = 40
    /// Widest a wing may grow when the activity carries `leadingText`/`trailingText`. Each wing sizes to its own
    /// content, so the two may differ; the notch layer also keeps the right wing clear of menu-bar status items.
    public static let wingMaxWidth: CGFloat = 320
    /// Gap kept between a wing's outer edge and the nearest menu-bar status item.
    public static let wingClearance: CGFloat = 10
    /// How much the notch swells on hover: slightly wider, and tall enough below the hardware notch for the
    /// one-line hover hint ("Click to open").
    public static let hoverGrowth = CGSize(width: 16, height: 22)
    /// The hover swell when no hint is shown (hover already opens the panel).
    public static let hoverGrowthCompact = CGSize(width: 12, height: 6)
    /// Drop target shown while a drag is near the notch.
    public static let dropSize = CGSize(width: 420, height: 92)
    /// A nudge (`Nudge`) shown below the notch band: one card with a symbol, two lines, a countdown and buttons.
    public static let nudgeSize = CGSize(width: 440, height: 76)
    /// Expanded panel content, below the notch band.
    public static let expandedSize = CGSize(width: 680, height: 204)
    public static let contentInsets = EdgeInsets(top: 6, leading: 14, bottom: 14, trailing: 14)
    public static let gap: CGFloat = 10

    /// Size of a Home dashboard card.
    public static func cardSize(for slot: DashboardSlot) -> CGSize {
        let innerWidth = expandedSize.width - contentInsets.leading - contentInsets.trailing
        let innerHeight = expandedSize.height - contentInsets.top - contentInsets.bottom
        let column = ((innerWidth - 2 * gap) / 3).rounded(.down)
        switch slot {
        case .leadingTop, .leadingBottom: return CGSize(width: column, height: ((innerHeight - gap) / 2).rounded(.down))
        case .center, .trailing: return CGSize(width: column, height: innerHeight)
        }
    }

    /// One cell of Home's grid (`HomeGrid`): the leading column's top card.
    public static var cellSize: CGSize { cardSize(for: .leadingTop) }

    /// Size of a Home box of `size` cells, gaps included: 1×1 is a leading card, 1×2 a center card.
    public static func boxSize(for size: HomeSize) -> CGSize {
        let cell = cellSize
        return CGSize(
            width: CGFloat(size.columns) * cell.width + CGFloat(max(0, size.columns - 1)) * gap,
            height: CGFloat(size.rows) * cell.height + CGFloat(max(0, size.rows - 1)) * gap
        )
    }

    /// Size available to a `.page` module.
    public static var pageSize: CGSize {
        CGSize(
            width: expandedSize.width - contentInsets.leading - contentInsets.trailing,
            height: expandedSize.height - contentInsets.top - contentInsets.bottom
        )
    }

    /// Expanded panel content for Home with a grid of `grid` cells: `expandedSize`, one cell
    /// and one gap more for each column or row past 3 × 2.
    public static func expandedSize(for grid: HomeSize) -> CGSize {
        let page = pageSize(for: grid)
        return CGSize(
            width: page.width + contentInsets.leading + contentInsets.trailing,
            height: page.height + contentInsets.top + contentInsets.bottom
        )
    }

    /// A card's content margins: `Tokens.Spacing.m` all round on a tab; in a Home widget (`size` not `nil`) the
    /// sides take WidgetKit's standard margin (`Tokens.Spacing.widget`), while the top and bottom keep
    /// `Tokens.Spacing.m`, since a cell is only 87 pt tall.
    public static func cardInsets(for size: HomeSize?) -> EdgeInsets {
        let side = size == nil ? Tokens.Spacing.m : Tokens.Spacing.widget
        return EdgeInsets(top: Tokens.Spacing.m, leading: side, bottom: Tokens.Spacing.m, trailing: side)
    }

    /// The page Home draws its grid of `grid` cells in: `pageSize`, grown by whole cells.
    public static func pageSize(for grid: HomeSize) -> CGSize {
        let standard = HomeSize.full
        return CGSize(
            width: pageSize.width + CGFloat(grid.columns - standard.columns) * (cellSize.width + gap),
            height: pageSize.height + CGFloat(grid.rows - standard.rows) * (cellSize.height + gap)
        )
    }
}
