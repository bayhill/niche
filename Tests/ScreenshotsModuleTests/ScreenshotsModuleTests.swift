import Foundation
import NotchCore
import NotchCoreTesting
import Testing
import UniformTypeIdentifiers
@testable import ScreenshotsModule

// MARK: - Fakes

/// Stands in for the screenshot folder: records what the module asked for and delivers whatever the test sends.
@MainActor
final class FakeSource: ScreenshotSource {
    private(set) var calls: [String] = []
    private var deliver: (@MainActor (ScreenshotBatch) -> Void)?
    var access: FolderAccess = .granted
    var isRunning: Bool { deliver != nil }
    var startCount: Int { calls.filter { $0 == "start" }.count }
    var accessRequests: Int { calls.filter { $0 == "access" }.count }

    func start(_ deliver: @escaping @MainActor (ScreenshotBatch) -> Void) {
        calls.append("start")
        self.deliver = deliver
    }

    func stop() {
        if deliver != nil { calls.append("stop") }
        deliver = nil
    }

    func requestFolderAccess() async -> FolderAccess {
        calls.append("access")
        return access
    }

    func send(_ shots: [Screenshot], initial: Bool = false) {
        deliver?(ScreenshotBatch(screenshots: shots, isInitial: initial))
    }
}

/// Never decodes a file: hands back a generated picture, or whatever result the test set for a path.
actor FakeThumbnails: ScreenshotThumbnailing {
    private(set) var requests: [URL] = []
    private var results: [String: ThumbnailResult] = [:]
    nonisolated let image = SendableImage(TestImage.solid(width: 16, height: 10))

    func set(_ result: ThumbnailResult, for url: URL) { results[url.path] = result }

    func thumbnail(for url: URL, maxPixelSize: Int) async -> ThumbnailResult {
        requests.append(url)
        return results[url.path] ?? .image(image)
    }
}

/// Never reads a file: hands back the result the test set, and holds its answer until released when asked to.
actor FakeText: ScreenshotTextRecognizing {
    private(set) var requests: [URL] = []
    private var result: RecognizedText = .text("Invoice 42")
    private var holds = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func set(_ result: RecognizedText) { self.result = result }
    func hold() { holds = true }
    func release() { holds = false; held.forEach { $0.resume() }; held = [] }

    func text(in url: URL) async -> RecognizedText {
        requests.append(url)
        if holds { await withCheckedContinuation { held.append($0) } }
        return result
    }
}

/// What would have gone on the pasteboard as text; the real one is never touched.
@MainActor
final class Strings { var written: [String] = [] }

@MainActor
final class TestClock {
    var now: Date
    init(_ now: Date = Date()) { self.now = now }
}

@MainActor
final class Revealed { var urls: [[URL]] = [] }

@MainActor
struct Rig {
    let env: TestEnvironment
    let source = FakeSource()
    let thumbnails = FakeThumbnails()
    let clock = TestClock()
    let revealed = Revealed()
    let text = FakeText()
    let strings = Strings()
    let module: ScreenshotsModule

    init(activityDuration: Duration = .seconds(30)) throws {
        env = try TestEnvironment()
        let clock = clock, revealed = revealed, strings = strings
        module = ScreenshotsModule(
            source: source, thumbnails: thumbnails, now: { clock.now }, reveal: { revealed.urls.append($0) },
            openPrivacySettings: {}, copy: { _ in }, text: text, copyString: { strings.written.append($0) },
            activityDuration: activityDuration, pruneInterval: .seconds(3600)
        )
    }

    func start(mayPrompt: Bool = false) async { await module.start(env.context(for: .screenshots, mayPrompt: mayPrompt)) }

    /// A screenshot taken `minutesAgo` before the rig's clock, at an invented path.
    func shot(_ name: String, minutesAgo: Double = 0) -> Screenshot {
        let taken = clock.now.addingTimeInterval(-minutesAgo * 60)
        return Screenshot(
            url: URL(fileURLWithPath: "/Users/Shared/Niche Tests/\(name).png"), createdAt: taken, modifiedAt: taken,
            pixelSize: PixelSize(width: 1200, height: 800), bytes: 240_000
        )
    }

    func cleanUp() {
        module.stop()
        env.cleanUp()
    }
}

/// Waits for something the module does in a task (generous: parallel tests share the main actor).
@MainActor
func eventually(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<1500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
}

// MARK: - The list

@MainActor @Suite struct ScreenshotListTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func shot(_ name: String, minutesAgo: Double) -> Screenshot {
        Screenshot(url: URL(fileURLWithPath: "/tmp/shots/\(name).png"), createdAt: now.addingTimeInterval(-minutesAgo * 60))
    }

    @Test func newestFirstAndCapped() {
        let shots = (0..<15).map { shot("s\($0)", minutesAgo: Double($0)) }.shuffled()
        let list = ScreenshotList(shots, now: now)
        #expect(list.items.count == 12)
        #expect(list.items.map(\.name) == (0..<12).map { "s\($0).png" })
        #expect(ScreenshotList(shots, now: now, capacity: 3).items.map(\.name) == ["s0.png", "s1.png", "s2.png"])
    }

    @Test func onlyTheLast24Hours() {
        var list = ScreenshotList(
            [shot("hour", minutesAgo: 60), shot("almost-a-day", minutesAgo: 24 * 60 - 1), shot("over-a-day", minutesAgo: 24 * 60 + 1)],
            now: now
        )
        #expect(list.items.map(\.name) == ["hour.png", "almost-a-day.png"])
        // Two hours later the older one has aged out.
        list.prune(now: now.addingTimeInterval(2 * 3600))
        #expect(list.items.map(\.name) == ["hour.png"])
    }

    @Test func oneEntryPerFileTheNewestReport() {
        let older = shot("same", minutesAgo: 30)
        var newer = shot("same", minutesAgo: 2)
        newer.url = URL(fileURLWithPath: "/tmp/shots/./same.png")
        let list = ScreenshotList([older, shot("other", minutesAgo: 10), newer], now: now)
        #expect(list.items.map(\.dedupeKey) == ["/tmp/shots/same.png", "/tmp/shots/other.png"])
        #expect(list.items.first?.createdAt == newer.createdAt)
    }

    @Test func goneFilesAreDropped() {
        let a = shot("a", minutesAgo: 1), b = shot("b", minutesAgo: 2), c = shot("c", minutesAgo: 3)
        var list = ScreenshotList([a, b, c], now: now)
        list.remove(URL(fileURLWithPath: "/tmp/shots/./b.png"))
        #expect(list.items.map(\.name) == ["a.png", "c.png"])
        // The source stops reporting a deleted file: rebuilding from its results drops it.
        list.replace(with: [c], now: now)
        #expect(list.items.map(\.name) == ["c.png"])
        // A screenshot moved to the Trash is not listed.
        let trashed = Screenshot(url: URL(fileURLWithPath: "/Users/someone/.Trash/t.png"), createdAt: now)
        #expect(ScreenshotList([trashed, c], now: now).items.map(\.name) == ["c.png"])
    }

    @Test func pixelSizeText() {
        #expect(PixelSize(width: 2940, height: 1912).text == "2940 \u{00D7} 1912")
    }
}

// MARK: - The module

@MainActor @Suite struct ScreenshotsModuleTests {
    @Test func isAPage() {
        let module = ScreenshotsModule.sample()
        #expect(module.id == .screenshots)
        #expect(module.placement == .page(order: 30))
    }

    @Test func settingsKeys() {
        #expect(ScreenshotsModule.enabledKey.name == "screenshots.enabled")
        #expect(ScreenshotsModule.enabledKey.defaultValue == false)
        #expect(ScreenshotsModule.showBesideNotchKey.name == "screenshots.showBesideNotch")
        #expect(ScreenshotsModule.showBesideNotchKey.defaultValue == true)
    }

    /// Settings' switch is the consent: nothing is touched until the module is started, and starting it as the switch
    /// is turned on (`mayPrompt`) asks for the folder first, then queries.
    @Test func touchesNothingUntilTurnedOn() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        #expect(rig.module.status == .off)
        #expect(rig.source.calls.isEmpty)
        #expect(await rig.thumbnails.requests.isEmpty)

        await rig.start(mayPrompt: true)
        try await eventually { rig.source.isRunning }
        #expect(rig.source.calls == ["access", "start"])
        #expect(rig.module.status == .watching)
        #expect(rig.module.folderAccess == .granted)
        #expect(rig.module.settingsView() != nil)
    }

    @Test func aStartAtLaunchRunsOnlyTheQuery() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        // Without mayPrompt: no folder access, just the index.
        #expect(rig.source.calls == ["start"])
        rig.source.send([rig.shot("a", minutesAgo: 5), rig.shot("b", minutesAgo: 1)], initial: true)
        #expect(rig.module.screenshots.map(\.name) == ["b.png", "a.png"])
        // Nothing opened a file: thumbnails load only when a tile is shown.
        #expect(await rig.thumbnails.requests.isEmpty)
        #expect(rig.module.liveActivity == nil)
    }

    @Test func startIsIdempotent() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        await rig.start()
        #expect(rig.source.startCount == 1)
    }

    @Test func onlyNewScreenshotsAreAnnounced() async throws {
        let rig = try Rig(activityDuration: .milliseconds(150)); defer { rig.cleanUp() }
        await rig.start()
        let old = rig.shot("old", minutesAgo: 10)
        rig.source.send([old], initial: true)
        #expect(rig.module.liveActivity == nil)

        // A file seen for the first time, but taken an hour ago (moved in): listed, not announced.
        let movedIn = rig.shot("moved-in", minutesAgo: 60)
        rig.source.send([old, movedIn])
        #expect(rig.module.screenshots.count == 2)

        let fresh = rig.shot("fresh", minutesAgo: 0)
        rig.source.send([old, movedIn, fresh])
        try await eventually { rig.module.liveActivity != nil }
        let activity = try #require(rig.module.liveActivity)
        #expect(activity.module == .screenshots)
        #expect(activity.priority == .passive)
        #expect(activity.files == [fresh.url])
        #expect(activity.trailing == .text("now", tint: .secondary))
        let image = rig.thumbnails.image
        #expect(activity.leading == .image(image))
        #expect(activity.updatedAt == rig.clock.now)
        #expect(activity.expiresAt == rig.clock.now.addingTimeInterval(0.15))
        // Reading it again (the clock has moved on) gives the same value.
        rig.clock.now = rig.clock.now.addingTimeInterval(1)
        #expect(rig.module.liveActivity == activity)
        #expect(await rig.thumbnails.requests == [fresh.url])

        try await eventually { rig.module.liveActivity == nil }
        #expect(rig.module.liveActivity == nil)
        #expect(rig.module.screenshots.map(\.name) == ["fresh.png", "old.png", "moved-in.png"])
    }

    @Test func settingTurnsTheActivityOff() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        rig.source.send([], initial: true)
        rig.source.send([rig.shot("one")])
        try await eventually { rig.module.liveActivity != nil }
        rig.env.settings.set(ScreenshotsModule.showBesideNotchKey, false)
        #expect(rig.module.liveActivity == nil)

        rig.source.send([rig.shot("one"), rig.shot("two")])
        try await eventually { rig.module.thumbnail(for: rig.shot("two")) != nil }
        #expect(rig.module.liveActivity == nil)
        rig.env.settings.set(ScreenshotsModule.showBesideNotchKey, true)
        #expect(rig.module.liveActivity?.files == [rig.shot("two").url])
    }

    @Test func unreadableNewScreenshotStillAnnouncedWithASymbol() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        rig.source.send([], initial: true)
        let shot = rig.shot("locked")
        await rig.thumbnails.set(.unreadable, for: shot.url)
        rig.source.send([shot])
        try await eventually { rig.module.liveActivity != nil }
        #expect(rig.module.liveActivity?.leading == .symbol("camera.viewfinder", tint: .accent))
        #expect(rig.module.screenshots == [shot])
        #expect(rig.module.needsAccess)
    }

    @Test func goneFileIsDropped() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        let gone = rig.shot("gone", minutesAgo: 2), kept = rig.shot("kept", minutesAgo: 3)
        await rig.thumbnails.set(.missing, for: gone.url)
        rig.source.send([gone, kept], initial: true)
        await rig.module.loadThumbnail(for: gone)
        #expect(rig.module.screenshots == [kept])
        // The source may still report it for a moment: it stays out.
        rig.source.send([gone, kept])
        #expect(rig.module.screenshots == [kept])
        #expect(rig.module.liveActivity == nil)
    }

    @Test func unreadableTileStaysAndCanRetry() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        let shot = rig.shot("locked", minutesAgo: 1)
        await rig.thumbnails.set(.unreadable, for: shot.url)
        rig.source.send([shot], initial: true)
        await rig.module.loadThumbnail(for: shot)
        #expect(rig.module.screenshots == [shot])
        #expect(rig.module.thumbnail(for: shot) == .unreadable)
        #expect(rig.module.needsAccess)

        await rig.thumbnails.set(.image(rig.thumbnails.image), for: shot.url)
        await rig.module.loadThumbnail(for: shot)
        #expect(rig.module.thumbnail(for: shot) == .unreadable)  // an ordinary load does not repeat
        await rig.module.retryUnreadable()
        #expect(rig.module.thumbnail(for: shot)?.image != nil)
        #expect(!rig.module.needsAccess)
    }

    @Test func thumbnailsAreCachedPerFileAndModification() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        var shot = rig.shot("edited", minutesAgo: 1)
        rig.source.send([shot], initial: true)
        await rig.module.loadThumbnail(for: shot)
        await rig.module.loadThumbnail(for: shot)
        #expect(await rig.thumbnails.requests.count == 1)
        // Marked up in Preview: a new modification date, a new picture.
        shot.modifiedAt = rig.clock.now
        rig.source.send([shot])
        await rig.module.loadThumbnail(for: shot)
        #expect(await rig.thumbnails.requests.count == 2)
    }

    /// Refused, then allowed in System Settings: the next panel open reads the folder again, in place, with no
    /// button to press and without the page passing through its off state.
    @Test func deniedFolderAccessIsRecheckedAsThePanelOpens() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        rig.source.access = .denied
        await rig.start(mayPrompt: true)
        try await eventually { rig.source.isRunning }
        rig.source.send([], initial: true)
        #expect(rig.module.folderAccess == .denied)

        await rig.module.recheckAccess()
        #expect(rig.module.folderAccess == .denied)
        #expect(rig.source.calls == ["access", "start", "access"])

        rig.source.access = .granted
        await rig.module.recheckAccess()
        #expect(rig.module.folderAccess == .granted)
        #expect(rig.module.status == .watching)
        #expect(rig.source.calls == ["access", "start", "access", "access", "stop", "start"])
        rig.source.send([rig.shot("a", minutesAgo: 2)], initial: true)
        #expect(rig.module.screenshots.count == 1)
        // What was there all along is listed, not announced.
        #expect(rig.module.liveActivity == nil)

        // Granted: opening the panel reads nothing more.
        await rig.module.recheckAccess()
        #expect(rig.source.accessRequests == 3)
    }

    /// At launch nothing asks first, so a refusal is only known once the panel opens on an empty page.
    @Test func aRefusalAtLaunchIsFoundAsThePanelOpens() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.module.recheckAccess()
        #expect(rig.source.calls.isEmpty)  // not started: nothing is touched

        rig.source.access = .denied
        await rig.start()
        rig.source.send([], initial: true)
        #expect(rig.module.folderAccess == nil)
        await rig.module.recheckAccess()
        #expect(rig.module.folderAccess == .denied)
        #expect(rig.source.calls == ["start", "access"])
    }

    /// With screenshots listed, the folder was read: nothing is rechecked.
    @Test func aListedPageIsNotRechecked() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        rig.source.send([rig.shot("a", minutesAgo: 1)], initial: true)
        await rig.module.recheckAccess()
        #expect(rig.source.calls == ["start"])
    }

    @Test func copyTextPutsTheTextOnThePasteboard() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        let shot = rig.shot("receipt", minutesAgo: 1)
        rig.source.send([shot], initial: true)

        rig.module.copyText(shot)
        #expect(rig.module.textOutcome(for: shot) == .reading)
        try await eventually { rig.module.textOutcome(for: shot) == .copied }
        #expect(rig.module.textOutcome(for: shot) == .copied)
        #expect(rig.strings.written == ["Invoice 42"])
        #expect(await rig.text.requests == [shot.url])
        #expect(rig.module.textOutcome(for: rig.shot("other")) == nil)
    }

    /// No text, or a file that cannot be read: said on the screenshot, and the pasteboard is left as it was.
    @Test func copyTextWithNothingToCopyLeavesThePasteboard() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        let shot = rig.shot("blank", minutesAgo: 1)
        rig.source.send([shot], initial: true)

        await rig.text.set(.noText)
        rig.module.copyText(shot)
        try await eventually { rig.module.textOutcome(for: shot) == .noText }
        #expect(rig.module.textOutcome(for: shot) == .noText)

        await rig.text.set(.unreadable)
        rig.module.copyText(shot)
        try await eventually { rig.module.textOutcome(for: shot) == .unreadable }
        #expect(rig.module.textOutcome(for: shot) == .unreadable)
        #expect(rig.strings.written.isEmpty)
    }

    /// Chosen twice while reading: read once. Stopped meanwhile: the late result is dropped.
    @Test func copyTextReadsOnceAndDropsALateResult() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        rig.module.copyText(rig.shot("early"))
        #expect(await rig.text.requests.isEmpty)  // not started: nothing is read

        await rig.start()
        let shot = rig.shot("slow", minutesAgo: 1)
        rig.source.send([shot], initial: true)
        await rig.text.hold()
        rig.module.copyText(shot)
        rig.module.copyText(shot)
        for _ in 0..<1500 where await rig.text.requests.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await rig.text.requests.count == 1)

        rig.module.stop()
        #expect(rig.module.textOutcome(for: shot) == nil)
        await rig.text.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.strings.written.isEmpty)
        #expect(rig.module.textOutcome(for: shot) == nil)
    }

    @Test func convertAndShelfGoThroughServices() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        let shot = rig.shot("pr", minutesAgo: 1)
        #expect(rig.module.canConvert)
        #expect(rig.module.canShelve)
        rig.module.convert(shot)
        rig.module.addToShelf(shot)
        #expect(rig.env.converter.requests == [[.file(shot.url)]])
        #expect(rig.env.shelf.added.map(\.urls) == [[shot.url]])
        #expect(rig.env.shelf.added.map(\.origin) == [.dropped])

        // Looked up at use time: a disabled provider hides the button and the action does nothing.
        rig.env.services.converter = nil
        rig.env.services.shelf = nil
        #expect(!rig.module.canConvert)
        #expect(!rig.module.canShelve)
        rig.module.convert(shot)
        rig.module.addToShelf(shot)
        #expect(rig.env.converter.requests.count == 1)
        #expect(rig.env.shelf.added.count == 1)
    }

    @Test func revealGoesToTheInjectedClosure() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        let shot = rig.shot("find-me")
        rig.module.reveal(shot)
        #expect(rig.revealed.urls == [[shot.url]])
    }

    @Test func stopStopsTheSourceAndForgets() async throws {
        let rig = try Rig(); defer { rig.cleanUp() }
        await rig.start()
        rig.source.send([], initial: true)
        rig.source.send([rig.shot("new")])
        try await eventually { rig.module.liveActivity != nil }
        rig.module.stop()
        #expect(!rig.source.isRunning)
        #expect(rig.source.calls == ["start", "stop"])
        #expect(rig.module.screenshots.isEmpty)
        #expect(rig.module.liveActivity == nil)
        #expect(rig.module.status == .off)
        // Started again, it rebuilds from the query: nothing was kept.
        await rig.start()
        #expect(rig.source.startCount == 2)
        rig.source.send([rig.shot("new")], initial: true)
        #expect(rig.module.screenshots.count == 1)
        #expect(rig.module.liveActivity == nil)
    }

    @Test func sampleTouchesNothing() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let module = ScreenshotsModule.sample()
        #expect(module.source is NoScreenshotSource)
        #expect(module.status == .watching)
        #expect(module.screenshots.count >= 4)
        #expect(module.screenshots.allSatisfy { module.thumbnail(for: $0)?.image != nil })
        #expect(module.screenshots.allSatisfy { $0.url.path.hasPrefix(ScreenshotSamples.folder) })
        await module.start(env.context(for: .screenshots))
        #expect(module.liveActivity == nil)
        #expect(!env.settings.get(ScreenshotsModule.enabledKey))
        for dir in [env.directories.appSupport, env.directories.caches, env.directories.downloads, env.directories.home] {
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
        module.stop()
        #expect(!module.screenshots.isEmpty)
    }
}

// MARK: - ImageIO, on files this test writes

@Suite struct ImageIOThumbnailTests {
    @Test func downsamplesTellsGoneFromUnreadable() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "niche-screenshots-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try TestImage.write(TestImage.solid(width: 1200, height: 600), to: dir.appending(path: "wide.png"))

        let result = await ImageIOThumbnails().thumbnail(for: url, maxPixelSize: 360)
        let image = try #require(result.image)
        #expect(image.cgImage.width == 360)
        #expect(image.cgImage.height == 180)

        #expect(await ImageIOThumbnails().thumbnail(for: dir.appending(path: "nothing.png"), maxPixelSize: 360) == .missing)

        let locked = try TestImage.write(TestImage.solid(), to: dir.appending(path: "locked.png"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        #expect(await ImageIOThumbnails().thumbnail(for: locked, maxPixelSize: 360) == .unreadable)

        let notAnImage = dir.appending(path: "broken.png")
        try Data("not an image".utf8).write(to: notAnImage)
        #expect(await ImageIOThumbnails().thumbnail(for: notAnImage, maxPixelSize: 360) == .unreadable)
    }
}

// MARK: - Snapshots

/// Writes the page in each state to $TMPDIR/niche-snapshots for visual review.
@MainActor @Suite struct SnapshotTests {
    static let dir = HomeSizesTests.dir

    @Test func pages() async throws {
        let dormant = try Rig(); defer { dormant.cleanUp() }
        await dormant.start()

        let empty = try Rig(); defer { empty.cleanUp() }
        await empty.start()
        empty.source.send([], initial: true)

        let denied = try Rig(); defer { denied.cleanUp() }
        denied.source.access = .denied
        await denied.start(mayPrompt: true)
        try await eventually { denied.source.isRunning }
        denied.source.send([], initial: true)

        let locked = try Rig(); defer { locked.cleanUp() }
        await locked.start()
        let shots = [locked.shot("a", minutesAgo: 1), locked.shot("b", minutesAgo: 14)]
        await locked.thumbnails.set(.unreadable, for: shots[0].url)
        locked.source.send(shots, initial: true)
        for shot in shots { await locked.module.loadThumbnail(for: shot) }

        let sample = ScreenshotsModule.sample()
        let env = try TestEnvironment(); defer { env.cleanUp() }
        await sample.start(env.context(for: .screenshots))

        let cases: [(String, ScreenshotsModule)] = [
            ("screenshots", sample), ("screenshots-empty", empty.module), ("screenshots-starting", dormant.module),
            ("screenshots-denied", denied.module), ("screenshots-locked", locked.module),
        ]
        for (name, module) in cases {
            // The scroll view does not render off-screen, so the row is drawn without one.
            let url = try ViewSnapshot.write(
                ScreenshotsPage(module: module, scrolls: false), size: PanelLayout.pageSize, to: Self.dir.appending(path: "\(name).png")
            )
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
        try ViewSnapshot.write(module: sample, to: Self.dir.appending(path: "screenshots-module.png"))
        print("snapshots in \(Self.dir.path)")
    }
}

// MARK: - The screenshot folder

/// A folder of its own under the temporary directory, standing in for the one screenshots are saved in.
struct ShotFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "niche-shots-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func image(_ name: String, type: UTType = .png, width: Int = 12, height: Int = 8, created: Date? = nil, flagged: Bool = false) throws -> URL {
        let file = try TestImage.write(TestImage.solid(width: width, height: height), to: url.appending(path: name), type: type)
        if let created { try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: file.path) }
        if flagged { try flag(file) }
        return file
    }

    /// What macOS writes on a screenshot it takes.
    func flag(_ file: URL, _ value: Bool = true) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
        let status = data.withUnsafeBytes { setxattr(file.path, FolderScreenshotSource.screenCaptureFlag, $0.baseAddress, data.count, 0, 0) }
        #expect(status == 0)
    }
}

@Suite struct FolderScanTests {
    let now = Date()
    var since: Date { now.addingTimeInterval(-ScreenshotList.window) }

    @Test func aFolderOfItsOwnListsEveryRecentImage() throws {
        let folder = try ShotFolder()
        defer { folder.cleanUp() }
        try folder.image("system.jpg", type: .jpeg, width: 40, height: 20, created: now.addingTimeInterval(-60), flagged: true)
        try folder.image("other-tool.png", created: now.addingTimeInterval(-120))
        try folder.image("yesterday.png", created: now.addingTimeInterval(-30 * 3600))
        try folder.image(".in-progress.png")
        try Data("notes".utf8).write(to: folder.url.appending(path: "notes.txt"))
        try Data([0, 1, 2]).write(to: folder.url.appending(path: "recording.mov"))
        try FileManager.default.createDirectory(at: folder.url.appending(path: "Old.png"), withIntermediateDirectories: true)

        let shots = FolderScreenshotSource.scan(folder.url, since: since, dedicated: true)
        #expect(shots.map(\.name) == ["system.jpg", "other-tool.png"])
        #expect(shots.first?.pixelSize == PixelSize(width: 40, height: 20))
        #expect((shots.first?.bytes ?? 0) > 0)
        #expect(shots.first?.modifiedAt != nil)
    }

    @Test func aSharedFolderListsOnlyWhatMacOSFlagged() throws {
        let folder = try ShotFolder()
        defer { folder.cleanUp() }
        try folder.image("Screenshot.png", flagged: true)
        try folder.image("holiday.png")
        let notOne = try folder.image("unflagged.png")
        try folder.flag(notOne, false)

        #expect(FolderScreenshotSource.scan(folder.url, since: since, dedicated: false).map(\.name) == ["Screenshot.png"])
        #expect(FolderScreenshotSource.hasScreenCaptureFlag(notOne) == false)
        // Worked out from the path: a folder under the temporary directory is nobody's Desktop.
        #expect(FolderScreenshotSource.scan(folder.url, since: since).count == 3)
    }

    @Test func aMissingFolderHasNoScreenshots() {
        let nowhere = FileManager.default.temporaryDirectory.appending(path: "niche-none-\(UUID().uuidString)")
        #expect(FolderScreenshotSource.scan(nowhere, since: since).isEmpty)
        #expect(FolderScreenshotSource.probe(nowhere) == .unknown)
    }

    @Test func theNewestAreKeptWhenThereAreMany() throws {
        let folder = try ShotFolder()
        defer { folder.cleanUp() }
        for index in 1...5 { try folder.image("shot-\(index).png", created: now.addingTimeInterval(TimeInterval(-index * 60))) }
        #expect(FolderScreenshotSource.scan(folder.url, since: since, dedicated: true, limit: 2).map(\.name) == ["shot-1.png", "shot-2.png"])
    }

    @Test func whichFoldersAreShared() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        func dedicated(_ path: String) -> Bool { FolderScreenshotSource.isDedicated(URL(fileURLWithPath: path), home: home) }
        #expect(dedicated("/Users/someone/Documents/Screenshots"))
        #expect(dedicated("/Users/someone/Desktop/Screenshots/"))
        #expect(dedicated("/Volumes/Work/Shots"))
        #expect(!dedicated("/Users/someone/Desktop"))
        #expect(!dedicated("/Users/someone/Desktop/"))
        #expect(!dedicated("/Users/someone/Documents/../Downloads"))
        #expect(!dedicated("/Users/someone/Pictures"))
        #expect(!dedicated("/Users/someone"))
    }

    @Test func aConversionBesideItsScreenshotIsNotAnotherScreenshot() {
        func shot(_ name: String) -> Screenshot { Screenshot(url: URL(fileURLWithPath: "/tmp/shots/\(name)"), createdAt: now) }
        let kept = FolderScreenshotSource.withoutConversions([shot("a.png"), shot("a.webp"), shot("b.WEBP"), shot("c.jpg")])
        #expect(kept.map(\.name) == ["a.png", "b.WEBP", "c.jpg"])
    }

    @Test func rule() {
        func listed(_ type: UTType, age: TimeInterval = 60, dedicated: Bool = true, flagged: Bool = false) -> Bool {
            FolderScreenshotSource.isScreenshot(
                type: type, created: now.addingTimeInterval(-age), since: since, inDedicatedFolder: dedicated, isFlagged: flagged
            )
        }
        #expect(listed(.png))
        #expect(listed(.heic))
        #expect(!listed(.quickTimeMovie, flagged: true))  // screen recordings are saved in the same folder
        #expect(!listed(.png, age: 25 * 3600))
        #expect(!listed(.png, dedicated: false))
        #expect(listed(.png, dedicated: false, flagged: true))
    }
}

@MainActor @Suite struct FolderScreenshotSourceTests {
    /// Waits for `condition`, for as long as a busy machine may need.
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    @Test func reportsWhatIsThereThenWhatArrives() async throws {
        let folder = try ShotFolder()
        defer { folder.cleanUp() }
        try folder.image("before.png", created: Date().addingTimeInterval(-300))
        let url = folder.url
        let source = FolderScreenshotSource(folder: { url }, settle: .milliseconds(30), followUp: .milliseconds(60))
        var batches: [ScreenshotBatch] = []
        source.start { batches.append($0) }
        defer { source.stop() }

        #expect(await eventually { !batches.isEmpty })
        #expect(batches.first?.isInitial == true)
        #expect(batches.first?.screenshots.map(\.name) == ["before.png"])

        try folder.image("after.png")
        #expect(await eventually { batches.last?.screenshots.count == 2 })
        #expect(batches.last?.isInitial == false)
        #expect(batches.last?.screenshots.map(\.name) == ["after.png", "before.png"])

        try FileManager.default.removeItem(at: url.appending(path: "before.png"))
        #expect(await eventually { batches.last?.screenshots.map(\.name) == ["after.png"] })

        source.stop()
        let count = batches.count
        try folder.image("late.png")
        try? await Task.sleep(for: .milliseconds(200))
        #expect(batches.count == count)
    }

    @Test func aFolderThatIsNotThereReportsNothing() async {
        let nowhere = FileManager.default.temporaryDirectory.appending(path: "niche-none-\(UUID().uuidString)")
        let source = FolderScreenshotSource(folder: { nowhere })
        var batches: [ScreenshotBatch] = []
        source.start { batches.append($0) }
        defer { source.stop() }
        #expect(await eventually { !batches.isEmpty })
        #expect(batches.first == ScreenshotBatch(screenshots: [], isInitial: true))
        #expect(await source.requestFolderAccess() == .unknown)
    }
}

// MARK: - Copying

@Suite("Screenshots: copying")
@MainActor
struct CopyTests {
    /// Records what would have gone on the pasteboard; the real one is never touched.
    final class Clips { var written: [ScreenshotClip] = [] }
    final class Counter { var value = 0 }

    /// Holds a read until it is opened; each opening lets the waiting reads go.
    actor Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async { await withCheckedContinuation { waiting.append($0) } }
        func open() {
            waiting.forEach { $0.resume() }
            waiting = []
        }
        /// Returns once `count` reads are held here.
        func reached(_ count: Int) async {
            for _ in 0..<400 where waiting.count < count { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    func shot(_ name: String) -> Screenshot {
        Screenshot(url: URL(fileURLWithPath: "/Users/Shared/Niche Tests/\(name)"), createdAt: Date())
    }

    @Test func aCopyHandsTheFileAndItsImageTypeToThePasteboard() async throws {
        let clips = Clips()
        let module = ScreenshotsModule(
            source: NoScreenshotSource(), openPrivacySettings: {}, copy: { clips.written.append($0) },
            readImage: { _ in Data([1, 2, 3]) }, pasteboardChangeCount: { 0 }, copiedDuration: .milliseconds(50)
        )
        let png = shot("Screenshot 1.png")
        module.copy(png)
        // The button shows a tick for this one only, at once.
        #expect(module.isCopied(png) && !module.isCopied(shot("Screenshot 2.png")))
        for _ in 0..<200 where clips.written.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(clips.written == [ScreenshotClip(png, imageData: Data([1, 2, 3]))])
        #expect(clips.written.first?.fileURL == png.url && clips.written.first?.imageType == "public.png")
        // Waits for the tick to go, however busy the machine is.
        for _ in 0..<200 where module.isCopied(png) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!module.isCopied(png))
    }

    /// The file is read before the pasteboard is written. A read that ends after something else was copied, or
    /// after another screenshot was, writes nothing.
    @Test func aSlowReadNeverOverwritesANewerCopy() async throws {
        let clips = Clips()
        let count = Counter()
        let gate = Gate()
        let module = ScreenshotsModule(
            source: NoScreenshotSource(), openPrivacySettings: {}, copy: { clips.written.append($0) },
            readImage: { url in
                if url.lastPathComponent == "slow.png" { await gate.wait() }
                return nil
            },
            pasteboardChangeCount: { count.value }
        )
        module.copy(shot("slow.png"))
        await gate.reached(1)
        count.value += 1  // something else was copied meanwhile
        await gate.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(clips.written.isEmpty)

        module.copy(shot("slow.png"))
        await gate.reached(1)
        module.copy(shot("fast.png"))
        await gate.open()
        for _ in 0..<200 where clips.written.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(clips.written.map(\.fileURL.lastPathComponent) == ["fast.png"])
        #expect(clips.written.first?.imageData == nil, "a file that cannot be read goes as its URL alone")
    }

    @Test func aSecondCopyMovesTheTick() {
        let module = ScreenshotsModule(source: NoScreenshotSource(), openPrivacySettings: {}, copy: { _ in }, pasteboardChangeCount: { 0 })
        let a = shot("a.png"), b = shot("b.png")
        module.copy(a)
        module.copy(b)
        #expect(!module.isCopied(a) && module.isCopied(b))
    }

    @Test func thePictureGoesUnderItsOwnImageType() {
        #expect(ScreenshotClip(shot("a.jpg")).imageType == "public.jpeg")
        #expect(ScreenshotClip(shot("a.heic")).imageType == "public.heic")
        #expect(ScreenshotClip(shot("a.PNG")).imageType == "public.png")
        // Not an image type: PNG, which is what macOS saves screenshots as.
        #expect(ScreenshotClip(shot("a.txt")).imageType == "public.png")
        #expect(ScreenshotClip(shot("noextension")).imageType == "public.png")
    }
}
