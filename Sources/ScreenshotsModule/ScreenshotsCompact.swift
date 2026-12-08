import NotchCore
import SwiftUI

/// How a Home box one cell wide or one cell high lays out the screenshots: columns of rows, the newest first, reading down
/// each column. `nil` for the sizes that get the page.
nonisolated struct ScreenshotsCompactFit: Equatable, Sendable {
    /// Rows side by side: one per column of the box.
    let columns: Int
    /// Rows stacked in each column: as many whole ones as the height holds under the header, one in a single row of
    /// Home, three in two, five in three.
    let rows: Int

    /// A row (`ResultRow`) with its hover fill's room above and below (`RowButtonStyle`).
    static let rowHeight: CGFloat = 30 + 2 * 4
    /// The header (`SectionHeader`) and the card's gap under it.
    static let headerPitch: CGFloat = 16 + Tokens.Spacing.xs

    init?(_ size: HomeSize?) {
        switch HomeFit(size) {
        case .small, .strip, .column:
            guard let size else { return nil }
            columns = size.columns
            let room = PanelLayout.boxSize(for: size).height - 2 * Tokens.Spacing.m - Self.headerPitch
            let gap = Tokens.Spacing.s
            rows = max(1, Int(((room + gap) / (Self.rowHeight + gap)).rounded(.down)))
        case .large, .page:
            return nil
        }
    }

    /// The gap between stacked rows: whole rows leave a band under them in a box two cells tall or more, so the band
    /// is shared out between them.
    var rowSpacing: CGFloat { rows > 1 ? Tokens.Spacing.s : 0 }

    /// How many screenshots the box shows; older ones are on the tab.
    var count: Int { columns * rows }

    /// The first `count` of `items`, split into `columns` columns of up to `rows` each.
    func split<Item>(_ items: [Item]) -> [[Item]] {
        let shown = Array(items.prefix(count))
        return stride(from: 0, to: shown.count, by: rows).map { Array(shown[$0..<min($0 + rows, shown.count)]) }
    }

    /// A row's first line: the pixel size, which tells screenshots apart better than their names do.
    static func title(_ shot: Screenshot) -> String { shot.pixelSize?.text ?? "Screenshot" }

    /// A row's second line: the file size, when known, and how long ago it was taken.
    static func detail(_ shot: Screenshot, age: TimeInterval) -> String {
        [shot.bytes.map(Format.bytes), Format.age(seconds: age)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A `StatePrompt`'s words, the same on the tab and in every widget.
nonisolated struct ScreenshotsPrompt: Equatable, Sendable {
    enum Action: Equatable, Sendable { case openSystemSettings }

    let symbol: String
    let title: String
    let message: String?
    let action: Action?

    var actionTitle: String? {
        switch action {
        case .openSystemSettings: "Open System Settings"
        case nil: nil
        }
    }

    /// macOS refused the screenshot folder.
    static let denied = ScreenshotsPrompt(
        symbol: "lock", title: "Allow access", message: "Screenshots appear here once Niche can read their folder.",
        action: .openSystemSettings
    )
    static let empty = ScreenshotsPrompt(
        symbol: "camera.viewfinder", title: "Take a screenshot with ⇧⌘4",
        message: "Screenshots from the last 24 hours collect here.", action: nil
    )
    /// Some screenshots are listed but their pictures cannot be read: one line under the tiles.
    static let previews = ScreenshotsPrompt(
        symbol: "lock", title: "Allow folder access to show previews", message: nil, action: .openSystemSettings
    )
}

/// What the tab and the widgets show.
nonisolated enum ScreenshotsState: Equatable, Sendable {
    /// Turned on in Settings and not started yet: a moment, so nothing is drawn. The tab exists only while on.
    case starting
    case prompt(ScreenshotsPrompt)
    /// The screenshots, with `previews` while some pictures cannot be read.
    case shots(previews: ScreenshotsPrompt?)

    init(status: ScreenshotsModule.Status, isEmpty: Bool, folderAccess: FolderAccess?, needsAccess: Bool) {
        switch status {
        case .off: self = .starting
        case .watching where isEmpty: self = .prompt(folderAccess == .denied ? .denied : .empty)
        case .watching: self = .shots(previews: needsAccess ? .previews : nil)
        }
    }

    @MainActor init(_ module: ScreenshotsModule) {
        self.init(
            status: module.status, isEmpty: module.screenshots.isEmpty, folderAccess: module.folderAccess,
            needsAccess: module.needsAccess
        )
    }
}

extension StatePrompt {
    init(_ prompt: ScreenshotsPrompt, module: ScreenshotsModule, form: Form? = nil) {
        self.init(
            symbol: prompt.symbol, title: prompt.title, message: prompt.message,
            action: prompt.actionTitle.map { title in
                StateAction(title, symbol: "gear") {
                    switch prompt.action {
                    case .openSystemSettings: module.openPrivacySettings()
                    case nil: break
                    }
                }
            },
            form: form
        )
    }
}

/// What Copy Text shows in place of a screenshot's age or details while it reads, and for a moment after.
nonisolated enum ScreenshotsTextNote {
    static func text(_ outcome: ScreenshotsModule.TextOutcome) -> String {
        switch outcome {
        case .reading: "Reading text…"
        case .copied: "Text copied"
        case .noText: "No text found"
        case .unreadable: "Can't read file"
        }
    }
}

/// A screenshot's actions beyond the click (reveal) and the drag: the same menu on a tile and a row.
struct ScreenshotMenu: View {
    let shot: Screenshot
    let module: ScreenshotsModule

    var body: some View {
        Button("Copy Image", systemImage: "doc.on.doc") { module.copy(shot) }
        Button("Copy Text", systemImage: "text.viewfinder") { module.copyText(shot) }
            .disabled(module.textOutcome(for: shot) == .reading)
        if module.canConvert || module.canShelve {
            Divider()
            if module.canConvert {
                Button("Convert to WebP", systemImage: "wand.and.sparkles") { module.convert(shot) }
            }
            if module.canShelve {
                Button("Add to Shelf", systemImage: "tray.and.arrow.down") { module.addToShelf(shot) }
            }
        }
        Divider()
        Button("Reveal in Finder", systemImage: "folder") { module.reveal(shot) }
    }
}

/// The view in a Home box: the compact card in a box of one or two cells, the page anywhere bigger and on its tab.
struct ScreenshotsPanel: View {
    let module: ScreenshotsModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        if let fit = ScreenshotsCompactFit(size) {
            ScreenshotsCompactCard(module: module, fit: fit)
        } else {
            ScreenshotsPage(module: module, scrolls: scrolls)
        }
    }
}

/// The newest few screenshots as rows: click reveals in Finder, drag takes the file out, and the rest is in each
/// row's menu. A row whose picture cannot be read shows a lock; the tab says how to allow it.
struct ScreenshotsCompactCard: View {
    let module: ScreenshotsModule
    let fit: ScreenshotsCompactFit

    var body: some View {
        let shots = module.screenshots
        let state = ScreenshotsState(module)
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Screenshots", symbol: "camera.viewfinder")
            switch state {
            case .starting:
                Color.clear
            case .prompt(let prompt):
                StatePrompt(prompt, module: module)
                    .transition(.opacity)
            case .shots:
                // Ages are kept fresh, as on the tiles.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    HStack(alignment: .top, spacing: Tokens.Spacing.xs) {
                        ForEach(Array(fit.split(shots).enumerated()), id: \.offset) { columnIndex, column in
                            VStack(alignment: .leading, spacing: fit.rowSpacing) {
                                ForEach(Array(column.enumerated()), id: \.element.id) { index, shot in
                                    ScreenshotsCompactRow(
                                        shot: shot, module: module, now: context.date, isHero: columnIndex == 0 && index == 0
                                    )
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
        .motion(Motion.morph, value: shots.map(\.id))
        .motion(Motion.morph, value: state)
        .task {
            await module.recheckAccess()
            await module.retryUnreadable()
        }
    }
}

/// One screenshot: its picture, pixel size, file size and age; Copy Text's progress in place of the sizes and age.
private struct ScreenshotsCompactRow: View {
    let shot: Screenshot
    let module: ScreenshotsModule
    let now: Date
    /// The newest row's picture is where the live activity's thumbnail lands.
    let isHero: Bool

    /// One load per file and modification date, as on the tiles.
    private struct LoadID: Hashable {
        let path: String
        let modified: Date?
    }

    var body: some View {
        let result = module.thumbnail(for: shot)
        let detail = module.textOutcome(for: shot).map(ScreenshotsTextNote.text)
            ?? ScreenshotsCompactFit.detail(shot, age: now.timeIntervalSince(shot.createdAt))
        Button { module.reveal(shot) } label: {
            ResultRow(title: ScreenshotsCompactFit.title(shot), detail: detail) {
                picture(result)
            }
        }
        .buttonStyle(RowButtonStyle())
        .fileDragSource([shot.url])  // exactly this row's file
        .contextMenu { ScreenshotMenu(shot: shot, module: module) }
        .task(id: LoadID(path: shot.dedupeKey, modified: shot.modifiedAt)) { await module.loadThumbnail(for: shot) }
        .help(result == .unreadable ? "No access to this folder" : "Reveal in Finder")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            ["Screenshot", shot.name, result == .unreadable ? "no access to its folder" : nil].compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityHint("Reveals the file in Finder. Drag to take it elsewhere; more in its menu.")
    }

    @ViewBuilder private func picture(_ result: ThumbnailResult?) -> some View {
        if let image = result?.image {
            Image(decorative: image.cgImage, scale: 2).resizable().aspectRatio(contentMode: .fill)
                .frame(width: 26, height: 26).clipped()
                .notchHero(.screenshots, if: isHero)
        } else {
            Image(systemName: result == .unreadable ? "lock" : "photo")
                .font(NotchTextStyle.body.font).foregroundStyle(Tokens.Colors.textTertiary)
                .notchHero(.screenshots, if: isHero)
        }
    }
}
