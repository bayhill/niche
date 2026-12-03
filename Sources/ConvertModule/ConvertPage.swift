import ImageEngine
import NotchCore
import SwiftUI

/// Which view Convert draws: the card in any Home box, the whole-height card included; the page on its own tab.
enum ConvertLayout: Equatable, Sendable {
    case card
    case page

    init(_ size: HomeSize?) { self = size == nil ? .page : .card }
}

/// The module's panel: the card on Home, the page on its own tab.
struct ConvertPanel: View {
    let module: ConvertModule
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        switch ConvertLayout(size) {
        case .card: ConvertCard(module: module)
        case .page: ConvertPage(module: module)
        }
    }
}

/// The page (`PanelLayout.pageSize`): the drop area with the options, one Home column wide, and the recent
/// conversions beside it. Drops land anywhere on the notch; the area says what they become.
struct ConvertPage: View {
    let module: ConvertModule

    var body: some View {
        HStack(spacing: PanelLayout.gap) {
            DropArea(module: module).frame(width: PanelLayout.boxSize(for: .tall).width)
            RecentList(module: module)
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
            SectionHeader("Convert", symbol: "photo") { ConvertHeaderTrailing(module: module) }
            ZStack(alignment: .top) {
                if module.showingOptions {
                    OptionsPanel(module: module)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                } else {
                    EmptyState(symbol: "arrow.down.doc", title: "Drop images here", message: "PNG, JPEG and HEIC become WebP")
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct RecentList: View {
    let module: ConvertModule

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
                        message: "Click one to reveal it in Finder, or drag it out"
                    )
                    .transition(.opacity)
                } else {
                    // Two columns of equal width, read down the first, then the second; the second stays empty
                    // until a fourth row arrives, so the first never reflows.
                    let rows = ConvertRowWindow.rows(module.rows, limit: ConvertModule.pageLimit)
                    let perColumn = ConvertModule.visibleLimit
                    HStack(alignment: .top, spacing: Tokens.Spacing.l) {
                        RowList(module: module, rows: Array(rows.prefix(perColumn))).frame(maxWidth: .infinity)
                        RowList(module: module, rows: Array(rows.dropFirst(perColumn))).frame(maxWidth: .infinity)
                    }
                    .transition(.opacity)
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
