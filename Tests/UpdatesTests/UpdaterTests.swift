import Foundation
import NotchCore
import Synchronization
import Testing
@testable import Updates

final class FakeCheck: UpdateChecking {
    let answer = Mutex<UpdateNotice?>(nil)
    /// Answered when `answer` is nil.
    let quiet = Mutex(UpdateCheckResult.upToDate)
    let calls = Mutex(0)
    func check() async -> UpdateCheckResult {
        calls.withLock { $0 += 1 }
        return answer.withLock { $0 }.map { .found($0) } ?? quiet.withLock { $0 }
    }
}

final class FakeLauncher: UpdateLaunching {
    let launches = Mutex(0)
    let current = Mutex<UpdateRunStatus?>(nil)
    let starts: Bool
    let log = URL(filePath: "/tmp/niche-tests/update.log")
    init(starts: Bool = true) { self.starts = starts }
    func launch() async -> Bool {
        launches.withLock { $0 += 1 }
        if starts { current.withLock { $0 = .running } }
        return starts
    }
    func status() -> UpdateRunStatus? { current.withLock { $0 } }
}

@MainActor
final class OpenedFiles { var urls: [URL] = [] }

@MainActor
@Suite("Updater")
struct UpdaterTests {
    static func notice(_ merges: [String], path: UpdatePath = .oneClick) -> UpdateNotice {
        UpdateNotice(
            mainCommit: merges.first ?? "main",
            merges: merges.map { Merge(commit: $0, mergedTip: "tip-\($0)", title: "Title \($0)") }, path: path
        )
    }

    let settings = SettingsStore.ephemeral()
    let checker = FakeCheck()
    let launcher = FakeLauncher()
    let opened = OpenedFiles()

    let wake: AsyncStream<Void>.Continuation
    let wakeStream: AsyncStream<Void>

    init() {
        (wakeStream, wake) = AsyncStream.makeStream(of: Void.self)
    }

    func makeUpdater(launcher: FakeLauncher? = nil) -> Updater {
        let opened = self.opened
        let wakeStream = self.wakeStream
        return Updater(
            checker: checker, launcher: launcher ?? self.launcher, settings: settings, launchDelay: .zero,
            wakes: { wakeStream }, statusPoll: .milliseconds(10), openFile: { url in opened.urls.append(url) }
        )
    }

    @Test func anUpdateIsToldOnceAndANewMergeIsNewsAgain() async {
        let updater = makeUpdater()
        checker.answer.withLock { $0 = Self.notice(["m2", "m1"]) }
        await updater.check()
        let nudge = updater.nudge
        #expect(nudge != nil)
        #expect(nudge?.id == "updates.m2")
        #expect(nudge?.module == Updater.source)
        #expect(nudge?.title == "Niche has 2 updates")
        #expect(nudge?.message == "Title m2, and 1 more")
        #expect(nudge?.actionTitle == "Update")

        updater.dismissNudge("updates.m2")
        #expect(updater.nudge == nil)
        await updater.check()
        #expect(updater.nudge == nil, "an answered update is not told again")
        #expect(updater.canUpdate, "Settings and the menu still offer it")

        checker.answer.withLock { $0 = Self.notice(["m3", "m2", "m1"]) }
        await updater.check()
        #expect(updater.nudge?.id == "updates.m3")
        #expect(updater.nudge?.title == "Niche has 3 updates")
        #expect(launcher.launches.withLock { $0 } == 0, "nothing runs without a click")
    }

    @Test func aBuildThatCannotUpdateIsToldWhyWithNoButton() async {
        let updater = makeUpdater()
        checker.answer.withLock { $0 = Self.notice(["m1"], path: .builtFromBranch) }
        await updater.check()
        #expect(updater.nudge?.title == "Niche has an update")
        #expect(updater.nudge?.message == "Built from a branch; update it from your copy of the code.")
        #expect(updater.nudge?.actionTitle == nil)
        #expect(!updater.canUpdate)
        updater.update()
        #expect(updater.phase == .idle)
        #expect(launcher.launches.withLock { $0 } == 0)
    }

    @Test func updateFromTheNudgeStartsTheUpdaterAndAFailureOffersTheLog() async throws {
        let updater = makeUpdater()
        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        await updater.check()
        updater.performNudgeAction("updates.m1")
        guard case .updating = updater.phase else { Issue.record("not updating"); return }
        #expect(!updater.canUpdate, "one update at a time")
        #expect(updater.nudge?.id == "updates.updating.m1")
        #expect(updater.nudge?.expiresAt != nil, "it does not hold the notch open for the whole build")

        try await waitUntil { launcher.launches.withLock { $0 } == 1 }
        launcher.current.withLock { $0 = .failed }
        try await waitUntil { updater.phase == .failed }
        #expect(updater.nudge?.id == "updates.failed.m1")
        #expect(updater.nudge?.actionTitle == "Show Log")
        #expect(updater.canUpdate, "it can be tried again")
        updater.performNudgeAction("updates.failed.m1")
        #expect(opened.urls == [launcher.log])
        #expect(updater.nudge == nil)

        // A newer merge starts afresh.
        checker.answer.withLock { $0 = Self.notice(["m2", "m1"]) }
        await updater.check()
        #expect(updater.phase == .idle)
        #expect(updater.nudge?.id == "updates.m2")
    }

    @Test func anUpdaterThatDoesNotStartIsAFailure() async throws {
        let updater = makeUpdater(launcher: FakeLauncher(starts: false))
        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        await updater.check()
        updater.update()
        try await waitUntil { updater.phase == .failed }
    }

    @Test func turningTheCheckOffClearsTheNoticeAndStopsChecking() async throws {
        let updater = makeUpdater()
        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        updater.start()
        try await waitUntil { updater.notice != nil }
        #expect(checker.calls.withLock { $0 } == 1)

        settings.set(UpdateSettings.check, false)
        try await waitUntil { updater.notice == nil }
        #expect(updater.nudge == nil)
        await updater.check()
        #expect(updater.notice == nil, "a check while off finds nothing to show")

        settings.set(UpdateSettings.check, true)
        try await waitUntil { updater.notice != nil }
        updater.stop()
    }

    @Test func checksOnLaunchAndAfterEachWakeAndNotInBetween() async throws {
        let updater = makeUpdater()
        updater.start()
        try await waitUntil { checker.calls.withLock { $0 } == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(checker.calls.withLock { $0 } == 1, "nothing polls between launch and a wake")

        wake.yield()
        try await waitUntil { checker.calls.withLock { $0 } == 2 }
        wake.yield()
        try await waitUntil { checker.calls.withLock { $0 } == 3 }
        updater.stop()
    }

    @Test func aQuietCheckSaysWhetherItLearntAnything() async {
        let updater = makeUpdater()
        #expect(updater.lastQuiet == nil)
        await updater.check()
        #expect(updater.lastQuiet == .upToDate)

        checker.quiet.withLock { $0 = .couldNotCheck }
        await updater.check()
        #expect(updater.lastQuiet == .couldNotCheck)

        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        await updater.check()
        #expect(updater.lastQuiet == nil, "a notice says it all")
        #expect(updater.notice != nil)
        #expect(!updater.isChecking)
    }

    @Test func checkNowChecksOnceAndNotWhileOff() async throws {
        let updater = makeUpdater()
        updater.checkNow()
        try await waitUntil { checker.calls.withLock { $0 } == 1 && !updater.isChecking }

        settings.set(UpdateSettings.check, false)
        updater.checkNow()
        try await Task.sleep(for: .milliseconds(50))
        #expect(checker.calls.withLock { $0 } == 1)
    }

    @Test func noLauncherMeansNoButton() async {
        let updater = Updater(checker: checker, launcher: nil, settings: settings)
        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        await updater.check()
        #expect(!updater.canUpdate)
    }

    @Test func titlesReadAsOneLine() {
        #expect(UpdateText.titles([]) == "")
        #expect(UpdateText.titles(Self.notice(["a"]).merges) == "Title a")
        #expect(UpdateText.titles(Self.notice(["a", "b", "c"]).merges) == "Title a, and 2 more")
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(30)
        while !condition() {
            guard Date.now < deadline else { Issue.record("timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
