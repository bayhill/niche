import AppKit
import NotchCore
import Observation
import QuickLookUI
import os
import SwiftUI

/// A temporary holding area for files: drop them on the notch, drag them out somewhere else later.
/// Stores references only. It never copies, moves, renames or deletes the files themselves.
@MainActor
@Observable
public final class ShelfModule: NotchModule, ShelfAccepting {
    public let id: ModuleID = .shelf
    public let title = "Shelf"
    public let symbol = "tray.full"
    public let placement: PanelPlacement = .page(order: 10)
    /// Any span: the newest few items as rows in a box one cell wide or high, as many as it holds; from 2×2 up the
    /// page, with as many whole cards across as the width holds (the strip scrolls sideways).
    public let homeSizes = HomeSizes(minimum: .small)
    public private(set) var liveActivity: LiveActivity?

    /// Newest first.
    public var items: [ShelfItem] { list.items }
    /// The most items the shelf keeps.
    public var capacity: Int { list.capacity }

    /// The item under the pointer and the one Quick Look shows.
    private(set) var preview = ShelfPreview()

    private var list: ShelfList
    private var thumbnailCache: [String: SendableImage] = [:]

    @ObservationIgnored private let thumbnailer: any ShelfThumbnailing
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let revealInFinder: @MainActor ([URL]) -> Void
    @ObservationIgnored private let copyFiles: @MainActor ([URL]) -> Void
    @ObservationIgnored private let previewer: any ShelfPreviewing
    @ObservationIgnored private let focus: any ShelfFocusReturning
    @ObservationIgnored private let ownWindowOpen: @MainActor () -> Bool
    @ObservationIgnored private let pruneInterval: Duration
    @ObservationIgnored private let confirmationDuration: Duration
    /// Fixture mode: no loading, saving or pruning.
    @ObservationIgnored private let isFixture: Bool
    @ObservationIgnored private var storeURL: URL?
    @ObservationIgnored private var log: Logger?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var pruneTask: Task<Void, Never>?
    @ObservationIgnored private var activityTask: Task<Void, Never>?
    @ObservationIgnored private var recentlyAdded = 0
    @ObservationIgnored private var thumbnailsInFlight: Set<String> = []
    /// The views that take the keyboard for Quick Look and give it back, one per shelf in view (Home's box, the
    /// tab); none in tests.
    @ObservationIgnored let keyAnchors = NSHashTable<ShelfKeyView>.weakObjects()
    /// The one in a window and on screen.
    private var keyAnchor: ShelfKeyView? {
        keyAnchors.allObjects.first { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// - Parameters:
    ///   - thumbnails: makes tile pictures (QuickLook in the app).
    ///   - now: clock for `addedAt` and the confirmation activity.
    ///   - reveal: what Reveal in Finder does, on hover and in an item's menu (selects the file in Finder in the app).
    ///   - copy: what Copy in an item's menu does (puts the files on the general pasteboard in the app).
    ///   - preview: what an item's Quick Look shows it in (Quick Look in the app).
    ///   - focus: gives the keyboard back to the app that had it when Quick Look closes (the frontmost app before it
    ///     opened, in the app).
    ///   - ownWindowOpen: whether Niche shows a window of its own when Quick Look closes, such as Settings; if it
    ///     does, Niche keeps the keyboard and `focus` gives nothing back (`hasOwnWindowOpen` in the app).
    ///   - pruneInterval: how often entries whose file disappeared are dropped while running.
    ///   - confirmationDuration: how long the "+3" confirmation stays beside the notch after a drop.
    ///   - capacity: maximum number of items.
    public init(
        thumbnails: any ShelfThumbnailing = QuickLookThumbnails(),
        now: @escaping @MainActor () -> Date = { Date() },
        reveal: @escaping @MainActor ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
        copy: @escaping @MainActor ([URL]) -> Void = ShelfModule.copyToGeneralPasteboard,
        preview: any ShelfPreviewing = QuickLookPreviewer(),
        focus: any ShelfFocusReturning = PreviousAppFocus(),
        ownWindowOpen: @escaping @MainActor () -> Bool = ShelfModule.hasOwnWindowOpen,
        pruneInterval: Duration = .seconds(60),
        confirmationDuration: Duration = .seconds(2),
        capacity: Int = ShelfList.defaultCapacity
    ) {
        self.thumbnailer = thumbnails
        self.now = now
        self.revealInFinder = reveal
        self.copyFiles = copy
        self.previewer = preview
        self.focus = focus
        self.ownWindowOpen = ownWindowOpen
        self.pruneInterval = pruneInterval
        self.confirmationDuration = confirmationDuration
        self.list = ShelfList(capacity: capacity)
        self.isFixture = false
        preview.closedItself = { [weak self] in self?.quickLookEnded() }
    }

    /// Fixture mode: `items` as given, with prepared thumbnails keyed as `thumbnail(for:)` looks them up. Touches no files.
    init(fixtureItems: [ShelfItem], thumbnails: [String: SendableImage]) {
        self.thumbnailer = NoThumbnails()
        self.now = { Date() }
        self.revealInFinder = { _ in }
        self.copyFiles = { _ in }
        self.previewer = NoPreview()
        self.focus = NoFocusReturn()
        self.ownWindowOpen = { false }
        self.pruneInterval = .seconds(3600)
        self.confirmationDuration = .seconds(2)
        self.list = ShelfList(fixtureItems)
        self.thumbnailCache = thumbnails
        self.isFixture = true
    }

    /// The shelf the app runs: QuickLook thumbnails, persisted under `appSupport`.
    public static func live() -> ShelfModule { ShelfModule() }

    /// The app's: a visible window of Niche's own that can become main, such as Settings. The notch's panel, Quick
    /// Look's and the menu bar item's window never can.
    public static func hasOwnWindowOpen() -> Bool {
        NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
    }

    /// The app's copy: the files on the general pasteboard, as Finder's Copy puts them, so a paste copies them.
    public static func copyToGeneralPasteboard(_ urls: [URL]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    /// Built-in sample items with generated thumbnails. Touches no files.
    public static func sample() -> ShelfModule {
        let (items, thumbnails) = ShelfSamples.make()
        return ShelfModule(fixtureItems: items, thumbnails: thumbnails)
    }

    // MARK: Lifecycle

    public func start(_ context: ModuleContext) async {
        guard !running else { return }
        running = true
        log = context.log
        if !isFixture {
            // The store is ready before the first suspension point: anything added from here on (or before start)
            // is saved together with what was already on disk, so a later start never loses or overwrites items.
            let url = ShelfFiles.storeURL(in: context.directories)
            list.replace(with: list.items + ShelfFiles.load(from: url))
            storeURL = url
            save()
            schedulePruning()
            context.log.notice("started")
            // Then drop entries whose file is gone and follow moved files, off the main actor.
            await prune()
        } else {
            context.log.notice("started")
        }
    }

    /// Flushes the list to disk and stops background work. `start` on the same instance resumes.
    public func stop() {
        save()
        running = false
        pruneTask?.cancel(); pruneTask = nil
        activityTask?.cancel(); activityTask = nil
        // Turned off, from Settings or as the app quits: Quick Look closes, but the keyboard stays where the user
        // went to do that, so the app Quick Look was opened over is not brought back.
        if preview.shown != nil { previewer.close() }
        keyAnchors.allObjects.forEach { $0.releaseKeys() }
        focus.forget()
        preview = ShelfPreview()
        liveActivity = nil
        recentlyAdded = 0
    }

    private func schedulePruning() {
        pruneTask?.cancel()
        let interval = pruneInterval
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.prune()
            }
        }
    }

    // MARK: Shelf operations

    /// `ShelfAccepting`: other modules (Convert) put their outputs here. Non-file URLs are ignored.
    public func add(_ urls: [URL], origin: ShelfOrigin) {
        let fresh = urls.filter(\.isFileURL).map { ShelfFiles.makeItem(for: $0, origin: origin, now: now()) }
        guard !fresh.isEmpty else { return }
        Motion.animate(Motion.morph) { list.add(fresh) }
        listChanged()
    }

    /// Forgets one item. The file is not touched.
    public func remove(_ id: ShelfItem.ID) {
        Motion.animate(Motion.morph) { _ = list.remove(id: id) }
        listChanged()
    }

    /// Forgets every item. No file is touched.
    public func clear() {
        Motion.animate(Motion.morph) { list.removeAll() }
        listChanged()
    }

    public func reveal(_ item: ShelfItem) { revealInFinder([item.url]) }

    /// Puts the file on the pasteboard, as Finder's Copy does.
    public func copy(_ item: ShelfItem) { copyFiles([item.url]) }

    /// Drops entries whose file is gone or in the Trash and follows files that moved.
    public func prune() async {
        guard !isFixture else { return }
        let snapshot = list.items
        let resolved = await Task.detached { ShelfFiles.resolve(snapshot) }.value
        let byID = Dictionary(uniqueKeysWithValues: resolved.map { ($0.id, $0) })
        let checked = Set(snapshot.map(\.id))
        // Items added while resolving were not checked; keep them as they are.
        let merged = list.items.compactMap { checked.contains($0.id) ? byID[$0.id] : $0 }
        guard merged != list.items else { return }
        Motion.animate(Motion.morph) { list.replace(with: merged) }
        listChanged()
    }

    /// After the list changed: thumbnails and a preview of items that went are dropped, and the list is saved.
    private func listChanged() {
        dropUnusedThumbnails()
        if preview.hovered != nil || preview.shown != nil {
            apply(preview.keep(Set(list.items.map(\.id)), visible: previewer.isVisible))
        }
        save()
    }

    private func save() {
        guard !isFixture, let storeURL else { return }
        do { try ShelfFiles.save(list.items, to: storeURL) } catch {
            log?.error("saving shelf failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Quick Look

    /// What Quick Look reads the shown file from and sends its keys to, handed to the panel by `ShelfKeyView`.
    var quickLookSource: (any QLPreviewPanelDataSource & QLPreviewPanelDelegate)? {
        previewer as? any QLPreviewPanelDataSource & QLPreviewPanelDelegate
    }

    /// The pointer entered or left an item's card or row.
    func hover(_ id: ShelfItem.ID, inside: Bool) {
        apply(preview.hover(id, inside: inside, visible: previewer.isVisible))
    }

    /// The shelf went out of view with the pointer still on an item. Quick Look stays up; the anchor leaving its
    /// window closes it if the anchor took the keyboard.
    func endHover() {
        preview.leave()
        keyAnchors.allObjects.forEach { $0.releaseKeys() }
    }

    /// Quick Look from an item's menu: the shelf takes the keyboard, so Space and Esc reach the panel and the shelf,
    /// and opens the panel on the item. While it is up, pointing at another item shows that one. Closing it gives the
    /// keyboard back (`quickLookEnded`).
    public func quickLook(_ item: ShelfItem) {
        // Already up, the panel has the keyboard and only moves to the item.
        if !previewer.isVisible { keyAnchor?.claimKeys() }
        apply(preview.open(item.id, visible: previewer.isVisible))
    }

    /// A click on an item: Quick Look on it, or closed when it already shows that item. A click is a choice to use the
    /// shelf, so like the menu's Quick Look it may take the keyboard, which Space and Esc then need.
    public func clickQuickLook(_ item: ShelfItem) {
        if !previewer.isVisible { keyAnchor?.claimKeys() }
        apply(preview.click(item.id, visible: previewer.isVisible))
    }

    /// Space: opens Quick Look on the item under the pointer, or closes it. `false` when there was nothing to do.
    @discardableResult
    func toggleQuickLook() -> Bool {
        guard let effect = preview.space(visible: previewer.isVisible) else { return false }
        apply(effect)
        return true
    }

    /// Closes Quick Look, whatever the shelf thought it showed: the shelf is going out of view.
    func closeQuickLook() {
        previewer.close()
        quickLookEnded()
    }

    /// Quick Look closed, whichever way: the shelf closed it, or it closed itself (Esc, its close button, Space while
    /// it has the keyboard, a click in another app) or with the shelf. The notch gives up the keyboard, and the app
    /// the user was in gets it back, unless Niche has a window of its own open. Safe to call more than once.
    func quickLookEnded() {
        preview.close()
        keyAnchors.allObjects.forEach { $0.releaseKeys() }
        // Niche is an accessory app, so with none of its windows open, keys typed now would go nowhere: they go back to
        // the app the user was in, as a menu bar extra's do. With one open, such as Settings, Niche keeps them, and
        // that window is not covered by the other app.
        if ownWindowOpen() { focus.forget() } else { focus.giveBack() }
    }

    private func apply(_ effect: ShelfPreview.Effect) {
        switch effect {
        case .show(let id):
            guard let item = list.items.first(where: { $0.id == id }) else { return }
            // Opening it, Quick Look makes Niche the active app; note who to give the keyboard back to.
            if !previewer.isVisible { focus.remember() }
            previewer.show(item.url)
        case .close:
            previewer.close()
            quickLookEnded()
        case .none: break
        }
    }

    // MARK: Thumbnails

    static let thumbnailSide: CGFloat = 96

    private static func cacheKey(_ item: ShelfItem) -> String { "\(item.path)|\(item.size ?? -1)" }

    func thumbnail(for item: ShelfItem) -> SendableImage? { thumbnailCache[Self.cacheKey(item)] }

    func loadThumbnail(for item: ShelfItem) async {
        let key = Self.cacheKey(item)
        guard thumbnailCache[key] == nil, !thumbnailsInFlight.contains(key) else { return }
        thumbnailsInFlight.insert(key)
        defer { thumbnailsInFlight.remove(key) }
        guard let image = await thumbnailer.thumbnail(for: item.url, side: Self.thumbnailSide, scale: 2) else { return }
        guard list.items.contains(where: { Self.cacheKey($0) == key }) else { return }
        Motion.animate(Motion.quick) { thumbnailCache[key] = image }
    }

    private func dropUnusedThumbnails() {
        let live = Set(list.items.map(Self.cacheKey))
        for key in thumbnailCache.keys where !live.contains(key) { thumbnailCache[key] = nil }
    }

    // MARK: Drops

    public func dropAcceptance(for item: DropItem) -> DropAcceptance {
        item.fileURL != nil ? .accept(weight: DropWeight.fallback) : .reject
    }

    public func dropHint(for items: [DropItem]) -> DropHint? {
        let count = items.filter { $0.fileURL != nil }.count
        guard count > 0 else { return nil }
        return DropHint(title: "Add to Shelf", subtitle: count == 1 ? "1 item" : "\(count) items", symbol: "tray.and.arrow.down")
    }

    public func handleDrop(_ payload: DropPayload) async {
        let urls = payload.items.compactMap(\.fileURL)
        guard !urls.isEmpty else { return }
        let before = Set(list.items.map(\.id))
        add(urls, origin: .dropped)
        let added = list.items.filter { !before.contains($0.id) }.count
        if added > 0 { confirmAdded(added) }
    }

    /// A brief "+3" beside the notch. Consecutive drops add up while it is showing.
    private func confirmAdded(_ count: Int) {
        recentlyAdded += count
        let stamp = now()
        let total = recentlyAdded
        liveActivity = LiveActivity(
            id: "shelf.added", module: .shelf, priority: .passive,
            leading: .symbol("tray.and.arrow.down.fill", tint: .accent), trailing: .text("+\(total)"),
            expiresAt: stamp.addingTimeInterval(Self.seconds(confirmationDuration)), updatedAt: stamp,
            accessibilityLabel: total == 1 ? "Added 1 item to the Shelf" : "Added \(total) items to the Shelf"
        )
        activityTask?.cancel()
        let duration = confirmationDuration
        activityTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            self.liveActivity = nil
            self.recentlyAdded = 0
        }
    }

    private static func seconds(_ d: Duration) -> TimeInterval {
        let c = d.components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1e18
    }

    // MARK: UI

    public func panelView() -> AnyView { AnyView(ShelfPanel(module: self)) }
}
