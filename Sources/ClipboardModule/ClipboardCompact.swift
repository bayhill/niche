import NotchCore
import SwiftUI

/// How a Home box smaller than two cells lays out the history: columns of rows, the newest clip first, reading down
/// each column. `nil` for the sizes that get the page.
nonisolated struct ClipboardCompactFit: Equatable, Sendable {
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
                "hand.raised", "Allow clipboard access", "Privacy & Security lists Niche under pasting from other apps.",
                .openSystemSettings
            )
        case .monitoring where isEmpty:
            (symbol, title, message, action) = (
                "doc.on.clipboard", "Copy text or an image", "What you copy appears here and stays in memory only.", nil
            )
        case .monitoring:
            return nil
        }
    }

    var actionTitle: String? {
        switch action {
        case .resume: "Resume"
        case .openSystemSettings: "Open System Settings"
        case nil: nil
        }
    }
}

extension ClipboardPrompt {
    /// The prompt, with its button wired to `module`. Resuming is the tab's one accent; System Settings stays standard.
    @MainActor func view(_ module: ClipboardModule) -> StatePrompt {
        let button = action.flatMap { action in
            actionTitle.map { title in
                StateAction(title, prominence: action == .resume ? .accent : .standard) {
                    switch action {
                    case .resume: module.resume()
                    case .openSystemSettings: module.openSettings()
                    }
                }
            }
        }
        return StatePrompt(symbol: symbol, title: title, message: message, action: button)
    }
}

/// The view in a Home box: the compact card in a box of one or two cells, the page anywhere bigger and on its tab.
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
        let entries = module.entries
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Clipboard", symbol: "doc.on.clipboard") {
                if module.status == .monitoring, !entries.isEmpty {
                    Text("\(entries.count) of \(module.capacity)")
                        .notchStyle(.caption)
                        .contentTransition(.numericText(value: Double(entries.count)))
                        .transition(.opacity)
                }
            }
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

/// One clip, laid out like the design kit's `ResultRow` but cut at the end, since a clip is read from its start: its
/// picture, swatch or kind, what it says, then where it came from and when.
private struct ClipboardCompactRow: View {
    let entry: ClipboardEntry
    let module: ClipboardModule
    let now: Date

    var body: some View {
        let confirmed = module.confirmedID == entry.id
        Button { module.copy(entry) } label: {
            HStack(spacing: Tokens.Spacing.s) {
                leading
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(ClipboardCompactFit.title(entry)).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                    Text(ClipboardCompactFit.detail(entry, age: now.timeIntervalSince(entry.copiedAt)))
                        .notchStyle(.caption).lineLimit(1)
                }
                Spacer(minLength: Tokens.Spacing.xs)
                if confirmed {
                    Image(systemName: "checkmark").font(NotchTextStyle.caption.font).foregroundStyle(TintRole.success.color)
                        .transition(.opacity)
                }
            }
            .frame(height: 30)
        }
        .buttonStyle(RowButtonStyle())
        .motion(Motion.quick, value: confirmed)
        .help("Copy again")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.kind.label): \(ClipboardCompactFit.title(entry))")
        .accessibilityHint("Copies it again")
    }

    @ViewBuilder private var leading: some View {
        switch entry.kind {
        case .colour(let colour):
            Color(red: Double(colour.red) / 255, green: Double(colour.green) / 255, blue: Double(colour.blue) / 255)
        case .image:
            if let thumbnail = module.thumbnail(for: entry.id) {
                Image(decorative: thumbnail.cgImage, scale: 2).resizable().aspectRatio(contentMode: .fill)
            } else {
                symbol
            }
        case .text, .link:
            symbol
        }
    }

    private var symbol: some View {
        Image(systemName: entry.kind.symbol).font(NotchTextStyle.body.font).foregroundStyle(Tokens.Colors.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Tokens.Colors.cardFill)
    }
}
