import NotchCore
import SwiftUI

/// How a Home box smaller than two cells lays out the screenshots: columns of rows, the newest first, reading down
/// each column. `nil` for the sizes that get the page.
nonisolated struct ScreenshotsCompactFit: Equatable, Sendable {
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

/// The lines the page and the boxes share.
nonisolated enum ScreenshotsCopy {
    /// The dormant page's first line.
    static let offTitle = "Recent screenshots, ready to drag out, convert or shelve"
    static let offMessage = "macOS may ask for access to the folder they are saved in."
    static let deniedMessage = "Privacy & Security › Files and Folders lists Niche."
    static let emptyMessage = "Screenshots from the last 24 hours collect here."
    /// Beside the header's gear while some previews cannot be read; short enough for a 2×2 box.
    static let previewsCaption = "Allow folder access to show previews"
}

/// What a compact box says instead of screenshots: the page's message in one line, with its first action.
nonisolated struct ScreenshotsCompactNotice: Equatable, Sendable {
    enum Action: Equatable, Sendable { case show, openSettings }

    let symbol: String
    let title: String
    /// The page's line of detail, which a box two cells tall has room for under the title.
    let message: String
    let action: Action?

    /// `nil` while there are screenshots to show.
    init?(status: ScreenshotsModule.Status, isEmpty: Bool, folderAccess: FolderAccess?) {
        switch status {
        case .off: (symbol, title, message, action) = ("camera.viewfinder", "Show recent screenshots", ScreenshotsCopy.offMessage, .show)
        case .watching where isEmpty && folderAccess == .denied:
            (symbol, title, message, action) = ("lock", "Allow folder access", ScreenshotsCopy.deniedMessage, .openSettings)
        case .watching where isEmpty:
            (symbol, title, message, action) = ("camera.viewfinder", "Take a screenshot with ⇧⌘4", ScreenshotsCopy.emptyMessage, nil)
        case .watching: return nil
        }
    }

    var actionTitle: String? {
        switch action {
        case .show: "Show screenshots"
        case .openSettings: "Open Settings"
        case nil: nil
        }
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

/// The newest few screenshots as rows: click reveals in Finder, drag takes the file out. Converting and shelving are
/// on the tab.
struct ScreenshotsCompactCard: View {
    let module: ScreenshotsModule
    let fit: ScreenshotsCompactFit

    var body: some View {
        let shots = module.screenshots
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Screenshots", symbol: "camera.viewfinder") {
                if module.status == .watching, !shots.isEmpty, module.needsAccess {
                    GlassIconButton("gear", label: "Open Privacy & Security to show previews", kind: .plain, size: 20) {
                        module.openPrivacySettings()
                    }
                    .transition(.opacity)
                }
            }
            if let notice = ScreenshotsCompactNotice(status: module.status, isEmpty: shots.isEmpty, folderAccess: module.folderAccess) {
                ScreenshotsNoticeLine(notice: notice, detailed: fit.rows > 1) { action in
                    switch action {
                    case .show: module.enable()
                    case .openSettings: module.openPrivacySettings()
                    }
                }
                .transition(.opacity)
            } else {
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
                    .padding(.horizontal, -6)
                }
                .transition(.opacity)
            }
        }
        .motion(Motion.morph, value: shots.map(\.id))
        .motion(Motion.morph, value: module.status)
        .task { await module.retryUnreadable() }
    }
}

/// The notice: its title over the action's button, which together just fill a one-cell box under the header; or,
/// with no action, the symbol and title in one line. `detailed` (a box two cells tall) adds the page's line of detail.
struct ScreenshotsNoticeLine: View {
    let notice: ScreenshotsCompactNotice
    var detailed = false
    let perform: (ScreenshotsCompactNotice.Action) -> Void

    var body: some View {
        if let action = notice.action, let title = notice.actionTitle {
            VStack(alignment: .leading, spacing: detailed ? Tokens.Spacing.s : 2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                    if detailed {
                        Text(notice.message).font(NotchTextStyle.caption.font).foregroundStyle(Tokens.Colors.textTertiary)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                }
                GlassButton(title, prominence: action == .show ? .accent : .standard) { perform(action) }
                    .lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            EmptyState(symbol: notice.symbol, title: notice.title, message: detailed ? notice.message : nil, compact: !detailed)
        }
    }
}

/// One screenshot: its picture, pixel size, file size and age.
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
        Button { module.reveal(shot) } label: {
            ResultRow(
                title: ScreenshotsCompactFit.title(shot),
                detail: ScreenshotsCompactFit.detail(shot, age: now.timeIntervalSince(shot.createdAt))
            ) {
                picture(result)
            }
        }
        .buttonStyle(RowButtonStyle())
        .fileDragSource([shot.url])  // exactly this row's file
        .task(id: LoadID(path: shot.dedupeKey, modified: shot.modifiedAt)) { await module.loadThumbnail(for: shot) }
        .help(result == .unreadable ? "No access to this folder" : shot.name)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            ["Screenshot", shot.name, result == .unreadable ? "no access to its folder" : nil].compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityHint("Reveals the file in Finder. Drag to take it elsewhere.")
    }

    @ViewBuilder private func picture(_ result: ThumbnailResult?) -> some View {
        if let image = result?.image {
            Image(decorative: image.cgImage, scale: 2).resizable().aspectRatio(contentMode: .fill)
                .frame(width: 26, height: 26).clipped()
                .hero(isHero)
        } else {
            Image(systemName: result == .unreadable ? "lock" : "photo")
                .font(NotchTextStyle.body.font).foregroundStyle(Tokens.Colors.textTertiary)
                .hero(isHero)
        }
    }
}

private extension View {
    @ViewBuilder func hero(_ on: Bool) -> some View {
        if on { notchHero(.screenshots) } else { self }
    }
}
