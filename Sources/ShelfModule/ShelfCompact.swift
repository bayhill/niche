import NotchCore
import SwiftUI

/// How a Home box one cell wide or one cell tall lays out the shelf: columns of rows, the newest item first, reading
/// down each column. `nil` for the sizes that get the page.
nonisolated struct ShelfCompactFit: Equatable, Sendable {
    /// A row's height: `ResultRow`'s 30 pt and the 4 pt `RowButtonStyle` puts above and below it.
    static let rowHeight: CGFloat = 30 + 2 * 4
    /// `SectionHeader`'s height.
    static let headerHeight: CGFloat = 16

    /// Rows side by side: one per column of the box.
    let columns: Int
    /// Rows stacked in each column: as many as the box's height holds, one in a single row of Home, three in two,
    /// five in three.
    let rows: Int

    init?(_ size: HomeSize?) {
        guard let size, [.small, .strip, .column].contains(HomeFit(size)) else { return nil }
        columns = size.columns
        rows = Self.rows(fitting: PanelLayout.boxSize(for: size).height)
    }

    /// How many rows fit under the header in a box `height` tall, `rowSpacing` apart.
    static func rows(fitting height: CGFloat) -> Int {
        let room = height - 2 * Tokens.Spacing.m - headerHeight - Tokens.Spacing.xs
        return max(1, Int((room + Tokens.Spacing.s) / (rowHeight + Tokens.Spacing.s)))
    }

    /// The gap between stacked rows: the rows leave a band under them in a box two or more cells tall (one more row
    /// does not fit), so the band is shared out between them.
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

/// The view in a Home box: the compact card in a box one cell wide or tall, the page anywhere bigger and on its tab.
/// Quick Look, opened by a click on an item or from its menu, takes the keyboard until it closes.
struct ShelfPanel: View {
    let module: ShelfModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        Group {
            if let fit = ShelfCompactFit(size) {
                ShelfCompactCard(module: module, fit: fit)
            } else {
                ShelfPage(module: module, scrolls: scrolls)
            }
        }
        .background(ShelfKeyAnchor(module: module))
        .onDisappear { module.endHover() }
    }
}

/// The newest few items as rows: click shows it in Quick Look, drag takes the file out, hover offers Reveal in Finder,
/// and its menu also copies or removes it. Clearing the shelf is on the tab.
struct ShelfCompactCard: View {
    let module: ShelfModule
    let fit: ShelfCompactFit

    var body: some View {
        let items = module.items
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Shelf", symbol: "tray.full", count: items.isEmpty ? nil : "\(items.count)")
            if items.isEmpty {
                StatePrompt(symbol: "tray", title: ShelfCopy.emptyTitle, message: ShelfCopy.emptyMessage)
                    .transition(.opacity)
            } else {
                // Ages are kept fresh, as on the cards.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    HStack(alignment: .top, spacing: Tokens.Spacing.xs) {
                        ForEach(Array(fit.split(items).enumerated()), id: \.offset) { _, column in
                            VStack(alignment: .leading, spacing: fit.rowSpacing) {
                                ForEach(column) { item in
                                    ShelfCompactRow(item: item, module: module, now: context.date, isHero: item.id == items.first?.id)
                                        .transition(.opacity)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    // The rows' hover fill reaches into the card's padding, so their pictures line up with the header.
                    .rowBleed()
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
    /// The newest item's picture is where the "+3" beside the notch flies to.
    let isHero: Bool
    @State private var hovering = false

    var body: some View {
        let kind = ShelfItemKind.of(item)
        Button { module.clickQuickLook(item) } label: {
            ResultRow(
                thumbnail: module.thumbnail(for: item), symbol: kind.symbol, title: item.name,
                detail: ShelfCompactFit.detail(size: item.size, kind: kind.label, age: now.timeIntervalSince(item.addedAt))
            )
            .overlay(alignment: .leading) {
                // A stand-in the size of the row's picture: the hero needs a view of its own to land on.
                if isHero { Color.clear.frame(width: 26, height: 26).notchHero(.shelf) }
            }
        }
        .buttonStyle(RowButtonStyle())
        .fileDragSource([item.url])  // exactly this row's file
        .modifier(ShelfItemMenu(item: item, module: module))
        .overlay(alignment: .trailing) {
            if hovering {
                GlassIconButton("folder", label: "Reveal in Finder", kind: .plain, size: 20) { module.reveal(item) }
                    .padding(.trailing, Tokens.Spacing.xs)
                    .transition(.opacity)
            }
        }
        .onHover { inside in
            hovering = inside
            module.hover(item.id, inside: inside)
        }
        .motion(Motion.quick, value: hovering)
        .task(id: item.path) { await module.loadThumbnail(for: item) }
        .help(ShelfCopy.itemHelp)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kind.label), \(item.name)\(item.size.map { ", " + Format.bytes($0) } ?? "")")
        .accessibilityHint("Shows the file in Quick Look. Drag to move it elsewhere.")
        .accessibilityAction(named: "Reveal in Finder") { module.reveal(item) }
    }
}
