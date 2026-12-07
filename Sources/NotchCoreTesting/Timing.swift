import Foundation
import Synchronization

/// A sleep the test wakes by hand. Records every requested duration; cancellation ends the sleep at once.
public final class ManualSleeper: Sendable {
    private struct State {
        var requested: [Duration] = []
        var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
        var cancelledEarly: Set<UUID> = []
    }

    private let state = Mutex(State())

    public init() {}

    public var requested: [Duration] { state.withLock { $0.requested } }
    public var pending: Int { state.withLock { $0.waiters.count } }

    public func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { s -> Bool in
                    if s.cancelledEarly.remove(id) != nil { return true }
                    s.requested.append(duration)
                    s.waiters.append((id, continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let continuation = state.withLock { s -> CheckedContinuation<Void, any Error>? in
                if let index = s.waiters.firstIndex(where: { $0.id == id }) { return s.waiters.remove(at: index).continuation }
                s.cancelledEarly.insert(id)
                return nil
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// Ends the oldest sleep.
    public func wake() {
        let continuation = state.withLock { s in s.waiters.isEmpty ? nil : s.waiters.removeFirst().continuation }
        continuation?.resume()
    }
}

/// A clock the test moves by hand.
@MainActor
public final class TestClock {
    public var now = Date(timeIntervalSince1970: 1_772_359_200)  // 2026-03-01T10:00:00Z

    public init() {}

    public func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

/// Waits until the condition holds, or the time-out passes.
@MainActor
public func waitUntil(_ condition: () -> Bool, timeout: Duration = .seconds(15)) async {
    let clock = ContinuousClock(), end = clock.now + timeout
    while !condition(), clock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
}

/// Lets tasks that are ready run to their next suspension.
@MainActor
public func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(20))
}

/// A flag a test flips while a fake reads it, such as whether gh "exists".
public final class Installed: Sendable {
    private let state: Mutex<Bool>
    public init(_ on: Bool) { state = Mutex(on) }
    public var on: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}
