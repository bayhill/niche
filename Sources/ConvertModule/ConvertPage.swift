import ImageEngine
import NotchCore
import SwiftUI

/// Which view Convert draws for the box it was given (`HomeFit`).
enum ConvertLayout: Equatable, Sendable {
    /// One row high, however wide: the file converting now, else the last result.
    case latest
    /// One column: the card with its rows in one column.
    case column
    /// Two columns or more, two rows or more: the card with its rows in two columns.
    case columns
    /// Its own tab.
    case page

    init(_ size: HomeSize?) {
        switch HomeFit(size) {
        case .small, .strip: self = .latest
        case .column: self = .column
        case .large: self = .columns
        case .page: self = .page
        }
    }

    /// A file row with its hover fill's room above and below (`RowButtonStyle`); rows sit with no gap between.
    static let rowPitch: CGFloat = 30 + 2 * 4
    /// The card's header (`SectionHeader`) and the gap under it.
    static let headerPitch: CGFloat = 16 + Tokens.Spacing.s

    /// How many whole rows a column of the card holds in a box of `size`, under the header: three in two rows of
    /// Home, six in three. At least one.
    static func rowsPerColumn(_ size: HomeSize) -> Int {
        let room = PanelLayout.boxSize(for: size).height - 2 * Tokens.Spacing.m - headerPitch
        return max(1, Int((room / rowPitch).rounded(.down)))
    }

    /// How many columns of rows the page's Recent list has for a tab's grid: one for each Home column beside the drop
    /// area's, two on today's page and three on a page four columns wide.
    static func pageColumns(_ grid: HomeSize) -> Int { max(1, grid.columns - 1) }

    /// How many rows the page's Recent list shows for a tab's grid: its columns of as many whole rows as its height
    /// holds (`rowsPerColumn`), as the card has the page's height.
    static func pageRows(_ grid: HomeSize) -> Int { pageColumns(grid) * rowsPerColumn(grid) }
}

/// The module's panel: the widget on Home, the page on its own tab.
struct ConvertPanel: View {
    let module: ConvertModule
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        switch ConvertLayout(size) {
        case .latest: ConvertLatest(module: module)
        case .column: ConvertCard(module: module, columns: false, rowsPerColumn: ConvertLayout.rowsPerColumn(size ?? .tall))
        case .columns: ConvertCard(module: module, columns: true, rowsPerColumn: ConvertLayout.rowsPerColumn(size ?? .large))
        case .page: ConvertPage(module: module)
        }
    }
}

/// The page (`PanelLayout.pageSize(for:)` the tab's grid): the drop area with the options, one Home column wide, and
/// the recent conversions beside it, in a column of rows for each other Home column. Drops land anywhere on the notch;
/// the area says what they become.
struct ConvertPage: View {
    let module: ConvertModule
    @Environment(\.tabGrid) private var grid

    var body: some View {
        HStack(spacing: PanelLayout.gap) {
            DropArea(module: module).frame(width: PanelLayout.boxSize(for: .tall).width)
            RecentList(module: module, columns: ConvertLayout.pageColumns(grid), perColumn: ConvertLayout.rowsPerColumn(grid))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .motion(Motion.morph, value: module.showingOptions)
        .motion(Motion.morph, value: module.batch?.isRunning == true)
        .motion(Motion.quick, value: module.options)
    }
}

private struct DropArea: View {
    let module: ConvertModule

    var body: some View {
        GlassCard(spacing: Tokens.Spacing.s) {
            SectionHeader("Convert", symbol: module.symbol) { ConvertHeaderTrailing(module: module) }
            ZStack(alignment: .top) {
                if module.showingOptions {
                    OptionsPanel(module: module)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                } else {
                    ConvertPrompt().transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct RecentList: View {
    let module: ConvertModule
    let columns: Int
    let perColumn: Int

    var body: some View {
        GlassCard(spacing: Tokens.Spacing.s) {
            SectionHeader("Recent", symbol: "clock") {
                // A failure early in a long batch scrolls out of the window; the header keeps it in sight.
                if let failures = ConvertFailures(rows: module.rows) {
                    Text(failures.title)
                        .font(NotchTextStyle.numeric.font)
                        .foregroundStyle(TintRole.warning.color)
                        .lineLimit(1)
                        .help(failures.help)
                        .transition(.opacity)
                }
            }
            ZStack(alignment: .top) {
                if module.rows.isEmpty {
                    EmptyState(
                        symbol: "photo.on.rectangle", title: "Converted images show here",
                        message: "Click one to reveal it in Finder, or drag it out."
                    )
                    .transition(.opacity)
                } else {
                    ColumnRows(module: module, columns: columns, perColumn: perColumn).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// The newest batch's failed files, for the Recent header. Pure.
struct ConvertFailures: Equatable, Sendable {
    /// "1 failed", "3 failed".
    let title: String
    /// One line per failed file: "broken.png: Not an image".
    let help: String

    /// `nil` when the newest batch has no failures.
    init?(rows: [ConvertRow]) {
        guard let newest = rows.first?.batch else { return nil }
        let failed = rows.filter { $0.batch == newest }.compactMap { row -> String? in
            if case .failed(let reason) = row.state { "\(row.name): \(reason)" } else { nil }
        }
        guard !failed.isEmpty else { return nil }
        title = "\(failed.count) failed"
        help = failed.joined(separator: "\n")
    }
}
