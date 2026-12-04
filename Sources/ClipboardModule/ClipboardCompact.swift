import NotchCore
import SwiftUI

/// How a Home box one cell wide or one cell high lays out the history: columns of rows, the newest clip first,
/// reading down each column. `nil` for the sizes that get the page (`HomeFit.large` and the tab).
nonisolated struct ClipboardCompactFit: Equatable, Sendable {
    /// A row's height: `ResultRow`'s 30 plus `RowButtonStyle`'s 4 above and below.
    static let rowHeight: CGFloat = 30 + 2 * 4
    /// A `SectionHeader`'s height.
    static let headerHeight: CGFloat = 16

    /// Rows side by side: one per column of the box.
    let columns: Int
    /// Rows stacked in each column: one in a single row of Home, else as many as the height holds (three at 1×2,
    /// five at 1×3).
    let rows: Int

    init?(_ size: HomeSize?) {
        switch HomeFit(size) {
        case .small, .strip, .column: break
        case .large, .page: return nil
        }
        guard let size else { return nil }
        columns = size.columns
        rows = size.rows == 1 ? 1 : Self.rows(fitting: Self.listHeight(for: size))
    }

    /// The room under the header in a box of `size`: its height less the card's padding, the header and the gap
    /// under it.
    static func listHeight(for size: HomeSize) -> CGFloat {
        PanelLayout.boxSize(for: size).height - 2 * Tokens.Spacing.m - headerHeight - Tokens.Spacing.xs
    }

    /// How many rows, `rowSpacing` apart, fit in `height`.
    static func rows(fitting height: CGFloat) -> Int {
        max(1, Int((height + Tokens.Spacing.s) / (rowHeight + Tokens.Spacing.s)))
    }

    /// The gap between stacked rows.
    var rowSpacing: CGFloat { rows > 1 ? Tokens.Spacing.s : 0 }

    /// How many clips the box shows; older ones are on the tab.
    var count: Int { columns * rows }

    /// The first `count` of `items`, split into `columns` columns of up to `rows` each.
    func split<Item>(_ items: [Item]) -> [[Item]] {
        let shown = Array(items.prefix(count))
        return stride(from: 0, to: shown.count, by: rows).map { Array(shown[$0..<min($0 + rows, shown.count)]) }
    }

    /// A row's first line: the text, the link without its scheme, the colour's hex, or an image's pixel size.
    static func title(_ entry: ClipboardEntry) -> String {
        switch entry.kind {
        case .text: entry.preview
        case .link(let display): display
        case .colour(let colour): colour.hex
        case .image: entry.pixelSize.map { "\(Int($0.width)) × \(Int($0.height))" } ?? "Image"
        }
    }

    /// A row's second line: where the clip came from, when known, and how long ago it was copied.
    static func detail(_ entry: ClipboardEntry, age: TimeInterval) -> String {
        [entry.sourceApp, Format.age(seconds: age)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// What the page and every widget say before there are clips: one `StatePrompt`, in the same words at every size.
nonisolated struct ClipboardPrompt: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        /// Start reading again after a relaunch; macOS then asks at each read.
        case resume
        /// Clipboard access was refused: the answer is in System Settings.
        case openSystemSettings
        /// Clear the page's filter.
        case showAll
    }

    let symbol: String
    let title: String
    let message: String
    let action: Action?

    /// `nil` while there are clips to show.
    init?(status: ClipboardStatus, isEmpty: Bool) {
        switch status {
        case .off:
            (symbol, title, message, action) = (
                "doc.on.clipboard", "Clipboard is off", "Turn it on in Niche Settings to keep what you copy.", nil
            )
        case .paused:
            (symbol, title, message, action) = (
                "pause.circle", "Resume clipboard history", "macOS asks each time Niche reads the clipboard.", .resume
            )
        case .denied:
            (symbol, title, message, action) = (
                "hand.raised", "Allow clipboard access", "Privacy & Security controls pasting from other apps.",
                .openSystemSettings
            )
        case .monitoring where isEmpty:
            (symbol, title, message, action) = (ClipFilter.all.symbol, ClipFilter.all.emptyTitle, ClipFilter.all.emptyMessage, nil)
        case .monitoring:
            return nil
        }
    }

    /// The page filtered to a kind the history holds none of, though it holds others.
    init(emptyFilter filter: ClipFilter) {
        (symbol, title, message, action) = (filter.symbol, filter.emptyTitle, filter.emptyMessage, .showAll)
    }

    var actionTitle: String? {
        switch action {
        case .resume: "Resume"
        case .openSystemSettings: "Open System Settings"
        case .showAll: "Show All Clips"
        case nil: nil
        }
    }

    /// The button's icon in a one-cell widget.
    var actionSymbol: String {
        switch action {
        case .resume: "play.fill"
        case .openSystemSettings: "gear"
        case .showAll, nil: "line.3.horizontal.decrease.circle"
        }
    }
}

extension ClipboardPrompt {
    /// The prompt, with its button wired to `module`. Resuming is the tab's one accent; System Settings stays standard.
    @MainActor func view(_ module: ClipboardModule) -> StatePrompt {
        let button = action.flatMap { action in
            actionTitle.map { title in
                StateAction(title, symbol: actionSymbol, prominence: action == .resume ? .accent : .standard) {
                    switch action {
                    case .resume: module.resume()
                    case .openSystemSettings: module.openSettings()
                    case .showAll: module.filter = .all
                    }
                }
            }
        }
        return StatePrompt(symbol: symbol, title: title, message: message, action: button)
    }
}

/// The view in a Home box: the compact card in a box one cell wide or high, the page in a 2×2 or 3×2 box and on its tab.
struct ClipboardPanel: View {
    let module: ClipboardModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        if let fit = ClipboardCompactFit(size) {
            ClipboardCompactCard(module: module, fit: fit)
        } else {
            ClipboardPage(module: module, scrolls: scrolls)
        }
    }
}

/// The newest few clips as rows; a click copies one again. Everything else is on the tab.
struct ClipboardCompactCard: View {
    let module: ClipboardModule
    let fit: ClipboardCompactFit

    var body: some View {
        // The order of copying: a pinned clip does not hold the newest one out of a small widget.
        let entries = module.newestFirst
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader(
                "Clipboard", symbol: "doc.on.clipboard",
                count: module.status == .monitoring && !entries.isEmpty ? "\(entries.count)" : nil
            ) {}
            if let prompt = ClipboardPrompt(status: module.status, isEmpty: entries.isEmpty) {
                prompt.view(module).id(prompt.title).transition(.opacity)
            } else {
                // Ages are kept fresh, as on the cards.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    HStack(alignment: .top, spacing: Tokens.Spacing.xs) {
                        ForEach(Array(fit.split(entries).enumerated()), id: \.offset) { _, column in
                            VStack(alignment: .leading, spacing: fit.rowSpacing) {
                                ForEach(column) { entry in
                                    ClipboardCompactRow(entry: entry, module: module, now: context.date).transition(.opacity)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    // The rows' hover fill reaches into the card's padding, so their marks line up with the header.
                    .rowBleed()
                }
                .transition(.opacity)
            }
        }
        .motion(Motion.morph, value: entries.map(\.id))
        .motion(Motion.morph, value: module.status)
        .onAppear { module.recheckAccess() }
    }
}

/// One clip as the kit's row, cut at the end since a clip is read from its start: its picture, swatch or kind, what
/// it says, then where it came from and when, and a pin when it is pinned. The rest is in its context menu.
private struct ClipboardCompactRow: View {
    let entry: ClipboardEntry
    let module: ClipboardModule
    let now: Date

    var body: some View {
        let confirmed = module.confirmedID == entry.id
        let pinned = module.isPinned(entry.id)
        Button { module.copy(entry) } label: { row(confirmed: confirmed, pinned: pinned) }
            .buttonStyle(RowButtonStyle())
            .contextMenu { ClipMenuItems(entry: entry, module: module) }
            .motion(Motion.quick, value: confirmed)
            .help("Copy again")
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(pinned ? "Pinned " : "")\(entry.kind.label): \(ClipboardCompactFit.title(entry))")
            .accessibilityHint("Copies it again")
    }

    @ViewBuilder private func row(confirmed: Bool, pinned: Bool) -> some View {
        let title = ClipboardCompactFit.title(entry)
        let detail = ClipboardCompactFit.detail(entry, age: now.timeIntervalSince(entry.copiedAt))
        if case .colour(let colour) = entry.kind {
            ResultRow(title: title, detail: detail, truncation: .tail) {
                Swatch(red: Double(colour.red) / 255, green: Double(colour.green) / 255, blue: Double(colour.blue) / 255)
            } accessory: {
                mark(confirmed: confirmed, pinned: pinned)
            }
        } else {
            ResultRow(
                thumbnail: module.thumbnail(for: entry.id), symbol: entry.kind.symbol, title: title, detail: detail,
                truncation: .tail
            ) {
                mark(confirmed: confirmed, pinned: pinned)
            }
        }
    }

    /// "Copied": a check for the moment after a click; otherwise a pin on a pinned clip.
    @ViewBuilder private func mark(confirmed: Bool, pinned: Bool) -> some View {
        if confirmed {
            Image(systemName: "checkmark").font(NotchTextStyle.caption.font).foregroundStyle(TintRole.success.color)
                .transition(.opacity)
        } else if pinned {
            Image(systemName: "pin.fill").font(NotchTextStyle.caption.font).foregroundStyle(Tokens.Colors.textTertiary)
                .transition(.opacity)
        }
    }
}
