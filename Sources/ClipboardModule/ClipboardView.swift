import NotchCore
import SwiftUI

/// How many whole cards fit across a page or a Home box, and how wide each is: four on today's page and in a
/// 3×2 box, three in a 2×2 box, six on a page four columns wide. Three rows tall, they widen in step to keep their
/// shape: three across three columns, four across four. They share the width, so none is cut at the edge; the
/// rest scroll in from the right.
nonisolated struct ClipboardCardFit: Equatable, Sendable {
    /// The narrowest a card gets before one fewer fits: room for a kind label and the remove button.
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

/// The Clipboard page: a header and one row of clip cards, newest first. As many whole cards as the width holds
/// (four on the page, three in a 2×2 box); older clips scroll in from the right. The header's menu filters the row to
/// one kind and clears the history; the count then reads "2 of 9".
struct ClipboardPage: View {
    let module: ClipboardModule
    /// `false` lays the row out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size
    @Environment(\.tabGrid) private var tabGrid
    /// The box as Home draws it, wider than its cells where Home fills its width.
    @Environment(\.homeBoxRoom) private var drawnRoom

    var body: some View {
        let all = module.entries
        let entries = module.filter.apply(all)
        let fit = ClipboardCardFit(size, tabGrid: tabGrid, drawn: drawnRoom)
        // Keyed to the whole history, so a filter that matches nothing keeps the menu that set it.
        let showsList = module.status == .monitoring && !all.isEmpty
        let count = module.filter == .all ? "\(all.count)" : "\(entries.count) of \(all.count)"
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            SectionHeader("Clipboard", symbol: "doc.on.clipboard", count: showsList ? count : nil) {
                if showsList { ClipboardMenu(module: module).transition(.opacity) }
            }

            ZStack {
                if let prompt = ClipboardPrompt(status: module.status, isEmpty: all.isEmpty) {
                    prompt.view(module).id(prompt.title).transition(.opacity)
                } else if entries.isEmpty {
                    let prompt = ClipboardPrompt(emptyFilter: module.filter)
                    prompt.view(module).id(prompt.title).transition(.opacity)
                } else {
                    CardRow(scrolls: scrolls) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            ClipCard(entry: entry, module: module)
                                .frame(width: fit.width)
                                .motionAppear(min(index, 6))
                                .transition(.asymmetric(insertion: .identity, removal: .scale(scale: 0.6).combined(with: .opacity)))
                        }
                    }
                    .id(module.filter)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .motion(Motion.morph, value: module.filter)
        .onAppear { module.recheckAccess() }
    }
}

/// The header's one button: a native menu that shows one kind of clip or all of them, and clears the history. Filled
/// while a filter is on.
private struct ClipboardMenu: View {
    let module: ClipboardModule

    var body: some View {
        let filtered = module.filter != .all
        GlassIconMenuButton(
            filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
            label: "Filter or Clear History", kind: .plain, size: 20, tint: filtered ? .primary : .secondary
        ) {
            Picker("Show", selection: Binding(get: { module.filter }, set: { module.filter = $0 })) {
                ForEach(ClipFilter.allCases, id: \.self) { filter in Text(filter.title).tag(filter) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Clear History", role: .destructive) { module.clear() }
        }
        .accessibilityValue(filtered ? module.filter.title : "")
    }
}

/// One clip: kind, preview, source app and age. Click copies it again; hover offers removal, and its context menu
/// pinning and converting. A pinned clip carries a pin in place of its kind's symbol.
struct ClipCard: View {
    let entry: ClipboardEntry
    let module: ClipboardModule
    @State private var hovering = false

    var body: some View {
        let confirmed = module.confirmedID == entry.id
        let pinned = module.isPinned(entry.id)
        Button { module.copy(entry) } label: {
            // A card among others, not the widget's own: the same margin wherever it is drawn.
            GlassCard(padding: Tokens.Spacing.m, highlighted: confirmed, hoverable: true) {
                SectionHeader(entry.kind.label, symbol: confirmed ? "checkmark" : pinned ? "pin.fill" : entry.kind.symbol) {
                    // Space for the header's button, which sits outside the card's.
                    Color.clear.frame(width: 1)
                }
                preview
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(entry.sourceApp ?? "").notchStyle(.caption).lineLimit(1)
                    Spacer(minLength: Tokens.Spacing.xs)
                    AgeText(since: entry.copiedAt)
                }
            }
        }
        .buttonStyle(CardPressStyle())
        .overlay(alignment: .topTrailing) {
            if hovering {
                GlassIconButton("xmark", label: "Remove from History", kind: .plain, size: 20) { module.remove(entry.id) }
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                    .padding(.top, Tokens.Spacing.m - 2)
                    .padding(.trailing, Tokens.Spacing.s)
            }
        }
        .contextMenu { ClipMenuItems(entry: entry, module: module) }
        .onHover { hovering = $0 }
        .motion(Motion.quick, value: hovering)
        .help("Copy again")
        .accessibilityElement(children: .contain)
        .accessibilityLabel((pinned ? "Pinned " : "") + accessibilityText)
    }

    @ViewBuilder private var preview: some View {
        switch entry.kind {
        case .text:
            Text(entry.preview).notchStyle(.body).lineLimit(5).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .link(let display):
            Text(ClipCardText.wrappable(display)).notchStyle(.body).lineLimit(5).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .colour(let colour):
            VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
                Swatch(red: Double(colour.red) / 255, green: Double(colour.green) / 255, blue: Double(colour.blue) / 255)
                Text(colour.hex).notchStyle(.numeric).lineLimit(1)
            }
        case .image:
            // The picture fills whatever room is left without ever widening the card.
            Tokens.Colors.cardFill
                .overlay {
                    if let thumbnail = module.thumbnail(for: entry.id) {
                        Image(decorative: thumbnail.cgImage, scale: 2)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .transition(.opacity)
                    } else {
                        Image(systemName: "photo").foregroundStyle(Tokens.Colors.textTertiary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous)
                        .strokeBorder(Tokens.Colors.hairline, lineWidth: 1)
                }
                .help(dimensions ?? "Image")
        }
    }

    private var dimensions: String? {
        entry.pixelSize.map { "\(Int($0.width)) × \(Int($0.height))" }
    }

    private var accessibilityText: String {
        let source = entry.sourceApp.map { ", from \($0)" } ?? ""
        switch entry.kind {
        case .text: return "Text\(source): \(entry.preview)"
        case .link(let display): return "Link\(source): \(display)"
        case .colour(let colour): return "Colour\(source): \(colour.hex)"
        case .image: return "Image\(source), \(dimensions ?? "unknown size")"
        }
    }
}

/// A clip's context menu, on its card and its row: copy, pin, convert an image, remove.
struct ClipMenuItems: View {
    let entry: ClipboardEntry
    let module: ClipboardModule

    var body: some View {
        Button("Copy", systemImage: "doc.on.doc") { module.copy(entry) }
        if module.isPinned(entry.id) {
            Button("Unpin", systemImage: "pin.slash") { module.setPinned(entry.id, false) }
        } else {
            Button("Pin", systemImage: "pin") { module.setPinned(entry.id, true) }
        }
        if entry.isImage, module.canConvert {
            Button("Convert to WebP", systemImage: "wand.and.sparkles") { module.convert(entry) }
        }
        Divider()
        Button("Remove from History", systemImage: "xmark", role: .destructive) { module.remove(entry.id) }
    }
}

/// How a card sets a clip's text.
nonisolated enum ClipCardText {
    /// A link that may wrap after each "/" and ".", so a narrow card breaks "developer.apple.com" between its parts
    /// rather than inside one. The marks are zero-width spaces, never copied: a click copies the clip itself.
    static func wrappable(_ link: String) -> String {
        link.replacingOccurrences(of: "/", with: "/\u{200B}").replacingOccurrences(of: ".", with: ".\u{200B}")
    }
}

/// Settings pane: history size, and what is never recorded. The switch is the pane's own, above it.
struct ClipboardSettings: View {
    let module: ClipboardModule
    let settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Picker("History size", selection: Binding(
                    get: { settings.get(ClipboardModule.historySizeKey) },
                    set: { module.setHistorySize($0) }
                )) {
                    ForEach(ClipboardModule.historySizes, id: \.self) { size in
                        Text("\(size) clips, up to \(ClipboardLimits(historySize: size).maxImageEntries) images").tag(size)
                    }
                }
            } footer: {
                Text(
                    "History, pinned clips included, stays in memory and is never written to disk. Not recorded: copies marked private or "
                        + "transient (passwords), anything copied while 1Password, Bitwarden, Passwords or Keychain Access "
                        + "is in front, text over 100 KB and images over 20 MB."
                )
            }
            Section {
                Toggle("Add files copied in Finder to the Shelf", isOn: settings.binding(ClipboardModule.filesToShelfKey))
            } footer: {
                Text(
                    "When off, copied files are ignored. When on, each file copied in Finder is added to the Shelf as a "
                        + "reference; Shelf items are kept on disk, including after a restart, until removed from the Shelf."
                )
            }
            if module.status == .denied {
                Section {
                    LabeledContent("macOS blocks clipboard access") {
                        Button("Open System Settings") { module.openSettings() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
