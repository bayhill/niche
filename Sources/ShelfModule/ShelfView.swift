import NotchCore
import SwiftUI

/// How many whole cards fit across a page or a Home box, and how wide each is: four on today's page and in a
/// 3×2 box, three in a 2×2 box, six on a page four columns wide. Three rows tall, they widen in step to keep their
/// shape: three across three columns, four across four. They share the width, so none is cut at the edge; the
/// rest scroll in from the right.
nonisolated struct ShelfCardFit: Equatable, Sendable {
    /// The narrowest a card gets before one fewer fits: room for a kind and size and a middle-truncated name.
    static let minimumWidth: CGFloat = 130

    let count: Int
    let width: CGFloat

    /// - Parameter height: the room's height. Taller than a page of two rows, the narrowest grows with it, so the
    ///   cards keep their shape rather than turning into slivers: three rows fit fewer, wider ones.
    init(width available: CGFloat, height: CGFloat = PanelLayout.pageSize.height) {
        let room = available - 2 * CardRow<EmptyView>.margin, gap = Tokens.Spacing.s
        let narrowest = (Self.minimumWidth * max(1, height / PanelLayout.pageSize.height)).rounded(.down)
        count = max(1, Int((room + gap) / (narrowest + gap)))
        width = ((room - CGFloat(count - 1) * gap) / CGFloat(count)).rounded(.down)
    }

    /// The fit for a Home box of `size`, or with `nil` the page for a tab's grid (`tabGrid`).
    /// `drawn` is the box as Home draws it (`\.homeBoxRoom`), wider than its cells where Home fills its width.
    init(_ size: HomeSize?, tabGrid: HomeSize = HomeGrid.standard, drawn: CGSize? = nil) {
        let room = PanelLayout.roomSize(box: size, tabGrid: tabGrid, drawn: drawn)
        self.init(width: room.width, height: room.height)
    }
}

/// The lines the page and the widget share.
nonisolated enum ShelfCopy {
    static let emptyTitle = "Drop files on the notch"
    static let emptyMessage = "Hold ⌥ to shelve images instead of converting them."
    /// What a click on an item does.
    static let itemHelp = "Quick Look"

    /// A card's caption: the kind, then the size where the item has one.
    static func caption(kind: String, size: Int64?) -> String {
        size.map { "\(kind) · \(Format.bytes($0))" } ?? kind
    }
}

/// The Shelf page: a header and one row of file cards, newest first. As many whole cards as the width holds (four
/// on the page, three in a 2×2 box); older items scroll in from the right. Same card language as the Clipboard page.
struct ShelfPage: View {
    let module: ShelfModule
    /// `false` lays the row out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size
    @Environment(\.tabGrid) private var tabGrid
    /// The box as Home draws it, wider than its cells where Home fills its width.
    @Environment(\.homeBoxRoom) private var drawnRoom

    var body: some View {
        let items = module.items
        let fit = ShelfCardFit(size, tabGrid: tabGrid, drawn: drawnRoom)
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            SectionHeader("Shelf", symbol: "tray.full", count: items.isEmpty ? nil : "\(items.count)") {
                if !items.isEmpty {
                    GlassIconButton("trash", label: "Clear Shelf", kind: .plain, size: 20) { module.clear() }
                        .transition(.opacity)
                }
            }

            ZStack {
                if items.isEmpty {
                    StatePrompt(symbol: "tray", title: ShelfCopy.emptyTitle, message: ShelfCopy.emptyMessage)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    CardRow(scrolls: scrolls) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            ShelfCard(item: item, module: module, isHero: index == 0)
                                .frame(width: fit.width)
                                .motionAppear(min(index, 6))
                                .transition(.asymmetric(insertion: .identity, removal: .scale(scale: 0.6).combined(with: .opacity)))
                        }
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await module.prune() }
    }
}

/// One file: picture, name, then kind, size and age. Click shows it in Quick Look, drag takes the file out; hover offers
/// Reveal in Finder and removal, and its menu also copies it.
struct ShelfCard: View {
    let item: ShelfItem
    let module: ShelfModule
    /// The newest card's picture is where the "+3" beside the notch flies to.
    let isHero: Bool
    @State private var hovering = false

    var body: some View {
        let kind = ShelfItemKind.of(item)
        Button { module.clickQuickLook(item) } label: {
            // A tile among others, not the widget's own card: the same margin wherever it is drawn.
            GlassCard(padding: Tokens.Spacing.m, hoverable: true) {
                if isHero { picture(kind).notchHero(.shelf) } else { picture(kind) }
                Text(item.name).notchStyle(.body).lineLimit(1).truncationMode(.middle)
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(ShelfCopy.caption(kind: kind.label, size: item.size)).notchStyle(.caption).lineLimit(1)
                    Spacer(minLength: Tokens.Spacing.xs)
                    AgeText(since: item.addedAt)
                }
            }
        }
        .buttonStyle(CardPressStyle())
        .fileDragSource([item.url])  // exactly this card's file
        .modifier(ShelfItemMenu(item: item, module: module))
        .overlay(alignment: .topTrailing) {
            if hovering {
                // On the picture's corner, in glass so they read over any picture.
                HStack(spacing: Tokens.Spacing.xs) {
                    GlassIconButton("folder", label: "Reveal in Finder", kind: .glass, size: 20) { module.reveal(item) }
                    GlassIconButton("xmark", label: "Remove from Shelf", kind: .glass, size: 20) { module.remove(item.id) }
                }
                    .padding(.top, Tokens.Spacing.m + Tokens.Spacing.xs)
                    .padding(.trailing, Tokens.Spacing.m + Tokens.Spacing.xs)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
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

    /// The thumbnail fills the space left in the card; pages and icons fit inside it, photos fill it.
    private func picture(_ kind: ShelfItemKind) -> some View {
        Tokens.Colors.cardFill
            .overlay {
                if let thumbnail = module.thumbnail(for: item) {
                    Image(decorative: thumbnail.cgImage, scale: 2)
                        .resizable()
                        .aspectRatio(contentMode: kind.fillsPreview ? .fill : .fit)
                        .padding(kind.fillsPreview ? 0 : Tokens.Spacing.xs)
                        .transition(.opacity)
                } else {
                    Image(systemName: kind.symbol)
                        .font(NotchTextStyle.display.font)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous)
                    .strokeBorder(Tokens.Colors.hairline, lineWidth: 1)
            }
    }
}


/// An item's menu, on its card and its row: what a click and the hover buttons do, and Copy.
struct ShelfItemMenu: ViewModifier {
    let item: ShelfItem
    let module: ShelfModule

    func body(content: Content) -> some View {
        content.contextMenu {
            Button("Quick Look", systemImage: "eye") { module.quickLook(item) }
            Button("Reveal in Finder", systemImage: "folder") { module.reveal(item) }
            Button("Copy", systemImage: "doc.on.doc") { module.copy(item) }
            Divider()
            Button("Remove", systemImage: "xmark") { module.remove(item.id) }
        }
        .accessibilityAction(named: "Quick Look") { module.quickLook(item) }
    }
}
