import Foundation
import NotchCoreTesting
import Testing

@MainActor @Suite struct PollingTests {
    /// What CI's few cores do to the main actor: it is held off for longer than the whole timeout, and the poll wakes
    /// past the deadline with the work it waits for queued just behind it. That work must still get its turn.
    @Test func aMainActorHeldPastTheDeadlineStillLetsTheQueuedWorkRun() async {
        var done = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(20))
            done = true
        }
        // Lets the poll's first sleep start before the work's, so its wake-up is queued first.
        let blocker = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(10))
            usleep(400_000)
        }
        #expect(await poll(every: .milliseconds(5), for: .milliseconds(100)) { done })
        await blocker.value
    }

    @Test func givesUpWhenTheConditionNeverHolds() async {
        let clock = ContinuousClock(), started = clock.now
        #expect(await !poll(every: .milliseconds(5), for: .milliseconds(60)) { false })
        #expect(clock.now - started >= .milliseconds(60))
    }

    @Test func returnsAtOnceWhenTheConditionHolds() async {
        #expect(await poll(for: .seconds(60)) { true })
    }
}
