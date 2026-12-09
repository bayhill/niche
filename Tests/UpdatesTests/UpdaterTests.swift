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
    let changed = Mutex<Date?>(nil)
    let clash = Mutex<String?>(nil)
    let starts: Bool
    let log = URL(filePath: "/tmp/niche-tests/update.log")
    init(starts: Bool = true) { self.starts = starts }
    func launch() async -> Bool {
        launches.withLock { $0 += 1 }
        if starts { current.withLock { $0 = .running } }
        return starts
    }
    func status() -> UpdateRunStatus? { current.withLock { $0 } }
    func statusChanged() -> Date? { changed.withLock { $0 } }
    func clashedCommit() -> String? { clash.withLock { $0 } }
}

@MainActor
final class OpenedFiles {
    var urls: [URL] = []
    /// How often Settings › General was opened.
    var settings = 0
}

@MainActor
final class FakeClock {
    var now = Date(timeIntervalSince1970: 2_000_000_000)
    func advance(hours: Double) { now = now.addingTimeInterval(hours * 3600) }
}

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
    let clock = FakeClock()

    let wake: AsyncStream<Void>.Continuation
    let wakeStream: AsyncStream<Void>

    init() {
        (wakeStream, wake) = AsyncStream.makeStream(of: Void.self)
    }

    func makeUpdater(
        launcher: FakeLauncher? = nil, builtCommit: String? = nil, dailyCheck: Duration = .seconds(3600),
        updateTimeout: Duration = .seconds(3600), signedAdHoc: Bool = false
    ) -> Updater {
        let opened = self.opened
        let wakeStream = self.wakeStream
        let clock = self.clock
        return Updater(
            checker: checker, launcher: launcher ?? self.launcher, settings: settings, builtCommit: builtCommit, launchDelay: .zero,
            wakes: { wakeStream }, statusPoll: .milliseconds(10), dailyCheck: dailyCheck, updateTimeout: updateTimeout,
            now: { clock.now }, openFile: { url in opened.urls.append(url) },
            showSettings: { opened.settings += 1 }, signedAdHoc: signedAdHoc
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
        #expect(nudge?.isWorking == false, "news of an update breathes, asking for attention")
        #expect(nudge?.message == "Title m2, and 1 more")
        #expect(nudge?.actionTitle == "Review…", "it opens Settings, and builds nothing")

        updater.dismissNudge("updates.m2")
        #expect(updater.nudge == nil)
        await updater.check()
        #expect(updater.nudge == nil, "an answered update is not told again")
        #expect(updater.canUpdate, "Settings and the menu still offer it")

        checker.answer.withLock { $0 = Self.notice(["m3", "m2", "m1"]) }
        await updater.check()
        #expect(updater.nudge == nil, "at most one update nudge a day")
        #expect(updater.canUpdate)

        clock.advance(hours: 25)
        await updater.check()
        #expect(updater.nudge?.id == "updates.m3", "the same notice is looked at again a day later")
        #expect(updater.nudge?.title == "Niche has 3 updates")
        #expect(launcher.launches.withLock { $0 } == 0, "nothing runs without a click")
    }

    @Test func aBuildThatCannotUpdateIsNotNudgedAndHasNoButton() async {
        let updater = makeUpdater()
        checker.answer.withLock { $0 = Self.notice(["m1"], path: .builtWithChanges) }
        await updater.check()
        #expect(updater.notice?.path.reason == "Built with uncommitted changes; update it from your copy of the code.", "Settings says why")
        #expect(updater.nudge == nil, "the notch only tells about an update it can install")
        #expect(!updater.canUpdate)
        updater.update()
        #expect(updater.phase == .idle)
        #expect(launcher.launches.withLock { $0 } == 0)
    }

    /// One click beside the notch never builds and installs: it shows the update in Settings, where Update is.
    @Test func theNudgeOpensSettingsAndOnlyUpdateThereStartsTheUpdater() async throws {
        let updater = makeUpdater()
        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        await updater.check()
        updater.performNudgeAction("updates.m1")
        #expect(opened.settings == 1)
        #expect(updater.phase == .idle)
        #expect(updater.nudge == nil, "answered")
        #expect(updater.canUpdate, "Settings has the button")
        try await Task.sleep(for: .milliseconds(50))
        #expect(launcher.launches.withLock { $0 } == 0, "nothing was started")

        updater.performNudgeAction("updates.m1")
        #expect(opened.settings == 1, "a nudge that is gone does nothing")

        updater.update()
        guard case .updating = updater.phase else { Issue.record("not updating"); return }
        #expect(!updater.canUpdate, "one update at a time")
        #expect(updater.nudge?.id == "updates.updating.m1")
        #expect(updater.nudge?.actionTitle == nil)
        #expect(updater.nudge?.expiresAt != nil, "it does not hold the notch open for the whole build")
        #expect(updater.nudge?.isWorking == true, "its arrows turn round while the update runs")

        try await waitUntil { launcher.launches.withLock { $0 } == 1 }
        launcher.current.withLock { $0 = .failed }
        try await waitUntil { updater.phase == .failed }
        #expect(updater.nudge?.id == "updates.failed.m1")
        #expect(updater.nudge?.actionTitle == "Show Log")
        #expect(updater.canUpdate, "it can be tried again")
        updater.performNudgeAction("updates.failed.m1")
        #expect(opened.urls == [launcher.log])
        #expect(opened.settings == 1)
        #expect(updater.nudge == nil)

        // A newer merge starts afresh, told once the day since the nudge was answered has passed.
        checker.answer.withLock { $0 = Self.notice(["m2", "m1"]) }
        await updater.check()
        #expect(updater.phase == .idle)
        #expect(updater.nudge == nil)
        clock.advance(hours: 25)
        await updater.check()
        #expect(updater.nudge?.id == "updates.m2")
    }

    /// A copy with no signing identity can be updated, and is told what that costs: once, beside the update.
    @Test func aCopySignedAdHocIsToldWhatAnUpdateCostsBesideTheUpdate() async {
        let adHoc = makeUpdater(signedAdHoc: true)
        #expect(adHoc.signingNote == nil, "nothing to install, nothing to say")
        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        await adHoc.check()
        #expect(adHoc.canUpdate, "it is not held back")
        #expect(adHoc.signingNote == "After an update, macOS will ask for Niche's permissions again, and after each one while the keychain has no \"Niche Local Signing\" certificate.")
        #expect(adHoc.nudge?.message == "Title m1", "the notch says nothing about it")

        let signed = makeUpdater()
        await signed.check()
        #expect(signed.canUpdate)
        #expect(signed.signingNote == nil)

        checker.answer.withLock { $0 = Self.notice(["m1"], path: .builtWithChanges) }
        await adHoc.check()
        #expect(adHoc.signingNote == nil, "no Update, so nothing it could cost")
    }

    /// The branch and main change the same lines: Update fails the same way every time, so it is offered once.
    @Test func aClashIsShownAsAFailureAndUpdateIsNotOfferedAgainUntilANewBuild() async throws {
        let updater = makeUpdater(builtCommit: "build-1")
        checker.answer.withLock { $0 = Self.notice(["m1"], path: .withBranch) }
        await updater.check()
        #expect(updater.canUpdate)
        updater.update()
        try await waitUntil { launcher.launches.withLock { $0 } == 1 }
        launcher.clash.withLock { $0 = "build-1" }
        launcher.current.withLock { $0 = .clashed }
        try await waitUntil { updater.phase == .failed }
        #expect(updater.nudge?.id == "updates.failed.m1")
        #expect(updater.nudge?.actionTitle == "Show Log", "right after the click, the log is what helps")
        #expect(!updater.canUpdate, "trying again would end the same way")
        #expect(updater.notice?.path == .clashesWithMain)

        // Newer merges: Settings says why there is no Update, and the notch says nothing.
        clock.advance(hours: 25)
        checker.answer.withLock { $0 = Self.notice(["m2", "m1"], path: .withBranch) }
        await updater.check()
        #expect(updater.phase == .idle)
        #expect(!updater.canUpdate)
        #expect(updater.nudge == nil)
        #expect(updater.notice?.path.reason == "Your branch and main change the same lines. Merge main into your branch, then build again.")
        updater.update()
        #expect(launcher.launches.withLock { $0 } == 1)

        // Niche opened again, the same copy: still not offered.
        let reopened = makeUpdater(builtCommit: "build-1")
        await reopened.check()
        #expect(!reopened.canUpdate)
        #expect(reopened.nudge == nil)

        // A copy built from another commit starts afresh, as does this one once the updater's record is gone.
        let rebuilt = makeUpdater(builtCommit: "build-2")
        await rebuilt.check()
        #expect(rebuilt.canUpdate)
        #expect(rebuilt.notice?.path == .withBranch)
        launcher.clash.withLock { $0 = nil }
        await reopened.check()
        #expect(reopened.canUpdate)
    }

    /// A clash recorded for a branch that has since been merged: main has the build, so Update installs main.
    @Test func aClashDoesNotStopACopyMainNowHas() async {
        launcher.clash.withLock { $0 = "build-1" }
        let updater = makeUpdater(builtCommit: "build-1")
        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        await updater.check()
        #expect(updater.canUpdate)
    }

    @Test func anUpdateThatTakesTooLongIsAFailure() async throws {
        let updater = makeUpdater(updateTimeout: .milliseconds(50))
        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        await updater.check()
        updater.update()
        try await waitUntil { updater.phase == .failed }
    }

    @Test func aFailureThatReopenedNicheIsShownAndOutlivesTheFirstCheck() async throws {
        launcher.current.withLock { $0 = .failed }
        launcher.changed.withLock { [now = clock.now] in $0 = now.addingTimeInterval(-60) }
        checker.answer.withLock { $0 = Self.notice(["m1"]) }
        let updater = makeUpdater()
        updater.start()
        #expect(updater.phase == .failed)
        try await waitUntil { updater.notice != nil }
        #expect(updater.phase == .failed)
        #expect(updater.nudge?.id == "updates.failed.m1")
        updater.stop()
    }

    @Test func anOldFailureIsNotShownAgain() {
        launcher.current.withLock { $0 = .failed }
        launcher.changed.withLock { [now = clock.now] in $0 = now.addingTimeInterval(-3600) }
        let updater = makeUpdater()
        updater.start()
        #expect(updater.phase == .idle)
        updater.stop()
    }

    @Test func aMacThatNeverSleepsIsCheckedDaily() async throws {
        let updater = makeUpdater(dailyCheck: .milliseconds(50))
        updater.start()
        try await waitUntil { checker.calls.withLock { $0 } >= 3 }
        updater.stop()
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
        #expect(updater.lastQuiet?.line == "Could not check for updates.", "a check that failed does not read as up to date")

        checker.quiet.withLock { $0 = .buildNotInClone }
        await updater.check()
        #expect(updater.lastQuiet?.line == "The commit this copy was built from is no longer in your clone; build it again.")
        #expect(!updater.canUpdate, "a reason, and no Update button")
        #expect(updater.nudge == nil)

        checker.quiet.withLock { $0 = .cloneMissing(path: "~/Code/niche") }
        await updater.check()
        #expect(updater.lastQuiet?.line == "The copy of the code Niche was built from is no longer at ~/Code/niche; build Niche again from your clone.")
        #expect(updater.nudge == nil)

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
        #expect(updater.nudge == nil)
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
