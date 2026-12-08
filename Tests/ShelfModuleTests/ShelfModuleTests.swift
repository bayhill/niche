import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import ShelfModule

@MainActor
private final class Revealed { var urls: [[URL]] = [] }

/// Stands in for Niche's own windows: whether one, such as Settings, is open.
@MainActor
private final class OwnWindow { var isOpen = false }

/// Stands in for Quick Look: records what it was asked to show.
@MainActor
private final class FakePreview: ShelfPreviewing {
    var isVisible = false
    var shown: [URL] = []
    var closedItself: (@MainActor () -> Void)?
    func show(_ url: URL) { shown.append(url); isVisible = true }
    func close() { isVisible = false }
    /// Esc, the panel's close button, Space in the panel or a click in another app.
    func closeByItself() {
        isVisible = false
        closedItself?()
    }
}

/// Stands in for giving the keyboard back: counts the calls, and activates no app.
@MainActor
private final class FakeFocus: ShelfFocusReturning {
    var remembered = 0
    var givenBack = 0
    var forgotten = 0
    func remember() { remembered += 1 }
    func giveBack() { givenBack += 1 }
    func forget() { forgotten += 1 }
}

@MainActor
private func makeShelf(
    capacity: Int = ShelfList.defaultCapacity, revealed: Revealed = Revealed(), copied: Revealed = Revealed(),
    preview: FakePreview = FakePreview(), focus: FakeFocus = FakeFocus(), ownWindowOpen: @escaping @MainActor () -> Bool = { false }
) -> ShelfModule {
    ShelfModule(
        thumbnails: NoThumbnails(), reveal: { revealed.urls.append($0) }, copy: { copied.urls.append($0) }, preview: preview,
        focus: focus, ownWindowOpen: ownWindowOpen, pruneInterval: .seconds(3600), confirmationDuration: .milliseconds(100), capacity: capacity
    )
}

/// Writes `count` small files under the environment's home folder and returns their URLs.
@MainActor
private func files(_ env: TestEnvironment, _ names: [String]) throws -> [URL] {
    try names.map { name in
        let url = env.directories.home.appending(path: name)
        try Data("contents of \(name)".utf8).write(to: url)
        return url
    }
}

@MainActor @Suite struct ShelfListTests {
    private func item(_ path: String) -> ShelfItem { ShelfItem(path: path, origin: .dropped, addedAt: .now) }

    @Test func addPutsNewestFirstInGivenOrder() {
        var list = ShelfList()
        list.add([item("/tmp/a"), item("/tmp/b")])
        list.add([item("/tmp/c")])
        #expect(list.items.map(\.path) == ["/tmp/c", "/tmp/a", "/tmp/b"])
    }

    @Test func readdingMovesToFrontWithoutDuplicates() {
        var list = ShelfList()
        list.add([item("/tmp/a"), item("/tmp/b"), item("/tmp/c")])
        list.add([item("/tmp/./b")])
        #expect(list.items.map(\.path) == ["/tmp/./b", "/tmp/a", "/tmp/c"])
        #expect(list.items.count == 3)
    }

    @Test func capDropsOldest() {
        var list = ShelfList()
        list.add((0..<60).map { item("/tmp/f\($0)") })
        #expect(list.items.count == 50)
        #expect(list.items.first?.path == "/tmp/f0")
        #expect(list.items.last?.path == "/tmp/f49")
        list.add([item("/tmp/new")])
        #expect(list.items.count == 50)
        #expect(list.items.first?.path == "/tmp/new")
        #expect(list.items.last?.path == "/tmp/f48")
    }
}

@MainActor @Suite struct ShelfModuleTests {
    @Test func basics() {
        let shelf = makeShelf()
        #expect(shelf.id == .shelf)
        #expect(shelf.placement == .page(order: 10))
        #expect(shelf.liveActivity == nil)
        #expect(shelf.items.isEmpty)
    }

    @Test func addDeduplicatesByResolvedPathAndOrders() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        await shelf.start(env.context(for: .shelf))
        let urls = try files(env, ["a.txt", "b.pdf", "c.zip"])
        shelf.add(urls, origin: .dropped)
        #expect(shelf.items.map(\.name) == ["a.txt", "b.pdf", "c.zip"])

        // A symlink to b resolves to the same file: it moves b to the front instead of adding a second entry.
        let link = env.directories.home.appending(path: "link-to-b")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: urls[1])
        shelf.add([link], origin: .converted)
        #expect(shelf.items.count == 3)
        #expect(shelf.items.first?.origin == .converted)
        #expect(shelf.items.map(\.dedupeKey) == [urls[1], urls[0], urls[2]].map(ShelfItem.dedupeKey(for:)))
        #expect(shelf.items.first?.size == Int64("contents of b.pdf".utf8.count))
        shelf.stop()
    }

    @Test func capAtFiftyNewestFirst() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        await shelf.start(env.context(for: .shelf))
        let urls = try files(env, (0..<55).map { "file-\($0).txt" })
        for url in urls { shelf.add([url], origin: .dropped) }
        #expect(shelf.items.count == 50)
        #expect(shelf.items.first?.name == "file-54.txt")
        #expect(shelf.items.last?.name == "file-5.txt")
        shelf.stop()
    }

    @Test func persistenceRoundTrip() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let urls = try files(env, ["one.png", "two.mov"])

        let first = makeShelf()
        await first.start(env.context(for: .shelf))
        first.add([urls[1]], origin: .dropped)
        first.add([urls[0]], origin: .converted)
        let saved = first.items
        first.stop()
        #expect(FileManager.default.fileExists(atPath: ShelfFiles.storeURL(in: env.directories).path))

        let second = makeShelf()
        await second.start(env.context(for: .shelf))
        #expect(second.items == saved)
        #expect(second.items.map(\.origin) == [.converted, .dropped])
        second.stop()
    }

    @Test func storeHoldsReferencesNotContents() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        await shelf.start(env.context(for: .shelf))
        shelf.add(try files(env, ["secret.txt"]), origin: .dropped)
        let json = try String(contentsOf: ShelfFiles.storeURL(in: env.directories), encoding: .utf8)
        #expect(json.contains("secret.txt"))
        #expect(!json.contains("contents of secret.txt"))
        shelf.stop()
    }

    @Test func deletedFilesArePrunedAtLoad() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let urls = try files(env, ["keep.txt", "gone.txt"])
        let first = makeShelf()
        await first.start(env.context(for: .shelf))
        first.add(urls, origin: .dropped)
        first.stop()

        try FileManager.default.removeItem(at: urls[1])
        let second = makeShelf()
        await second.start(env.context(for: .shelf))
        #expect(second.items.map(\.name) == ["keep.txt"])
        second.stop()
    }

    @Test func deletedFilesArePrunedWhileRunning() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        await shelf.start(env.context(for: .shelf))
        let urls = try files(env, ["a.txt", "b.txt", "c.txt"])
        shelf.add(urls, origin: .dropped)
        try FileManager.default.removeItem(at: urls[0])
        await shelf.prune()
        #expect(shelf.items.map(\.name) == ["b.txt", "c.txt"])
        // The pruned list was saved too.
        #expect(ShelfFiles.load(from: ShelfFiles.storeURL(in: env.directories)).map(\.name) == ["b.txt", "c.txt"])
        shelf.stop()
    }

    @Test func movedFileIsFollowed() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        await shelf.start(env.context(for: .shelf))
        let url = try files(env, ["draft.txt"])[0]
        shelf.add([url], origin: .dropped)
        let moved = env.directories.home.appending(path: "final.txt")
        try FileManager.default.moveItem(at: url, to: moved)
        await shelf.prune()
        #expect(shelf.items.map(\.name) == ["final.txt"])
        shelf.stop()
    }

    @Test func filesInTrashArePruned() {
        let item = ShelfItem(path: "/Users/someone/.Trash/old.txt", origin: .dropped, addedAt: .now)
        #expect(ShelfFiles.isInTrash(item.path))
        #expect(ShelfFiles.resolve([item]).isEmpty)
    }

    @Test func removeAndClearNeverTouchTheFile() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        await shelf.start(env.context(for: .shelf))
        let urls = try files(env, ["a.txt", "b.txt"])
        let before = try urls.map { try Data(contentsOf: $0) }
        shelf.add(urls, origin: .dropped)

        shelf.remove(shelf.items[0].id)
        #expect(shelf.items.map(\.name) == ["b.txt"])
        shelf.clear()
        #expect(shelf.items.isEmpty)

        #expect(try urls.map { try Data(contentsOf: $0) } == before)
        let listing = try FileManager.default.contentsOfDirectory(atPath: env.directories.home.path).sorted()
        #expect(listing == ["a.txt", "b.txt"])
        shelf.stop()
    }

    @Test func dropAcceptanceAndHint() {
        let shelf = makeShelf()
        let png = DropItem.file(URL(fileURLWithPath: "/tmp/x.png"))
        let pdf = DropItem.file(URL(fileURLWithPath: "/tmp/x.pdf"))
        #expect(shelf.dropAcceptance(for: png) == .accept(weight: DropWeight.fallback))
        #expect(shelf.dropAcceptance(for: pdf) == .accept(weight: DropWeight.fallback))
        #expect(shelf.dropAcceptance(for: .text("hi")) == .reject)
        #expect(shelf.dropAcceptance(for: .imageData(Data(), suggestedName: nil)) == .reject)

        #expect(shelf.dropHint(for: [pdf]) == DropHint(title: "Add to Shelf", subtitle: "1 item", symbol: "tray.and.arrow.down"))
        #expect(shelf.dropHint(for: [pdf, png, .text("x")])?.subtitle == "2 items")
        #expect(shelf.dropHint(for: [.text("x")]) == nil)
    }

    @Test func convertOutbidsShelfForImagesUnlessOptionHeld() {
        let shelf = makeShelf()
        let convert = FakeModule(.convert)
        convert.acceptance = { $0.isImage ? .accept(weight: DropWeight.preferred) : .reject }
        let png = DropItem.file(URL(fileURLWithPath: "/tmp/x.png"))
        let pdf = DropItem.file(URL(fileURLWithPath: "/tmp/x.pdf"))
        let routes = DropRouter.route(DropPayload(items: [png, pdf]), among: [convert, shelf])
        #expect(routes.map(\.module) == [.convert, .shelf])
        #expect(routes[1].payload.items == [pdf])
        let forced = DropRouter.route(DropPayload(items: [png, pdf], optionKey: true), among: [convert, shelf])
        #expect(forced.map(\.module) == [.shelf])
        #expect(forced[0].payload.items == [png, pdf])
    }

    @Test func directDropShowsBriefConfirmation() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        await shelf.start(env.context(for: .shelf))
        let urls = try files(env, ["a.txt", "b.txt", "c.txt"])

        // Adds from other modules (Convert) stay silent.
        shelf.add([urls[0]], origin: .converted)
        #expect(shelf.liveActivity == nil)

        await shelf.handleDrop(DropPayload(items: urls.map(DropItem.file)))
        #expect(shelf.items.map(\.name) == ["a.txt", "b.txt", "c.txt"])
        #expect(shelf.items.allSatisfy { $0.origin == .dropped })
        let activity = try #require(shelf.liveActivity)
        #expect(activity.priority == .passive)
        #expect(activity.trailing == .text("+3"))  // counts what was dropped, including a re-add
        #expect(activity.expiresAt != nil)

        // Clears itself shortly after (generous deadline: parallel tests share the main actor).
        for _ in 0..<40 where shelf.liveActivity != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shelf.liveActivity == nil)
        shelf.stop()
    }

    @Test func stopFlushesTheList() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        await shelf.start(env.context(for: .shelf))
        shelf.add(try files(env, ["a.txt", "b.txt"]), origin: .dropped)
        let store = ShelfFiles.storeURL(in: env.directories)
        try FileManager.default.removeItem(at: store)
        shelf.stop()
        #expect(ShelfFiles.load(from: store).map(\.name) == ["a.txt", "b.txt"])
    }

    @Test func startAfterStopOnTheSameInstance() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        let urls = try files(env, ["a.txt", "b.txt"])
        await shelf.start(env.context(for: .shelf))
        shelf.add([urls[0]], origin: .dropped)
        shelf.stop()
        await shelf.start(env.context(for: .shelf))
        #expect(shelf.items.map(\.name) == ["a.txt"])
        await shelf.handleDrop(DropPayload(items: [.file(urls[1])]))
        #expect(shelf.items.map(\.name) == ["b.txt", "a.txt"])
        #expect(shelf.liveActivity != nil)
        #expect(ShelfFiles.load(from: ShelfFiles.storeURL(in: env.directories)).map(\.name) == ["b.txt", "a.txt"])
        shelf.stop()
    }

    @Test func enabledLaterKeepsSavedItemsAndEverythingAdded() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let urls = try files(env, ["old.txt", "early.txt", "during.txt"])
        let store = ShelfFiles.storeURL(in: env.directories)
        let previous = makeShelf()
        await previous.start(env.context(for: .shelf))
        previous.add([urls[0]], origin: .dropped)
        previous.stop()

        // A shelf switched on long after launch: something (Convert) adds before its first start...
        let shelf = makeShelf()
        shelf.add([urls[1]], origin: .converted)
        #expect(ShelfFiles.load(from: store).map(\.name) == ["old.txt"])  // not written over before the store is loaded
        // ...and a drop lands while start is still checking files in the background.
        let starting = Task { await shelf.start(env.context(for: .shelf)) }
        for _ in 0..<1000 where shelf.items.count < 2 { await Task.yield() }
        await shelf.handleDrop(DropPayload(items: [.file(urls[2])]))
        #expect(ShelfFiles.load(from: store).map(\.name) == ["during.txt", "early.txt", "old.txt"])
        await starting.value
        #expect(shelf.items.map(\.name) == ["during.txt", "early.txt", "old.txt"])
        #expect(ShelfFiles.load(from: store).map(\.name) == ["during.txt", "early.txt", "old.txt"])
        shelf.stop()
    }

    @Test func kindLabels() {
        func kind(_ name: String, size: Int64? = 1, origin: ShelfOrigin = .dropped) -> String {
            ShelfItemKind.of(ShelfItem(path: "/tmp/\(name)", origin: origin, addedAt: .now, size: size)).label
        }
        #expect(kind("a.webp", origin: .converted) == "Converted")
        #expect(ShelfItemKind.of(ShelfItem(path: "/tmp/a.webp", origin: .converted, addedAt: .now, size: 1)).symbol == "sparkles")
        #expect(kind("a.png") == "Image")
        #expect(kind("a.png", origin: .clipboard) == "Image")
        #expect(kind("a.mov") == "Movie")
        #expect(kind("a.pdf") == "PDF")
        #expect(kind("a.zip") == "Archive")
        #expect(kind("a.json") == "Code")
        #expect(kind("a.txt") == "Text")
        #expect(kind("Assets", size: nil) == "Folder")
        #expect(kind("a.unknownext") == "Document")
        #expect(ShelfItemKind.of(ShelfItem(path: "/tmp/a.png", origin: .dropped, addedAt: .now, size: 1)).fillsPreview)
        #expect(!ShelfItemKind.of(ShelfItem(path: "/tmp/a.pdf", origin: .dropped, addedAt: .now, size: 1)).fillsPreview)
    }

    @Test func capacityAndSampleVariety() {
        #expect(makeShelf().capacity == 50)
        #expect(makeShelf(capacity: 5).capacity == 5)
        let labels = Set(ShelfModule.sample().items.map { ShelfItemKind.of($0).label })
        #expect(labels.isSuperset(of: ["Converted", "PDF", "Image", "Folder", "Code", "Movie"]))
    }

    @Test func revealShowsTheFileInFinder() {
        let revealed = Revealed()
        let shelf = makeShelf(revealed: revealed)
        let item = ShelfItem(path: "/tmp/r.txt", origin: .dropped, addedAt: .now)
        shelf.reveal(item)
        #expect(revealed.urls == [[URL(fileURLWithPath: "/tmp/r.txt")]])
    }

    @Test func copyPutsTheFileOnThePasteboard() {
        let copied = Revealed()
        let shelf = makeShelf(copied: copied)
        shelf.copy(ShelfItem(path: "/tmp/c.txt", origin: .dropped, addedAt: .now))
        #expect(copied.urls == [[URL(fileURLWithPath: "/tmp/c.txt")]])
    }

    /// Space opens the item under the pointer; the preview follows the pointer, and closes when its item goes.
    @Test func quickLookFollowsThePointerAndTheList() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let preview = FakePreview()
        let shelf = makeShelf(preview: preview)
        await shelf.start(env.context(for: .shelf))
        let urls = try files(env, ["a.txt", "b.txt", "c.txt"])
        shelf.add(urls, origin: .dropped)
        let (a, b, c) = (shelf.items[0], shelf.items[1], shelf.items[2])

        #expect(!shelf.toggleQuickLook())
        shelf.hover(a.id, inside: true)
        #expect(shelf.toggleQuickLook())
        shelf.hover(a.id, inside: false)
        shelf.hover(b.id, inside: true)
        #expect(preview.shown == [a.url, b.url])
        shelf.remove(c.id)
        #expect(preview.isVisible)
        shelf.remove(b.id)
        #expect(!preview.isVisible && shelf.preview.hovered == nil)
        shelf.stop()
    }

    /// Hovering opens nothing; Quick Look from an item's menu does, and then follows the pointer.
    @Test func quickLookOpensFromTheMenuNotOnHover() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let preview = FakePreview()
        let shelf = makeShelf(preview: preview)
        await shelf.start(env.context(for: .shelf))
        shelf.add(try files(env, ["a.txt", "b.txt"]), origin: .dropped)
        let (a, b) = (shelf.items[0], shelf.items[1])

        shelf.hover(a.id, inside: true)
        #expect(preview.shown.isEmpty && !preview.isVisible)
        shelf.quickLook(a)
        #expect(preview.shown == [a.url] && preview.isVisible)
        shelf.quickLook(a)
        #expect(preview.shown == [a.url], "choosing the shown item again changes nothing")
        shelf.hover(a.id, inside: false)
        shelf.hover(b.id, inside: true)
        #expect(preview.shown == [a.url, b.url])
        #expect(shelf.toggleQuickLook() && !preview.isVisible, "Space closes it")
        shelf.stop()
    }

    /// With a mouse, the pointer reaches an item before its click: the click keeps the preview there.
    @Test func aClickAfterThePreviewFollowedThePointerKeepsItOpen() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let preview = FakePreview()
        let shelf = makeShelf(preview: preview)
        await shelf.start(env.context(for: .shelf))
        shelf.add(try files(env, ["a.txt", "b.txt"]), origin: .dropped)
        let (a, b) = (shelf.items[0], shelf.items[1])

        shelf.hover(a.id, inside: true)
        shelf.clickQuickLook(a)
        shelf.hover(a.id, inside: false)
        shelf.hover(b.id, inside: true)
        shelf.clickQuickLook(b)
        #expect(preview.shown == [a.url, b.url] && preview.isVisible)
        shelf.clickQuickLook(b)
        #expect(!preview.isVisible, "a second click closes it")
        shelf.stop()
    }

    /// However Quick Look closes, the app that had the keyboard before it opened gets it back while Niche has no window
    /// of its own open; moving the panel to another item is not opening it.
    @Test func everyWayQuickLookClosesGivesTheKeyboardBack() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let (preview, focus) = (FakePreview(), FakeFocus())
        let shelf = makeShelf(preview: preview, focus: focus)
        await shelf.start(env.context(for: .shelf))
        shelf.add(try files(env, ["a.txt", "b.txt", "c.txt"]), origin: .dropped)
        let (a, b, c) = (shelf.items[0], shelf.items[1], shelf.items[2])

        // A second click on the item.
        shelf.clickQuickLook(a)
        shelf.clickQuickLook(b)
        #expect(focus.remembered == 1 && focus.givenBack == 0)
        shelf.clickQuickLook(b)
        #expect(!preview.isVisible && focus.givenBack == 1)

        // Space at the notch.
        shelf.hover(a.id, inside: true)
        #expect(shelf.toggleQuickLook() && preview.isVisible && focus.remembered == 2)
        #expect(shelf.toggleQuickLook() && !preview.isVisible && focus.givenBack == 2)

        // Esc, the close button, Space in the panel, a click in another app: the shelf hears of it and closes too.
        shelf.clickQuickLook(a)
        preview.closeByItself()
        #expect(focus.givenBack == 3 && shelf.preview.shown == nil && shelf.preview.chosen == nil)
        shelf.clickQuickLook(a)
        #expect(preview.isVisible, "the next click opens it again")

        // Its item removed.
        shelf.remove(a.id)
        #expect(!preview.isVisible && focus.givenBack == 4)

        // The shelf going out of view while it holds the keyboard.
        shelf.quickLook(b)
        shelf.closeQuickLook()
        #expect(!preview.isVisible && focus.givenBack == 5)

        // Quick Look ending its control of the panel, as it does when the notch closes.
        shelf.clickQuickLook(c)
        preview.isVisible = false
        shelf.quickLookEnded()
        #expect(focus.givenBack == 6 && focus.remembered == 6)

        // Turning the shelf off closes it but leaves the keyboard where the user went to do that, and forgets the app,
        // so nothing that closes later brings it back.
        shelf.clickQuickLook(c)
        shelf.stop()
        #expect(!preview.isVisible && focus.givenBack == 6 && focus.forgotten == 1)
    }

    /// With no window of Niche's own open, closing Quick Look gives the keyboard back to the app the user was in.
    @Test func closingQuickLookWithNoWindowOpenGivesTheKeyboardBack() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let (preview, focus) = (FakePreview(), FakeFocus())
        let shelf = makeShelf(preview: preview, focus: focus, ownWindowOpen: { false })
        await shelf.start(env.context(for: .shelf))
        shelf.add(try files(env, ["a.txt"]), origin: .dropped)

        shelf.clickQuickLook(shelf.items[0])
        preview.closeByItself()
        #expect(focus.remembered == 1 && focus.givenBack == 1 && focus.forgotten == 0)
        shelf.stop()
    }

    /// With Settings open, closing Quick Look leaves the keyboard with Niche, so the app the user was in does not
    /// come forward over Settings.
    @Test func closingQuickLookWithSettingsOpenKeepsTheKeyboard() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let (preview, focus) = (FakePreview(), FakeFocus())
        let settings = OwnWindow()
        settings.isOpen = true
        let shelf = makeShelf(preview: preview, focus: focus, ownWindowOpen: { settings.isOpen })
        await shelf.start(env.context(for: .shelf))
        shelf.add(try files(env, ["a.txt"]), origin: .dropped)

        shelf.clickQuickLook(shelf.items[0])
        preview.closeByItself()
        #expect(focus.remembered == 1 && focus.givenBack == 0 && focus.forgotten == 1)

        // Settings closed again: the next Quick Look gives the keyboard back as usual.
        settings.isOpen = false
        shelf.clickQuickLook(shelf.items[0])
        preview.closeByItself()
        #expect(focus.remembered == 2 && focus.givenBack == 1)
        shelf.stop()
    }

    @Test func startIsIdempotentAndLogsReady() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = makeShelf()
        await shelf.start(env.context(for: .shelf))
        shelf.add(try files(env, ["a.txt"]), origin: .dropped)
        await shelf.start(env.context(for: .shelf))
        #expect(shelf.items.count == 1)
        shelf.stop()
    }

    @Test func sampleTouchesNothing() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let shelf = ShelfModule.sample()
        #expect(!shelf.items.isEmpty)
        await shelf.start(env.context(for: .shelf))
        await shelf.prune()
        #expect(!shelf.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: ShelfFiles.storeURL(in: env.directories).path))
        shelf.stop()
    }

    @Test func snapshots() throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let dir = ProcessInfo.processInfo.environment["NICHE_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) } ?? env.root
        // The scroll view does not render off-screen, so the row is also drawn without one.
        try ViewSnapshot.write(module: ShelfModule.sample(), to: dir.appending(path: "shelf-module.png"))
        let full = try ViewSnapshot.write(ShelfPage(module: ShelfModule.sample(), scrolls: false), size: PanelLayout.pageSize, to: dir.appending(path: "shelf.png"))
        let empty = try ViewSnapshot.write(module: makeShelf(), to: dir.appending(path: "shelf-empty.png"))
        #expect(FileManager.default.fileExists(atPath: full.path))
        #expect(FileManager.default.fileExists(atPath: empty.path))
    }
}

@Suite struct ShelfPreviewTests {
    @Test func spaceOpensTheHoveredItemAndClosesTheOpenOne() {
        let (a, b) = (UUID(), UUID())
        var preview = ShelfPreview()
        #expect(preview.space(visible: false) == nil)
        #expect(preview.hover(a, inside: true, visible: false) == .none)
        #expect(preview.space(visible: false) == .show(a))
        // Leaving the item keeps the preview; another item takes it over.
        #expect(preview.hover(a, inside: false, visible: true) == .none)
        #expect(preview.hover(b, inside: true, visible: true) == .show(b))
        #expect(preview.space(visible: true) == .close)
        #expect(preview.space(visible: false) == .show(b))
    }

    /// The panel closed itself (Esc, its close button): the next Space opens rather than closes, and hovering
    /// another item opens nothing.
    @Test func aPanelThatClosedItselfIsClosed() {
        let (a, b) = (UUID(), UUID())
        var preview = ShelfPreview()
        _ = preview.hover(a, inside: true, visible: false)
        _ = preview.space(visible: false)
        #expect(preview.hover(b, inside: true, visible: false) == .none)
        #expect(preview.space(visible: false) == .show(b))
    }

    @Test func theMenuOpensAnItemOrMovesThePanelToIt() {
        let (a, b) = (UUID(), UUID())
        var preview = ShelfPreview()
        #expect(preview.open(a, visible: false) == .show(a))
        #expect(preview.open(a, visible: true) == .none)
        #expect(preview.open(b, visible: true) == .show(b))
        // The panel closed itself: the same item opens again.
        #expect(preview.open(b, visible: false) == .show(b))
        #expect(preview.space(visible: true) == .close)
    }

    @Test func aClickOpensAnItemMovesThePanelOrClosesIt() {
        let (a, b) = (UUID(), UUID())
        var preview = ShelfPreview()
        #expect(preview.click(a, visible: false) == .show(a))
        #expect(preview.click(b, visible: true) == .show(b))
        // A second click on the item it shows closes it.
        #expect(preview.click(b, visible: true) == .close)
        #expect(preview.click(b, visible: false) == .show(b))
        // The panel closed itself (Esc): the next click opens it again rather than closing it.
        #expect(preview.click(b, visible: false) == .show(b))
    }

    @Test func hoverThenClickOnAnotherItemMovesThePreview() {
        let (a, b) = (UUID(), UUID())
        var preview = ShelfPreview()
        _ = preview.hover(a, inside: true, visible: false)
        #expect(preview.click(a, visible: false) == .show(a))
        _ = preview.hover(a, inside: false, visible: true)
        _ = preview.hover(b, inside: true, visible: true)   // already .show(b)
        #expect(preview.click(b, visible: true) != .close)  // fails: .close
    }

    /// The item hover moved the panel to closes on its second click, as the item it was opened on does.
    @Test func aClickedItemThePanelFollowedToClosesOnTheSecondClick() {
        let (a, b) = (UUID(), UUID())
        var preview = ShelfPreview()
        _ = preview.hover(a, inside: true, visible: false)
        #expect(preview.click(a, visible: false) == .show(a))
        _ = preview.hover(a, inside: false, visible: true)
        #expect(preview.hover(b, inside: true, visible: true) == .show(b))
        #expect(preview.click(b, visible: true) == .none, "the panel already shows it")
        #expect(preview.click(b, visible: true) == .close)
        // Back on the item it was opened on, hover moves the panel back; a click there now moves nothing.
        #expect(preview.click(a, visible: false) == .show(a))
        #expect(preview.hover(b, inside: true, visible: true) == .show(b))
        #expect(preview.hover(a, inside: true, visible: true) == .show(a))
        #expect(preview.click(a, visible: true) == .close)
    }

    @Test func goneItemsLeaveThePointerAndThePreview() {
        let (a, b) = (UUID(), UUID())
        var preview = ShelfPreview()
        _ = preview.hover(a, inside: true, visible: false)
        _ = preview.space(visible: false)
        #expect(preview.keep([a, b], visible: true) == .none)
        #expect(preview.keep([b], visible: true) == .close)
        #expect(preview.hovered == nil && preview.shown == nil)
        _ = preview.hover(b, inside: true, visible: false)
        preview.leave()
        #expect(preview.space(visible: false) == nil)
    }
}
