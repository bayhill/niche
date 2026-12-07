@testable import NotchUI
import Synchronization
import Testing

/// A clock whose sleeps take no time: each moves its `now` on by the time asked for, after letting other work run.
private final class SteppingClock: Clock {
    typealias Instant = ContinuousClock.Instant
    private let current = Mutex(ContinuousClock.now)
    let start: Instant

    init() { start = current.withLock { $0 } }

    var now: Instant { current.withLock { $0 } }
    var minimumResolution: Duration { .zero }
    /// How long has passed since the clock was made.
    var elapsed: Duration { start.duration(to: now) }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        await Task.yield()
        try Task.checkCancellation()
        current.withLock { $0 = max($0, deadline) }
    }
}

/// The safety net under a held box (`HomeEditView`): a release that never reaches the gesture still ends it, once the
/// button has been up for `ButtonRelease.grace`.
@Suite("Button release")
@MainActor
struct ButtonReleaseTests {
    @Test func aButtonUpForTheGraceEndsTheGesture() async {
        let clock = SteppingClock()
        let released = await ButtonRelease.wait(isDown: { false }, clock: clock)
        #expect(released)
        #expect(clock.elapsed >= ButtonRelease.grace && clock.elapsed < ButtonRelease.grace + ButtonRelease.interval * 2)
    }

    /// Pressed again before the grace is out, the wait starts over from the next release.
    @Test func aPressWithinTheGraceStartsItOver() async {
        let clock = SteppingClock()
        let pressed = ButtonRelease.grace / 2
        let releasedAgain = pressed + ButtonRelease.interval * 3
        let released = await ButtonRelease.wait(isDown: {
            let elapsed = clock.elapsed
            return elapsed >= pressed && elapsed < releasedAgain
        }, clock: clock)
        #expect(released)
        #expect(clock.elapsed >= releasedAgain + ButtonRelease.grace)
    }

    /// While the button is down the wait goes on; cancelled (the gesture ended on its own), it ends without landing.
    @Test func aCancelledWaitDoesNotEndTheGesture() async {
        let clock = SteppingClock()
        // In a task of its own, which cancels itself: not the test's.
        let (released, checks) = await Task { @MainActor in
            var checks = 0
            let released = await ButtonRelease.wait(isDown: {
                checks += 1
                if checks == 20 { withUnsafeCurrentTask { $0?.cancel() } }
                return true
            }, clock: clock)
            return (released, checks)
        }.value
        #expect(!released)
        #expect(checks == 20)
    }

    @Test func aWaitCancelledWhileTheButtonIsUpDoesNotEndTheGestureEither() async {
        let clock = SteppingClock()
        let released = await Task { @MainActor in
            var checks = 0
            return await ButtonRelease.wait(isDown: {
                checks += 1
                if checks == 3 { withUnsafeCurrentTask { $0?.cancel() } }
                return false
            }, clock: clock)
        }.value
        #expect(!released && clock.elapsed < ButtonRelease.grace)
    }
}
