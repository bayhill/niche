import CoreGraphics
import Foundation
@testable import ImageEngine
import NotchCore
import NotchCoreTesting
import Synchronization
import Testing
@testable import ConvertModule

/// A runner the test drives by hand.
final class ScriptedRunner: ConversionRunning {
    struct Submission: Sendable {
        let jobs: [ConversionJob]
        let options: EncodeOptions
        let events: AsyncStream<ConversionEvent>.Continuation
    }
    private let state = Mutex<[Submission]>([])
    private let terminated = Mutex(0)
    var submissions: [Submission] { state.withLock { $0 } }
    /// Streams whose consumer went away (cancelled) or that finished.
    var terminations: Int { terminated.withLock { $0 } }

    func submit(_ jobs: [ConversionJob], options: EncodeOptions) -> AsyncStream<ConversionEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: ConversionEvent.self)
        continuation.onTermination = { [self] _ in self.terminated.withLock { $0 += 1 } }
        state.withLock { $0.append(Submission(jobs: jobs, options: options, events: continuation)) }
        return stream
    }
}

/// Lets a test decide when the "4 s" summary timer fires.
final class Gate: Sendable {
    private let waiters = Mutex<[CheckedContinuation<Void, Never>]>([])
    private let opened = Mutex(false)
    func wait() async {
        await withCheckedContinuation { c in
            let resumeNow = opened.withLock { $0 }
            if resumeNow { c.resume() } else { waiters.withLock { $0.append(c) } }
        }
    }
    func open() {
        opened.withLock { $0 = true }
        waiters.withLock { $0.forEach { $0.resume() }; $0.removeAll() }
    }
}

/// Waits for `condition`. The timeout is only a safety net for a broken test: with the whole suite running in
/// parallel on a loaded machine, the main actor can be held off for many seconds, and 10 s was reached by tests that
/// pass.
@MainActor
func eventually(_ what: String = "condition", timeout: Duration = .seconds(60), _ condition: () -> Bool) async {
    let clock = ContinuousClock(), deadline = clock.now + timeout
    while !condition() {
        if clock.now > deadline { Issue.record("timed out waiting for \(what)"); return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

func result(_ job: ConversionJob, input: Int64, output: Int64) -> ConversionResult {
    let name = job.source.displayName
    return ConversionResult(
        input: job.source.fileURLForTests, inputName: name,
        output: URL(fileURLWithPath: "/out/\(OutputNamer.baseName(for: name)).webp"),
        inputBytes: input, outputBytes: output, pixelSize: .init(width: 10, height: 10), originalPixelSize: .init(width: 10, height: 10)
    )
}

extension ImageSource {
    var fileURLForTests: URL? { if case .file(let u) = self { u } else { nil } }
}

@MainActor
@Suite struct ConvertModuleTests {
    final class Clock { var now = Date(timeIntervalSince1970: 1_000) }

    struct Rig {
        let env: TestEnvironment
        let module: ConvertModule
        let runner: ScriptedRunner
        let clock: Clock
        let gate: Gate
        let haptics: Counter
        let disk: Disk
    }

    final class Counter { var count = 0 }
    /// Which output paths "exist" for the finished activity's drag list.
    final class Disk { var missing: Set<String> = [] }

    func rig() async throws -> Rig {
        let env = try TestEnvironment()
        let runner = ScriptedRunner(), clock = Clock(), gate = Gate(), haptics = Counter(), disk = Disk()
        let module = ConvertModule(
            runner: runner, now: { clock.now }, sleep: { _ in await gate.wait() }, thumbnailer: { _ in nil },
            reveal: { _ in }, haptic: { haptics.count += 1 }, fileExists: { !disk.missing.contains($0.lastPathComponent) }
        )
        await module.start(env.context(for: .convert))
        return Rig(env: env, module: module, runner: runner, clock: clock, gate: gate, haptics: haptics, disk: disk)
    }

    let png = DropItem.file(URL(fileURLWithPath: "/tmp/a.png"))

    @Test func basics() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        #expect(r.module.id == .convert)
        #expect(r.module.title == "Convert")
        #expect(r.module.placement == .dashboard(.trailing))
        #expect(r.module.liveActivity == nil)
        #expect(r.module.rows.isEmpty)
        #expect(r.module.settingsView() != nil)
        await r.module.start(r.env.context(for: .convert))  // idempotent
    }

    @Test func acceptsImagesAndRejectsEverythingElse() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        for name in ["a.png", "b.JPG", "c.jpeg", "d.heic", "e.tiff", "f.gif", "g.bmp"] {
            #expect(m.dropAcceptance(for: .file(URL(fileURLWithPath: "/tmp/\(name)"))) == .accept(weight: DropWeight.preferred), "\(name)")
        }
        #expect(m.dropAcceptance(for: .imageData(Data([1, 2]), suggestedName: nil)) == .accept(weight: DropWeight.preferred))
        for name in ["done.webp", "doc.pdf", "notes.txt", "folder", "movie.mov"] {
            #expect(m.dropAcceptance(for: .file(URL(fileURLWithPath: "/tmp/\(name)"))) == .reject, "\(name)")
        }
        #expect(m.dropAcceptance(for: .text("hi")) == .reject)

        // Images beat the shelf; other files fall through to it.
        let shelf = FakeModule(.shelf)
        shelf.acceptance = { $0.fileURL != nil ? .accept(weight: DropWeight.fallback) : .reject }
        let pdf = DropItem.file(URL(fileURLWithPath: "/tmp/doc.pdf"))
        let routes = DropRouter.route(DropPayload(items: [png, pdf]), among: [m, shelf])
        #expect(routes.map(\.module) == [.convert, .shelf])
        #expect(routes.first?.payload.items == [png])
    }

    @Test func hintNamesTheActionCountAndOptionKey() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        #expect(m.dropHint(for: [png]) == DropHint(title: "Convert to WebP", subtitle: "1 image \u{00B7} \u{2325} to shelve", symbol: "photo"))
        #expect(m.dropHint(for: [png, png, png])?.subtitle == "3 images \u{00B7} \u{2325} to shelve")
        m.settings.set(ConvertSettings.lossless, true)
        #expect(m.dropHint(for: [png])?.title == "Convert to WebP")  // settings are not repeated
        // Through the router, the count is what Convert would receive.
        let routed = DropRouter.hint(for: DropPayload(items: [png, .text("x"), png]), among: [m])
        #expect(routed?.subtitle == "2 images \u{00B7} \u{2325} to shelve")
    }

    @Test func headerShowsFormatAtRestAndCountWhileWorking() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        #expect(m.headerTrailing == "WebP")
        m.setQuality(60)
        #expect(m.headerTrailing == "WebP 60")
        m.settings.set(ConvertSettings.maxPixelEdge, 2560)
        #expect(m.headerTrailing == "WebP 60 \u{00B7} 2560")
        m.settings.set(ConvertSettings.lossless, true)
        #expect(m.headerTrailing == "Lossless \u{00B7} 2560")
        m.settings.set(ConvertSettings.maxPixelEdge, nil)
        #expect(m.headerTrailing == "Lossless")
        m.settings.set(ConvertSettings.lossless, false); m.setQuality(80); m.settings.set(ConvertSettings.stripMetadata, false)
        #expect(m.headerTrailing == "WebP")  // metadata is not shown on the card

        m.convert((1...5).map { .file(URL(fileURLWithPath: "/tmp/\($0).png")) })
        #expect(m.headerTrailing == "0/5")
        let sub = try #require(r.runner.submissions.first)
        sub.events.yield(.succeeded(sub.jobs[0], result(sub.jobs[0], input: 10, output: 5)))
        sub.events.yield(.failed(sub.jobs[1], .decodeFailed))
        await eventually { m.batch?.completed == 2 }
        #expect(m.headerTrailing == "2/5")
        for job in sub.jobs.dropFirst(2) { sub.events.yield(.succeeded(job, result(job, input: 10, output: 5))) }
        await eventually { m.batch?.isRunning == false }
        #expect(m.headerTrailing == "WebP")
    }

    @Test func convertAgainResubmitsAFinishedRowsSourceWithTheCurrentOptions() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        let photo = URL(fileURLWithPath: "/tmp/photo.png")
        let clip = ConversionSource.imageData(Data([1, 2, 3]), name: "pasted.png")
        m.convert([.file(photo), clip])
        let sub = try #require(r.runner.submissions.first)
        #expect(m.rows.allSatisfy { !m.canConvertAgain($0) }, "not before it has finished")
        sub.events.yield(.succeeded(sub.jobs[0], result(sub.jobs[0], input: 10, output: 5)))
        sub.events.yield(.failed(sub.jobs[1], .decodeFailed))
        await eventually { m.batch?.isRunning == false }
        let done = try #require(m.rows.first { $0.name == "photo.png" })
        #expect(m.canConvertAgain(done))
        #expect(!m.canConvertAgain(try #require(m.rows.first { $0.name == "pasted.png" })), "a failure has no result")

        m.setQuality(40)
        m.convertAgain(done)
        let again = try #require(r.runner.submissions.last)
        #expect(r.runner.submissions.count == 2)
        #expect(again.jobs.map(\.source.fileURLForTests) == [photo])
        #expect(again.options.quality == 40)

        r.disk.missing = ["photo.png"]
        #expect(!m.canConvertAgain(done), "not once the original is gone")
        m.convertAgain(done)
        #expect(r.runner.submissions.count == 2)
    }

    /// A pasted image's bytes are not held for Convert Again, so they leave memory with Clipboard's history.
    @Test func convertAgainOffersOnlyRowsConvertedFromAFile() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert([.imageData(Data([1]), name: "pasted.png"), .file(URL(fileURLWithPath: "/tmp/photo.png"))])
        let sub = try #require(r.runner.submissions.first)
        for job in sub.jobs { sub.events.yield(.succeeded(job, result(job, input: 10, output: 5))) }
        await eventually { m.batch?.isRunning == false }
        let pasted = try #require(m.rows.first { $0.name == "pasted.png" })
        let photo = try #require(m.rows.first { $0.name == "photo.png" })
        #expect(!m.canConvertAgain(pasted))
        #expect(m.canConvertAgain(photo))
        m.convertAgain(pasted)
        #expect(r.runner.submissions.count == 1)
    }

    @Test func convertAgainForgetsTrimmedRows() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert([.file(URL(fileURLWithPath: "/tmp/first.png"))])
        let first = try #require(r.runner.submissions.first)
        first.events.yield(.succeeded(first.jobs[0], result(first.jobs[0], input: 10, output: 5)))
        await eventually { m.batch?.isRunning == false }
        let row = try #require(m.rows.first)
        #expect(m.canConvertAgain(row))

        // Enough newer drops push the first out of the history; its source goes with it.
        for i in 0...ConvertModule.pageLimit {
            m.convert([.file(URL(fileURLWithPath: "/tmp/\(i).png"))])
            let sub = try #require(r.runner.submissions.last)
            sub.events.yield(.succeeded(sub.jobs[0], result(sub.jobs[0], input: 10, output: 5)))
            await eventually { m.batch?.isRunning == false }
        }
        #expect(!m.rows.contains { $0.id == row.id })
        #expect(!m.canConvertAgain(row))
    }

    @Test func settingsPersistUnderConvertKeys() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module, s = r.env.settings
        for key in [ConvertSettings.quality.name, ConvertSettings.lossless.name, ConvertSettings.maxPixelEdge.name, ConvertSettings.stripMetadata.name] {
            #expect(key.hasPrefix("convert."))
        }
        #expect(m.options == EncodeOptions())
        m.setQuality(55)
        #expect(s.get(ConvertSettings.quality) == 55)
        s.set(ConvertSettings.lossless, true); s.set(ConvertSettings.maxPixelEdge, 1920); s.set(ConvertSettings.stripMetadata, false)
        #expect(m.options == EncodeOptions(quality: 55, lossless: true, maxPixelEdge: 1920, stripMetadata: false))
        m.setQuality(140)
        #expect(m.options.quality == 100)
        m.stepQuality(by: 1)
        #expect(m.options.quality == 100)
        m.setQuality(3); m.stepQuality(by: -1)
        #expect(m.options.quality == 0)
        m.setQuality(82); m.stepQuality(by: 1)
        #expect(m.options.quality == 85)
    }

    @Test func convertSubmitsWithCurrentSettingsAndFallbackFolder() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        r.module.setQuality(60)
        r.module.convert([.file(URL(fileURLWithPath: "/tmp/a.png")), .imageData(Data([1]), name: "clip")])
        let sub = try #require(r.runner.submissions.first)
        #expect(sub.options.quality == 60)
        #expect(sub.jobs.map(\.source) == [.file(URL(fileURLWithPath: "/tmp/a.png")), .data(Data([1]), name: "clip")])
        #expect(sub.jobs.allSatisfy { $0.fallbackDirectory == r.env.directories.downloads })
        #expect(r.module.rows.map(\.id) == sub.jobs.map(\.id))
    }

    @Test func handleDropEnqueuesOnlyAcceptedItemsAndReturns() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        await r.module.handleDrop(DropPayload(items: [png, .text("x"), .imageData(Data([9]), suggestedName: nil)]))
        let sub = try #require(r.runner.submissions.first)
        #expect(sub.jobs.map(\.source) == [.file(URL(fileURLWithPath: "/tmp/a.png")), .data(Data([9]), name: "Image")])
        #expect(r.module.batch?.isRunning == true)
        #expect(r.module.rows.map(\.name) == ["a.png", "Image"])
    }

    @Test func rowsGoFromWaitingToConvertingToDoneOrFailed() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert(["hero.png", "broken.jpg"].map { .file(URL(fileURLWithPath: "/tmp/\($0)")) })
        let sub = try #require(r.runner.submissions.first)
        let (hero, broken) = (sub.jobs[0], sub.jobs[1])
        func row(_ job: ConversionJob) -> ConvertRow? { m.rows.first { $0.id == job.id } }

        #expect(m.rows.map(\.state) == [.waiting, .waiting])
        #expect(row(hero)?.detail == "Waiting")
        #expect(m.heroRowID == nil)

        sub.events.yield(.started(hero))
        await eventually { row(hero)?.state == .converting(nil) }
        #expect(row(hero)?.detail == "Converting\u{2026}")
        #expect(m.heroRowID == hero.id)
        #expect(row(broken)?.state == .waiting)

        sub.events.yield(.fileProgress(hero, 0.4))
        await eventually { row(hero)?.state == .converting(0.4) }
        #expect(m.liveActivity?.leading == .progress(0.2))  // 0.4 of one file out of two

        sub.events.yield(.succeeded(hero, result(hero, input: 1_200_000, output: 264_000)))
        await eventually { row(hero)?.output != nil }
        #expect(row(hero)?.state == .done(output: URL(fileURLWithPath: "/out/hero.webp"), inputBytes: 1_200_000, outputBytes: 264_000))
        #expect(row(hero)?.detail == "1.2 MB \u{2192} 264 KB")
        #expect(row(hero)?.figure == "\u{2212}78%")
        #expect(row(hero)?.figureTint == .success)
        #expect(row(hero)?.name == "hero.png")
        #expect(m.heroRowID == nil)

        sub.events.yield(.started(broken))
        sub.events.yield(.failed(broken, .decodeFailed))
        await eventually { row(broken)?.isActive == false }
        #expect(row(broken)?.state == .failed("Couldn\u{2019}t read image"))
        #expect(row(broken)?.detail == "Couldn\u{2019}t read image")
        #expect(row(broken)?.figure == nil)
        #expect(row(broken)?.output == nil)
        // Order never changes as states change.
        #expect(m.rows.map(\.id) == [hero.id, broken.id])
    }

    @Test func grownFileReadsAsInformation() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert([.file(URL(fileURLWithPath: "/tmp/settings-panel.png"))])
        let sub = try #require(r.runner.submissions.last)
        sub.events.yield(.succeeded(sub.jobs[0], result(sub.jobs[0], input: 86_000, output: 91_000)))
        await eventually { m.batch?.isRunning == false }
        let row = try #require(m.rows.first)
        #expect(row.figure == "+6%")
        #expect(row.figureTint == .secondary)
        // Finished work, so a success checkmark; the growth itself is information.
        #expect(m.liveActivity?.leading == .symbol("checkmark.circle.fill", tint: .success))
        #expect(m.liveActivity?.trailing == .text("+6%", tint: .secondary))
        #expect(r.haptics.count == 1)
    }

    @Test func visibleWindowFollowsTheWork() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert((1...6).map { .file(URL(fileURLWithPath: "/tmp/f\($0).png")) })
        let sub = try #require(r.runner.submissions.first)
        #expect(m.visibleRows.map(\.name) == ["f1.png", "f2.png", "f3.png"])
        for job in sub.jobs.prefix(3) { sub.events.yield(.succeeded(job, result(job, input: 10, output: 5))) }
        sub.events.yield(.started(sub.jobs[3]))
        await eventually { m.batch?.completed == 3 && m.heroRowID == sub.jobs[3].id }
        #expect(m.visibleRows.map(\.name) == ["f3.png", "f4.png", "f5.png"])
        for job in sub.jobs.dropFirst(3) { sub.events.yield(.succeeded(job, result(job, input: 10, output: 5))) }
        await eventually { m.batch?.isRunning == false }
        #expect(m.visibleRows.map(\.name) == ["f4.png", "f5.png", "f6.png"])

        // A new batch goes on top; the older history stays, as it is less than the largest page holds.
        m.convert([.file(URL(fileURLWithPath: "/tmp/new.png"))])
        #expect(m.rows.map(\.name) == ["new.png", "f1.png", "f2.png", "f3.png", "f4.png", "f5.png", "f6.png"])
        #expect(m.visibleRows.map(\.name) == ["new.png", "f1.png", "f2.png"])

        // Another batch once that one is done: the seven older rows are still within `pageLimit`.
        let second = try #require(r.runner.submissions.last)
        second.events.yield(.succeeded(second.jobs[0], result(second.jobs[0], input: 10, output: 5)))
        await eventually { m.batch?.isRunning == false }
        m.convert([.file(URL(fileURLWithPath: "/tmp/newer.png"))])
        #expect(m.rows.map(\.name) == ["newer.png", "new.png", "f1.png", "f2.png", "f3.png", "f4.png", "f5.png", "f6.png"])
        #expect(m.visibleRows.map(\.name) == ["newer.png", "new.png", "f1.png"])
    }

    @Test func activityProgressesThenSummarisesAndExpires() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert(["a.png", "b.png", "c.png"].map { .file(URL(fileURLWithPath: "/tmp/\($0)")) })
        let sub = try #require(r.runner.submissions.first)
        var a = try #require(m.liveActivity)
        #expect(a.priority == .progress && a.leading == .progress(0) && a.trailing == .text("0/3") && a.expiresAt == nil)

        r.clock.now += 1
        sub.events.yield(.started(sub.jobs[0]))
        sub.events.yield(.succeeded(sub.jobs[0], result(sub.jobs[0], input: 1000, output: 200)))
        await eventually("1/3") { m.liveActivity?.trailing == .text("1/3") }
        a = try #require(m.liveActivity)
        #expect(a.leading == .progress(1.0 / 3))
        #expect(a.updatedAt == r.clock.now)
        #expect(r.env.shelf.added.count == 1)
        #expect(r.env.shelf.added.first?.urls == [URL(fileURLWithPath: "/out/a.webp")])
        #expect(r.env.shelf.added.first?.origin == .converted)

        sub.events.yield(.succeeded(sub.jobs[1], result(sub.jobs[1], input: 1000, output: 240)))
        await eventually("2/3") { m.liveActivity?.trailing == .text("2/3") }
        #expect(r.haptics.count == 0)

        r.clock.now += 1
        sub.events.yield(.succeeded(sub.jobs[2], result(sub.jobs[2], input: 2000, output: 440)))
        await eventually("done") { m.batch?.isRunning == false }
        a = try #require(m.liveActivity)
        #expect(a.leading == .symbol("checkmark.circle.fill", tint: .success))
        #expect(a.trailing == .text("\u{2212}78%", tint: .success))   // 880 of 4000 bytes
        #expect(a.expiresAt == r.clock.now.addingTimeInterval(4))
        #expect(a.id == "convert.batch")
        #expect(r.haptics.count == 1)
        #expect(r.env.shelf.added.count == 3)

        // The arbiter drops it at the expiry instant even before the module clears it.
        #expect(ActivityArbiter.select([a], now: r.clock.now.addingTimeInterval(3.9))?.id == a.id)
        #expect(ActivityArbiter.select([a], now: r.clock.now.addingTimeInterval(4)) == nil)

        r.gate.open()
        await eventually("cleared") { m.liveActivity == nil }
        #expect(m.batch == nil)
        #expect(m.rows.count == 3)
        #expect(m.headerTrailing == "WebP")
    }

    @Test func failuresWarn() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert([.file(URL(fileURLWithPath: "/tmp/x.png")), .file(URL(fileURLWithPath: "/tmp/y.png"))])
        var sub = try #require(r.runner.submissions.last)
        sub.events.yield(.failed(sub.jobs[0], .decodeFailed))
        sub.events.yield(.succeeded(sub.jobs[1], result(sub.jobs[1], input: 1000, output: 500)))
        await eventually { m.batch?.isRunning == false }
        #expect(m.liveActivity?.leading == .symbol("exclamationmark.triangle.fill", tint: .warning))
        #expect(m.liveActivity?.trailing == .text("\u{2212}50%", tint: .success))

        m.convert([.file(URL(fileURLWithPath: "/tmp/z.webp"))])
        #expect(m.batch?.total == 1)  // a finished batch is replaced, not extended
        sub = try #require(r.runner.submissions.last)
        sub.events.yield(.failed(sub.jobs[0], .alreadyWebP))
        await eventually { m.batch?.isRunning == false }
        #expect(m.liveActivity?.leading == .symbol("exclamationmark.triangle.fill", tint: .warning))
        #expect(m.liveActivity?.trailing == .text("Failed", tint: .warning))
        #expect(r.haptics.count == 1)  // not for the all-failed batch
    }

    @Test func dropsDuringABatchExtendIt() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert([.file(URL(fileURLWithPath: "/tmp/a.png"))])
        m.convert([.file(URL(fileURLWithPath: "/tmp/b.png")), .file(URL(fileURLWithPath: "/tmp/c.png"))])
        #expect(m.batch?.total == 3)
        #expect(m.liveActivity?.trailing == .text("0/3"))
        #expect(m.rows.map(\.name) == ["a.png", "b.png", "c.png"])
        let first = r.runner.submissions[0], second = r.runner.submissions[1]
        first.events.yield(.succeeded(first.jobs[0], result(first.jobs[0], input: 10, output: 5)))
        await eventually { m.batch?.completed == 1 }
        #expect(m.batch?.isRunning == true)
        #expect(m.liveActivity?.expiresAt == nil)
        for job in second.jobs { second.events.yield(.succeeded(job, result(job, input: 10, output: 5))) }
        await eventually { m.batch?.isRunning == false }
        #expect(m.liveActivity?.trailing == .text("\u{2212}50%", tint: .success))
    }

    // MARK: - Files carried by the finished activity

    func out(_ name: String) -> URL { URL(fileURLWithPath: "/out/\(name).webp") }

    @Test func finishedActivityCarriesSuccessfulOutputsInOrder() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert(["a.png", "bad.png", "c.png", "done.webp", "e.png"].map { .file(URL(fileURLWithPath: "/tmp/\($0)")) })
        let sub = try #require(r.runner.submissions.first)
        let j = sub.jobs
        // Finish out of order: the list still follows the batch.
        sub.events.yield(.succeeded(j[4], result(j[4], input: 10, output: 5)))
        sub.events.yield(.started(j[0]))
        await eventually { m.batch?.succeeded == 1 }
        #expect(m.liveActivity?.files == [])  // nothing mid-batch
        sub.events.yield(.failed(j[1], .decodeFailed))
        sub.events.yield(.succeeded(j[2], result(j[2], input: 10, output: 5)))
        sub.events.yield(.failed(j[3], .alreadyWebP))
        await eventually { m.batch?.completed == 4 }
        #expect(m.liveActivity?.files == [])
        sub.events.yield(.succeeded(j[0], result(j[0], input: 10, output: 5)))
        await eventually { m.batch?.isRunning == false }
        #expect(m.liveActivity?.files == [out("a"), out("c"), out("e")])
        #expect(m.liveActivity?.expiresAt == r.clock.now.addingTimeInterval(4))
    }

    @Test func allFailedCarriesNoFiles() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert([.file(URL(fileURLWithPath: "/tmp/x.png")), .file(URL(fileURLWithPath: "/tmp/y.webp"))])
        let sub = try #require(r.runner.submissions.first)
        sub.events.yield(.failed(sub.jobs[0], .incomplete))
        sub.events.yield(.failed(sub.jobs[1], .alreadyWebP))
        await eventually { m.batch?.isRunning == false }
        #expect(m.liveActivity?.trailing == .text("Failed", tint: .warning))
        #expect(m.liveActivity?.files == [])
    }

    @Test func mergedBatchCarriesEveryOutput() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        // A finished earlier batch does not leak into the next one.
        m.convert([.file(URL(fileURLWithPath: "/tmp/old.png"))])
        let old = try #require(r.runner.submissions.last)
        old.events.yield(.succeeded(old.jobs[0], result(old.jobs[0], input: 10, output: 5)))
        await eventually { m.batch?.isRunning == false }
        #expect(m.liveActivity?.files == [out("old")])

        m.convert([.file(URL(fileURLWithPath: "/tmp/a.png"))])
        m.convert([.file(URL(fileURLWithPath: "/tmp/b.png")), .file(URL(fileURLWithPath: "/tmp/c.png"))])
        let first = r.runner.submissions[1], second = r.runner.submissions[2]
        for job in second.jobs { second.events.yield(.succeeded(job, result(job, input: 10, output: 5))) }
        await eventually { m.batch?.completed == 2 }
        #expect(m.liveActivity?.files == [])
        first.events.yield(.succeeded(first.jobs[0], result(first.jobs[0], input: 10, output: 5)))
        await eventually { m.batch?.isRunning == false }
        #expect(m.liveActivity?.files == [out("a"), out("b"), out("c")])
    }

    @Test func missingOutputIsLeftOut() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        r.disk.missing = ["b.webp"]  // e.g. deleted before the batch finished
        m.convert(["a.png", "b.png"].map { .file(URL(fileURLWithPath: "/tmp/\($0)")) })
        let sub = try #require(r.runner.submissions.first)
        for job in sub.jobs { sub.events.yield(.succeeded(job, result(job, input: 10, output: 5))) }
        await eventually { m.batch?.isRunning == false }
        #expect(m.liveActivity?.files == [out("a")])
    }

    @Test func realOutputsAreCarried() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let module = ConvertModule(runner: ConversionQueue(maxConcurrent: 2), reveal: { _ in }, haptic: {})
        await module.start(env.context(for: .convert))
        let folder = env.root.appending(path: "Pictures", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = try TestImage.write(TestImage.solid(), to: folder.appending(path: "a.png"))
        let b = try TestImage.write(TestImage.solid(green: 1), to: folder.appending(path: "b.png"))
        module.convert([.file(a), .file(b)])
        await eventually("done") { module.batch?.isRunning == false }
        let files = try #require(module.liveActivity?.files)
        #expect(files.map(\.lastPathComponent) == ["a.webp", "b.webp"])
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func samplesCarryNoRealFiles() {
        #expect(ConvertModule.sample(.converting).liveActivity?.files == [])
        #expect(ConvertModule.sample(.done).liveActivity == nil)
    }

    @Test func stopCancelsWorkAndStartWorksAgain() async throws {
        let r = try await rig(); defer { r.env.cleanUp() }
        let m = r.module
        m.convert([.file(URL(fileURLWithPath: "/tmp/a.png")), .file(URL(fileURLWithPath: "/tmp/b.png"))])
        let first = try #require(r.runner.submissions.first)
        first.events.yield(.succeeded(first.jobs[0], result(first.jobs[0], input: 10, output: 5)))
        first.events.yield(.started(first.jobs[1]))
        await eventually { m.heroRowID == first.jobs[1].id }

        m.stop()
        await eventually("engine stream cancelled") { r.runner.terminations == 1 }
        #expect(m.liveActivity == nil && m.batch == nil)
        #expect(m.rows.map(\.name) == ["a.png"])  // finished rows stay, unfinished ones go
        #expect(m.inFlightSubmissions == 0)
        // Late events from the cancelled stream change nothing.
        first.events.yield(.succeeded(first.jobs[1], result(first.jobs[1], input: 10, output: 5)))
        try await Task.sleep(for: .milliseconds(30))
        #expect(m.rows.count == 1 && r.env.shelf.added.count == 1)
        m.stop()  // idempotent

        await m.start(r.env.context(for: .convert))
        m.convert([.file(URL(fileURLWithPath: "/tmp/c.png"))])
        let second = try #require(r.runner.submissions.last)
        #expect(second.jobs.first?.fallbackDirectory == r.env.directories.downloads)
        second.events.yield(.succeeded(second.jobs[0], result(second.jobs[0], input: 10, output: 5)))
        await eventually { m.batch?.isRunning == false }
        #expect(m.rows.map(\.name) == ["c.png", "a.png"])
        #expect(m.liveActivity?.trailing == .text("\u{2212}50%", tint: .success))
        #expect(r.env.shelf.added.count == 2)
    }

    @Test func stopCancelsARealEncode() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        // Stop is pressed from inside libwebp's first progress report, which is held until the cancellation reaches
        // the encode, so a small image is stopped mid-way for certain. The main queue, not Swift's pool, carries it to
        // the main actor: the held thread may be the pool's only one. The encode waits to begin until the card
        // shows the job, so the card is already listening for events when Stop ends its stream.
        let hold = EncodeHold()
        let (shown, show) = AsyncStream.makeStream(of: Void.self)
        let queue = ConversionQueue(maxConcurrent: 1, probes: .init(beforeEncode: { for await _ in shown { break } }, progress: hold.probe))
        let module = ConvertModule(runner: queue, reveal: { _ in }, haptic: {})
        hold.whenHeld { DispatchQueue.main.async { MainActor.assumeIsolated { module.stop() } } }
        await module.start(env.context(for: .convert))
        let folder = env.root.appending(path: "Pictures", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let src = try TestImage.write(EncodeHold.noise(side: 128), to: folder.appending(path: "noise.png"))
        module.convert([.file(src)])
        await eventually("job shown", timeout: .seconds(30)) { if case .converting = module.rows.first?.state { true } else { false } }
        show.yield()
        await eventually("encode held and released", timeout: .seconds(30)) { hold.outcome.isSettled }
        #expect(hold.outcome == .cancelledWhileHeld)
        let clock = ContinuousClock(), stoppedAt = clock.now
        while await queue.runningCount > 0, clock.now - stoppedAt < .seconds(30) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await queue.runningCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["noise.png"])
        #expect(env.shelf.added.isEmpty)
    }

    @Test func realConversionEndToEnd() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let module = ConvertModule(runner: ConversionQueue(maxConcurrent: 2), reveal: { _ in }, haptic: {})
        await module.start(env.context(for: .convert))
        let folder = env.root.appending(path: "Pictures", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let src = try TestImage.write(TestImage.solid(width: 64, height: 40), to: folder.appending(path: "hero.png"))
        let clip = TestImage.data(TestImage.solid(width: 8, height: 8, green: 1), type: .png)

        await module.handleDrop(DropPayload(items: [.file(src), .imageData(clip, suggestedName: "pasted.png")]))
        await eventually("batch done") { module.batch?.isRunning == false }
        let outputs = Set(env.shelf.added.flatMap(\.urls).map(\.standardizedFileURL))
        #expect(outputs == [folder.appending(path: "hero.webp").standardizedFileURL, env.directories.downloads.appending(path: "pasted.webp").standardizedFileURL])
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        await eventually("thumbnails") { module.rows.allSatisfy { $0.thumbnail != nil } }
        #expect(module.rows.map(\.name) == ["hero.png", "pasted.png"])
    }

    @Test func samplesShowTheThreeStates() {
        #expect(ConvertModule.sample(.empty).rows.isEmpty)
        let converting = ConvertModule.sample(.converting)
        #expect(converting.headerTrailing == "2/5")
        #expect(converting.visibleRows.map(\.detail) == ["1.2 MB \u{2192} 264 KB", "Converting\u{2026}", "Waiting"])
        #expect(converting.liveActivity?.trailing == .text("2/5"))
        let done = ConvertModule.sample(.done)
        #expect(done.headerTrailing == "WebP")
        #expect(done.visibleRows.compactMap(\.figure) == ["\u{2212}78%", "\u{2212}73%", "+6%"])
        #expect(done.liveActivity == nil)
    }

    // MARK: - Looking at the card

    @Test func snapshots() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "convert-snapshots-v2", directoryHint: .isDirectory)
        try ViewSnapshot.write(module: ConvertModule.sample(.empty), to: dir.appending(path: "1-empty.png"))
        try ViewSnapshot.write(module: ConvertModule.sample(.converting), to: dir.appending(path: "2-converting.png"))
        try ViewSnapshot.write(module: ConvertModule.sample(.done), to: dir.appending(path: "3-done-grown.png"))

        let r = try await rig(); defer { r.env.cleanUp() }
        r.module.convert(["Screenshot 2026-11-21 at 10.42.png", "broken.jpg", "spinner.png"].map { .file(URL(fileURLWithPath: "/tmp/\($0)")) })
        let sub = try #require(r.runner.submissions.last)
        sub.events.yield(.succeeded(sub.jobs[0], result(sub.jobs[0], input: 2_400_000, output: 310_000)))
        sub.events.yield(.failed(sub.jobs[1], .decodeFailed))
        sub.events.yield(.started(sub.jobs[2]))
        await eventually { r.module.heroRowID == sub.jobs[2].id }
        try ViewSnapshot.write(module: r.module, to: dir.appending(path: "4-failed-spinner.png"))
        sub.events.yield(.succeeded(sub.jobs[2], result(sub.jobs[2], input: 2_400_000, output: 2_400_000)))
        await eventually { r.module.batch?.isRunning == false }
        try ViewSnapshot.write(module: r.module, to: dir.appending(path: "5-failed-done.png"))
        r.module.setQuality(60)
        try ViewSnapshot.write(module: r.module, to: dir.appending(path: "6-header-quality.png"))
        r.module.showingOptions = true
        try ViewSnapshot.write(module: r.module, to: dir.appending(path: "7-options.png"))
        print("snapshots in \(dir.path)")
    }
}

/// Runs an action from inside libwebp's first progress report and holds that report until the encode's cancellation
/// lands (or thirty seconds pass), recording which came first.
final class EncodeHold: Sendable {
    enum Outcome: Equatable, Sendable {
        case notReached, holding, cancelledWhileHeld, timedOut
        var isSettled: Bool { self == .cancelledWhileHeld || self == .timedOut }
    }
    private let state = Mutex(Outcome.notReached)
    private let action = Mutex<(@Sendable () -> Void)?>(nil)
    var outcome: Outcome { state.withLock { $0 } }

    func whenHeld(_ action: @escaping @Sendable () -> Void) { self.action.withLock { $0 = action } }

    /// Reports above 0.1 come from libwebp (decoding is the first tenth); 1 is the conversion's own last report.
    var probe: @Sendable (Double, CancellationFlag) -> Void {
        { [self] fraction, flag in
            guard fraction > 0.1, fraction < 1 else { return }
            let first = state.withLock { s -> Bool in
                guard s == .notReached else { return false }
                s = .holding
                return true
            }
            guard first else { return }
            action.withLock { $0 }?()
            let clock = ContinuousClock(), started = clock.now
            while !flag.isCancelled, clock.now - started < .seconds(30) { usleep(200) }
            state.withLock { $0 = flag.isCancelled ? .cancelledWhileHeld : .timedOut }
        }
    }

    /// Opaque noise, which libwebp reports on in several steps even at this size.
    static func noise(side: Int) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        var seed: UInt64 = 42
        for i in bytes.indices { seed = seed &* 6364136223846793005 &+ 1; bytes[i] = UInt8(truncatingIfNeeded: seed >> 56) }
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }
}
