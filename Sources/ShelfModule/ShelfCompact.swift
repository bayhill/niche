import NotchCore
import SwiftUI

/// How a Home box smaller than two cells lays out the shelf: columns of rows, the newest item first, reading down
/// each column. `nil` for the sizes that get the page.
nonisolated struct ShelfCompactFit: Equatable, Sendable {
    /// Rows side by side: one per column of the box.
    let columns: Int
    /// Rows stacked in each column: one in a single row of Home, three in two.
    let rows: Int

    init?(_ size: HomeSize?) {
        guard let size, size.area <= 2 else { return nil }
        columns = size.columns
        rows = size.rows == 1 ? 1 : 3
    }

    /// The gap between stacked rows: three rows leave a band under them in a box two cells tall (a fourth does not
    /// fit), so the band is shared out between them.
    var rowSpacing: CGFloat { rows > 1 ? Tokens.Spacing.s : 0 }

    /// How many items the box shows; older ones are on the tab.
    var count: Int { columns * rows }

    /// The first `count` of `items`, split into `columns` columns of up to `rows` each.
    func split<Item>(_ items: [Item]) -> [[Item]] {
        let shown = Array(items.prefix(count))
        return stride(from: 0, to: shown.count, by: rows).map { Array(shown[$0..<min($0 + rows, shown.count)]) }
    }

    /// A row's second line: the size (or the kind, for a folder) and how long ago it was shelved.
    static func detail(size: Int64?, kind: String, age: TimeInterval) -> String {
        "\(size.map(Format.bytes) ?? kind) · \(Format.age(seconds: age))"
    }
}

/// The view in a Home box: the compact card in a box of one or two cells, the page anywhere bigger and on its tab.
struct ShelfPanel: View {
    let module: ShelfModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        if let fit = ShelfCompactFit(size) {
            ShelfCompactCard(module: module, fit: fit)
        } else {
            ShelfPage(module: module, scrolls: scrolls)
        }
    }
}

/// The newest few items as rows: click reveals in Finder, drag takes the file out. Everything else is on the tab.
struct ShelfCompactCard: View {
    let module: ShelfModule
    let fit: ShelfCompactFit

    var body: some View {
        let items = module.items
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Shelf", symbol: "tray.full") {
                if !items.isEmpty {
                    Text("\(items.count) of \(module.capacity)")
                        .notchStyle(.caption)
                        .contentTransition(.numericText(value: Double(items.count)))
                        .notchHero(.shelf)
                        .transition(.opacity)
                }
            }
            if items.isEmpty {
                EmptyState(symbol: "tray", title: ShelfCopy.emptyTitle, compact: true).transition(.opacity)
            } else {
                // Ages are kept fresh, as on the cards.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    HStack(alignment: .top, spacing: Tokens.Spacing.xs) {
                        ForEach(Array(fit.split(items).enumerated()), id: \.offset) { _, column in
                            VStack(alignment: .leading, spacing: fit.rowSpacing) {
                                ForEach(column) { item in
                                    ShelfCompactRow(item: item, module: module, now: context.date)
                                        .transition(.opacity)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    // The rows' hover fill reaches into the card's padding, so their pictures line up with the header.
                    .padding(.horizontal, -6)
                }
                .transition(.opacity)
            }
        }
        .motion(Motion.morph, value: items.map(\.id))
        .task { await module.prune() }
    }
}

/// One item: its picture, name, size and age.
private struct ShelfCompactRow: View {
    let item: ShelfItem
    let module: ShelfModule
    let now: Date

    var body: some View {
        let kind = ShelfItemKind.of(item)
        Button { module.reveal(item) } label: {
            ResultRow(
                thumbnail: module.thumbnail(for: item), symbol: kind.symbol, title: item.name,
                detail: ShelfCompactFit.detail(size: item.size, kind: kind.label, age: now.timeIntervalSince(item.addedAt))
            )
        }
        .buttonStyle(RowButtonStyle())
        .fileDragSource([item.url])  // exactly this row's file
        .task(id: item.path) { await module.loadThumbnail(for: item) }
        .help(item.path)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kind.label), \(item.name)\(item.size.map { ", " + Format.bytes($0) } ?? "")")
        .accessibilityHint("Reveals the file in Finder. Drag to move it elsewhere.")
    }
}
