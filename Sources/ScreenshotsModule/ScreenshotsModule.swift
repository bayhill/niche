import AppKit
import NotchCore
import Observation
import os
import SwiftUI
import UniformTypeIdentifiers

/// What copying a screenshot puts on the pasteboard: the file, so Finder pastes the file, and the picture itself,
/// so Slack, Figma and the like paste the image.
public struct ScreenshotClip: Sendable, Equatable {
    public var fileURL: URL
    /// The pasteboard type the picture's data goes under: the file's own image type ("public.png").
    public var imageType: String
    /// The picture's bytes, read off the main actor before the clip is written; `nil` when the file could not be read.
    public var imageData: Data?

    public init(_ shot: Screenshot, imageData: Data? = nil) {
        fileURL = shot.url
        let type = UTType(filenameExtension: shot.url.pathExtension)
        imageType = type.flatMap { $0.conforms(to: .image) ? $0.identifier : nil } ?? UTType.png.identifier
        self.imageData = imageData
    }
}

/// Recent screenshots, ready to drag out, copy, convert or shelve, or to copy the text in them.
///
/// Off until it is turned on in Settings, the one switch it has: until then it is not started, and no folder and no
/// file is touched. Once started, the folder macOS saves screenshots in is watched; a thumbnail and the size in pixels read a file,
/// and so does Copy Text, on the device and only when chosen. Nothing is persisted, and no screenshot is ever moved,
/// renamed, copied or deleted.
@MainActor
@Observable
public final class ScreenshotsModule: NotchModule {
    /// The switch the tab once had. Settings' own switch replaced it; `CoreSettings.migrateTabSwitch` reads it once.
    public static let enabledKey = SettingsKey<Bool>("screenshots.enabled", default: false)
    /// Show a new screenshot beside the notch for a few seconds.
    public static let showBesideNotchKey = SettingsKey<Bool>("screenshots.showBesideNotch", default: true)
    /// Longer side of a thumbnail, in pixels: a 157 pt tile at 2x, with room to spare.
    nonisolated static let thumbnailPixels = 360
    static let activityID = "screenshots.new"

    public let id: ModuleID = .screenshots
    public let title = "Screenshots"
    public let symbol = "camera.viewfinder"
    public let placement: PanelPlacement = .page(order: 30)
    /// Any span: the newest few screenshots as rows in a box one cell wide or high, as many as it holds; from 2×2 up
    /// the page, with as many whole tiles across as the width holds (the strip scrolls sideways).
    public let homeSizes = HomeSizes(minimum: .small)

    public enum Status: Sendable, Equatable {
        /// Not started (switched off in Settings): no folder and no file access.
        case off
        /// The screenshot folder is being watched.
        case watching
    }

    public private(set) var status: Status = .off
    /// Newest first.
    public var screenshots: [Screenshot] { list.items }
    /// The most screenshots listed.
    public var capacity: Int { list.capacity }
    /// What touching the screenshot folder found as the switch was turned on, or as the panel last opened on an empty
    /// page; `nil` before either.
    public private(set) var folderAccess: FolderAccess?
    /// True when a converter is available (the Convert module is enabled). Looked up at use time.
    public var canConvert: Bool { context?.services.converter != nil }
    /// True when the Shelf is available.
    public var canShelve: Bool { context?.services.shelf != nil }
    /// A listed screenshot could not be read: the page says how to allow access.
    public var needsAccess: Bool {
        list.items.contains { thumbnails[ThumbnailKey($0)] == .unreadable }
    }

    public var liveActivity: LiveActivity? {
        guard let announcement, context?.settings.get(Self.showBesideNotchKey) == true else { return nil }
        let shot = announcement.screenshot
        let image = thumbnails[ThumbnailKey(shot)]?.image
        return LiveActivity(
            id: Self.activityID, module: .screenshots, priority: .passive,
            leading: image.map(ActivityGlyph.image) ?? .symbol(symbol, tint: .accent),
            trailing: .text(Format.age(seconds: announcement.at.timeIntervalSince(shot.createdAt)), tint: .secondary),
            files: [shot.url],
            expiresAt: announcement.at.addingTimeInterval(Self.seconds(activityDuration)),
            updatedAt: announcement.at,
            accessibilityLabel: "New screenshot"
        )
    }

    private var list: ScreenshotList
    private var thumbnails: [ThumbnailKey: ThumbnailResult] = [:]
    private var announcement: Announcement?
    private var context: ModuleContext?
    /// The screenshot just copied, which shows a tick for `copiedDuration`.
    private var copied: String?
    /// Copy Text on one screenshot: under way, then its outcome for `copiedDuration`.
    private var textNote: (key: String, outcome: TextOutcome)?

    @ObservationIgnored let source: any ScreenshotSource
    @ObservationIgnored private let thumbnailer: any ScreenshotThumbnailing
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let revealInFinder: @MainActor ([URL]) -> Void
    @ObservationIgnored private let openPrivacyPane: @MainActor () -> Void
    @ObservationIgnored private let writeClip: @MainActor (ScreenshotClip) -> Void
    @ObservationIgnored private let readImage: @Sendable (URL) async -> Data?
    @ObservationIgnored private let pasteboardChangeCount: @MainActor () -> Int
    @ObservationIgnored private var copyTask: Task<Void, Never>?
    @ObservationIgnored private let textRecognizer: any ScreenshotTextRecognizing
    @ObservationIgnored private let writeString: @MainActor (String) -> Void
    @ObservationIgnored private var textTask: Task<Void, Never>?
    @ObservationIgnored private var rechecking = false
    @ObservationIgnored private let copiedDuration: Duration
    @ObservationIgnored private var copiedTask: Task<Void, Never>?
    @ObservationIgnored private let activityDuration: Duration
    @ObservationIgnored private let pruneInterval: Duration
    @ObservationIgnored private let newWindow: TimeInterval
    /// Fixture mode: sample data, no source, no files.
    @ObservationIgnored private let isFixture: Bool
    @ObservationIgnored private var log: Logger?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var gathered = false
    /// Everything the source reported last, before the list's rules.
    @ObservationIgnored private var latest: [Screenshot] = []
    /// Files seen since watching began, so only screenshots taken from then on are announced.
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var inFlight: Set<ThumbnailKey> = []
    @ObservationIgnored private var accessTask: Task<Void, Never>?
    @ObservationIgnored private var announceTask: Task<Void, Never>?
    @ObservationIgnored private var pruneTask: Task<Void, Never>?

    /// - Parameters:
    ///   - source: finds screenshots (the screenshot folder in the app).
    ///   - thumbnails: makes tile pictures (ImageIO in the app).
    ///   - now: clock for the 24-hour window and the live activity.
    ///   - reveal: selects files in Finder.
    ///   - openPrivacySettings: opens System Settings › Privacy & Security › Files and Folders.
    ///   - copy: puts a screenshot on the pasteboard (the general pasteboard in the app).
    ///   - readImage: reads a screenshot's bytes for Copy, off the main actor: the file may be in iCloud and evicted.
    ///   - pasteboardChangeCount: the pasteboard's change count, so a slow read never overwrites a newer copy.
    ///   - text: reads the text in a screenshot for Copy Text (Vision in the app).
    ///   - copyString: puts that text on the pasteboard (the general pasteboard in the app).
    ///   - copiedDuration: how long a copied screenshot's button shows a tick, and Copy Text its outcome.
    ///   - activityDuration: how long a new screenshot stays beside the notch.
    ///   - pruneInterval: how often screenshots that aged out of the window are dropped while running.
    ///   - newWindow: a file first reported later than this after it was taken (moved or copied in) is listed, not announced.
    ///   - capacity: the most screenshots listed.
    public init(
        source: any ScreenshotSource = FolderScreenshotSource(),
        thumbnails: any ScreenshotThumbnailing = ImageIOThumbnails(),
        now: @escaping @MainActor () -> Date = { Date() },
        reveal: @escaping @MainActor ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
        openPrivacySettings: @escaping @MainActor () -> Void = ScreenshotsModule.openFilesAndFoldersSettings,
        copy: @escaping @MainActor (ScreenshotClip) -> Void = ScreenshotsModule.writeToPasteboard,
        readImage: @escaping @Sendable (URL) async -> Data? = ScreenshotsModule.readImage,
        pasteboardChangeCount: @escaping @MainActor () -> Int = { NSPasteboard.general.changeCount },
        text: any ScreenshotTextRecognizing = VisionTextRecognizer(),
        copyString: @escaping @MainActor (String) -> Void = ScreenshotsModule.writeToPasteboard,
        copiedDuration: Duration = .milliseconds(1500),
        activityDuration: Duration = .seconds(6),
        pruneInterval: Duration = .seconds(60),
        newWindow: TimeInterval = 120,
        capacity: Int = ScreenshotList.defaultCapacity
    ) {
        self.source = source
        self.thumbnailer = thumbnails
        self.now = now
        self.revealInFinder = reveal
        self.openPrivacyPane = openPrivacySettings
        self.writeClip = copy
        self.readImage = readImage
        self.pasteboardChangeCount = pasteboardChangeCount
        self.textRecognizer = text
        self.writeString = copyString
        self.copiedDuration = copiedDuration
        self.activityDuration = activityDuration
        self.pruneInterval = pruneInterval
        self.newWindow = newWindow
        self.list = ScreenshotList(capacity: capacity)
        self.isFixture = false
    }

    /// Fixture mode: `screenshots` as given, already watching, with pictures keyed by path. Touches no files.
    init(fixture screenshots: [Screenshot], thumbnails: [String: SendableImage], now: Date) {
        source = NoScreenshotSource()
        thumbnailer = PreparedThumbnails(images: thumbnails)
        self.now = { Date() }
        revealInFinder = { _ in }
        openPrivacyPane = {}
        writeClip = { _ in }
        readImage = { _ in nil }
        pasteboardChangeCount = { 0 }
        textRecognizer = NoTextRecognizer()
        writeString = { _ in }
        copiedDuration = .milliseconds(1500)
        activityDuration = .seconds(6)
        pruneInterval = .seconds(3600)
        newWindow = 120
        list = ScreenshotList(screenshots, now: now)
        isFixture = true
        var prepared: [ThumbnailKey: ThumbnailResult] = [:]
        for shot in screenshots {
            if let image = thumbnails[shot.url.path] { prepared[ThumbnailKey(shot)] = .image(image) }
        }
        self.thumbnails = prepared
        latest = screenshots
        status = .watching
    }

    /// The module the app runs: the screenshot folder, ImageIO and Vision. Dormant until turned on in Settings.
    public static func live() -> ScreenshotsModule { ScreenshotsModule() }

    /// Invented screenshots with generated pictures, already showing. Touches no files and no folder.
    public static func sample() -> ScreenshotsModule {
        let now = Date()
        let (screenshots, thumbnails) = ScreenshotSamples.make(now: now)
        return ScreenshotsModule(fixture: screenshots, thumbnails: thumbnails, now: now)
    }

    public static func openFilesAndFoldersSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Lifecycle

    public func start(_ context: ModuleContext) async {
        guard !running else { return }
        running = true
        self.context = context
        log = context.log
        if !isFixture {
            // Being started is the consent: the module runs only while it is turned on in Settings. `mayPrompt` means
            // that switch was just turned on, so macOS may ask for the folder now; at launch, reading it asks again
            // only if macOS has forgotten the answer (an ad-hoc rebuild is a new app to it).
            beginWatching(requestingAccess: context.mayPrompt)
            schedulePruning()
        }
        context.log.notice("started")
    }

    /// Stops watching and every task. `start` on the same instance picks up again from the settings.
    public func stop() {
        running = false
        pruneTask?.cancel(); pruneTask = nil
        copyTask?.cancel(); copyTask = nil
        stopWatching()
    }

    // MARK: User actions

    /// Reads the folder once more while the page is empty and its access was refused or not yet known, as the panel
    /// opens: access may have been allowed in System Settings since. Never asks macOS anything it has not been
    /// asked: macOS does not ask again once refused, and at launch the first scan has already read the folder. When
    /// access has come, the folder is read again in place; the page keeps its state meanwhile.
    public func recheckAccess() async {
        guard !isFixture, running, status == .watching, list.isEmpty, folderAccess != .granted,
              accessTask == nil, !rechecking
        else { return }
        rechecking = true
        defer { rechecking = false }
        let access = await source.requestFolderAccess()
        guard running, status == .watching, list.isEmpty, access != folderAccess else { return }
        Motion.animate(Motion.quick) { folderAccess = access }
        guard access == .granted else { return }
        log?.notice("folder access allowed")
        source.stop()
        gathered = false
        startSource()
    }

    public func reveal(_ shot: Screenshot) { revealInFinder([shot.url]) }

    /// Puts the screenshot on the pasteboard, as its file and its picture, and shows a tick on its button for a moment.
    /// The file is read off the main actor first, and the pasteboard is written once, when it has been read: unless
    /// something else was copied meanwhile, or another screenshot was copied after this one.
    public func copy(_ shot: Screenshot) {
        let count = pasteboardChangeCount()
        let readImage = self.readImage
        copyTask?.cancel()
        copyTask = Task { [weak self] in
            let data = await readImage(shot.url)
            guard !Task.isCancelled, let self, self.pasteboardChangeCount() == count else { return }
            self.writeClip(ScreenshotClip(shot, imageData: data))
        }
        copied = shot.dedupeKey
        copiedTask?.cancel()
        let duration = copiedDuration
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.copied = nil
        }
    }

    /// Whether `shot` was copied a moment ago. Observed.
    public func isCopied(_ shot: Screenshot) -> Bool { copied == shot.dedupeKey }

    /// How Copy Text on a screenshot is going.
    public enum TextOutcome: Sendable, Equatable {
        case reading
        /// The text is on the pasteboard.
        case copied
        /// The picture holds no text; the pasteboard is left as it was.
        case noText
        /// The file could not be read.
        case unreadable
    }

    /// Reads the text in `shot` on the device, off the main actor, and puts it on the pasteboard as plain text.
    /// Only on the user's choice. Choosing it again while it reads changes nothing; choosing another screenshot
    /// drops the first. A result that arrives after the module stopped is dropped. The text is never logged.
    public func copyText(_ shot: Screenshot) {
        guard status == .watching else { return }
        let key = shot.dedupeKey
        if let textNote, textNote.key == key, textNote.outcome == .reading { return }
        textTask?.cancel()
        textNote = (key, .reading)
        let recognizer = textRecognizer, url = shot.url, duration = copiedDuration
        textTask = Task { [weak self] in
            let result = await recognizer.text(in: url)
            guard !Task.isCancelled, let self, self.status == .watching else { return }
            let outcome: TextOutcome
            switch result {
            case .text(let text):
                self.writeString(text)
                outcome = .copied
            case .noText: outcome = .noText
            case .unreadable: outcome = .unreadable
            }
            self.log?.info("copy text: \(String(describing: outcome), privacy: .public)")
            Motion.animate(Motion.quick) { self.textNote = (key, outcome) }
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            Motion.animate(Motion.quick) { self.textNote = nil }
        }
    }

    /// Copy Text's progress or outcome on `shot`, while it shows. Observed.
    public func textOutcome(for shot: Screenshot) -> TextOutcome? {
        textNote.flatMap { $0.key == shot.dedupeKey ? $0.outcome : nil }
    }

    /// Copy Text's copy: the general pasteboard gets the text alone.
    public static func writeToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// The app's copy: the general pasteboard gets one item holding the file's URL and, when the file could be read,
    /// its bytes under its image type.
    public static func writeToPasteboard(_ clip: ScreenshotClip) {
        let item = NSPasteboardItem()
        item.setString(clip.fileURL.absoluteString, forType: .fileURL)
        if let data = clip.imageData {
            item.setData(data, forType: NSPasteboard.PasteboardType(clip.imageType))
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// The file's bytes, read on a background thread; `nil` when it cannot be read.
    ///
    /// A stored closure, not a `static func`, to work around a compiler bug, not a rule of ours. With `readImage` as a
    /// static async function, passed by name as the init's default argument, the test process aborts with "freed
    /// pointer was not the last allocation" (signal 6) in `aSecondCopyMovesTheTick`, where the second copy cancels the
    /// first's task while it awaits the reader; checked with Swift 6.2.3. The message is the concurrency runtime's task
    /// allocator, which is freed last-in first-out, finding a free out of order: code the compiler generated is wrong,
    /// not ours. A stored closure as the default works. `RealClock` works around a related miscompile, where the
    /// default is a closure literal. Once a compiler fixes these, the static function is fine again.
    public static let readImage: @Sendable (URL) async -> Data? = { url in
        await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
    }

    /// The WebP lands next to the screenshot (the converter's rule for files).
    public func convert(_ shot: Screenshot) {
        context?.services.converter?.convert([.file(shot.url)])
    }

    /// Puts a reference on the shelf. `.dropped` is the origin for a file the user put there by hand.
    public func addToShelf(_ shot: Screenshot) {
        context?.services.shelf?.add([shot.url], origin: .dropped)
    }

    public func openPrivacySettings() { openPrivacyPane() }

    /// Reads the tiles that could not be read once more (access may have been allowed since). Each keeps its
    /// lock until a read succeeds, so the page does not flicker.
    public func retryUnreadable() async {
        for shot in list.items where thumbnails[ThumbnailKey(shot)] == .unreadable {
            await loadThumbnail(for: shot, retrying: true)
        }
    }

    // MARK: Watching

    private func beginWatching(requestingAccess: Bool) {
        guard !isFixture else { status = .watching; return }
        guard status != .watching else { return }
        Motion.animate(Motion.morph) { status = .watching }
        gathered = false
        guard requestingAccess else { startSource(); return }
        accessTask?.cancel()
        accessTask = Task { [weak self] in
            guard let self else { return }
            // Touch the folder first, so the page can say so when macOS refuses it; `recheckAccess` touches it again.
            let access = await self.source.requestFolderAccess()
            guard !Task.isCancelled, self.status == .watching else { return }
            self.folderAccess = access
            self.startSource()
            self.accessTask = nil
        }
    }

    private func startSource() {
        source.start { [weak self] batch in self?.receive(batch) }
    }

    private func stopWatching() {
        accessTask?.cancel(); accessTask = nil
        announceTask?.cancel(); announceTask = nil
        textTask?.cancel(); textTask = nil
        textNote = nil
        source.stop()
        guard !isFixture else { announcement = nil; return }
        Motion.animate(Motion.morph) {
            status = .off
            list.removeAll()
        }
        announcement = nil
        thumbnails.removeAll()
        latest = []
        seen = []
        gathered = false
        folderAccess = nil
    }

    private func receive(_ batch: ScreenshotBatch) {
        guard status == .watching, !isFixture else { return }
        let known = seen
        for shot in batch.screenshots { seen.insert(shot.dedupeKey) }
        latest = batch.screenshots
        rebuild()
        if batch.isInitial {
            gathered = true
            log?.notice("watching; \(batch.screenshots.count, privacy: .public) recent")
            return
        }
        // What was there when watching began is listed, never announced.
        guard gathered else { return }
        let stamp = now()
        let fresh = list.items.filter { !known.contains($0.dedupeKey) && stamp.timeIntervalSince($0.createdAt) <= newWindow }
        if let newest = fresh.first {
            log?.info("new screenshot \(newest.name, privacy: .private)")
            announce(newest)
        }
    }

    /// Applies the list's rules to the latest results, leaving out files found to be gone.
    private func rebuild() {
        let current = latest.filter { thumbnails[ThumbnailKey($0)] != .missing }
        var next = list
        next.replace(with: current, now: now())
        if next != list { Motion.animate(Motion.morph) { list = next } }
        dropUnusedThumbnails()
    }

    private func schedulePruning() {
        pruneTask?.cancel()
        let interval = pruneInterval
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                if self.status == .watching { self.rebuild() }
            }
        }
    }

    // MARK: Live activity

    private struct Announcement: Equatable {
        let screenshot: Screenshot
        let at: Date
    }

    private func announce(_ shot: Screenshot) {
        announceTask?.cancel()
        let duration = activityDuration
        announceTask = Task { [weak self] in
            // The picture first, so the wing opens with the thumbnail rather than swapping a symbol for it.
            await self?.loadThumbnail(for: shot)
            guard let self, !Task.isCancelled, self.status == .watching,
                  self.thumbnails[ThumbnailKey(shot)] != .missing
            else { return }
            self.announcement = Announcement(screenshot: shot, at: self.now())
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self.announcement = nil
            self.dropUnusedThumbnails()
        }
    }

    // MARK: Thumbnails

    struct ThumbnailKey: Hashable {
        let path: String
        let modified: Date?
        init(_ shot: Screenshot) { path = shot.dedupeKey; modified = shot.modifiedAt }
    }

    func thumbnail(for shot: Screenshot) -> ThumbnailResult? { thumbnails[ThumbnailKey(shot)] }

    /// Reads the file for its picture, off the main actor, once per file and modification date.
    /// With Copy Text, the only places the module opens a screenshot; never before it is turned on.
    /// - Parameter retrying: read again a file that could not be read before; the old result stays until this one is better.
    func loadThumbnail(for shot: Screenshot, retrying: Bool = false) async {
        guard status == .watching else { return }
        let key = ThumbnailKey(shot)
        let wanted = thumbnails[key] == nil || (retrying && thumbnails[key] == .unreadable)
        guard wanted, !inFlight.contains(key) else { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        let result = await thumbnailer.thumbnail(for: shot.url, maxPixelSize: Self.thumbnailPixels)
        guard status == .watching, latest.contains(where: { ThumbnailKey($0) == key }), thumbnails[key] != result else { return }
        Motion.animate(Motion.quick) { thumbnails[key] = result }
        switch result {
        case .missing:
            log?.info("screenshot gone \(shot.name, privacy: .private)")
            rebuild()
        case .unreadable:
            log?.info("screenshot unreadable \(shot.name, privacy: .private)")
        case .image:
            break
        }
    }

    /// Keeps pictures for listed screenshots and the one beside the notch, and the "gone" marks the source still reports.
    private func dropUnusedThumbnails() {
        var keep = Set(list.items.map(ThumbnailKey.init))
        if let announcement { keep.insert(ThumbnailKey(announcement.screenshot)) }
        let reported = Set(latest.map(ThumbnailKey.init))
        for (key, value) in thumbnails where !keep.contains(key) && !(value == .missing && reported.contains(key)) {
            thumbnails[key] = nil
        }
    }

    private static func seconds(_ d: Duration) -> TimeInterval {
        let c = d.components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1e18
    }

    // MARK: UI

    public func panelView() -> AnyView { AnyView(ScreenshotsPanel(module: self)) }

    public func settingsView() -> AnyView? {
        guard let settings = context?.settings else { return nil }
        return AnyView(ScreenshotsSettings(module: self, settings: settings))
    }
}
