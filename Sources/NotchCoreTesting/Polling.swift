import Foundation

/// Polls `condition` on the main actor until it holds, and says whether it did.
///
/// It gives up only once `timeout` has passed *and* it has polled as often as `timeout` holds `interval`s. A deadline
/// alone is not enough: with the whole suite running in parallel on a runner with few cores, the main actor is held
/// off by a queue of other tests' work for as long as the timeout, so a poll can wake past the deadline with the
/// work it waits for queued just behind it. Counting polls means every poll, the last one too, is followed by
/// another sleep, which lets whatever was queued meanwhile run first. On an idle machine this takes the timeout, as
/// a plain deadline would; on a busy one it waits for as long as the machine is busy.
@MainActor
public func poll(
    every interval: Duration = .milliseconds(5), for timeout: Duration = .seconds(15), until condition: @MainActor () -> Bool
) async -> Bool {
    let clock = ContinuousClock(), deadline = clock.now + timeout
    let polls = max(1, Int((timeout / interval).rounded(.up)))
    var polled = 0
    while !condition() {
        // A cancelled sleep returns at once; polling on would only spin.
        if Task.isCancelled || (polled >= polls && clock.now >= deadline) { return false }
        try? await Task.sleep(for: interval)
        polled += 1
    }
    return true
}
