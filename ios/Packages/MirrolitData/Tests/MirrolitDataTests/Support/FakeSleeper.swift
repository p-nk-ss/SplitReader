import Foundation
import Synchronization

/// A hand-driven `sleep` for deadlines: every sleep waits until `fireAll` (the time passes) or its
/// task is cancelled (it then throws `CancellationError`). No test waits real time.
final class FakeSleeper: Sendable {
    private struct State {
        var nextID = 0
        var pending: [Int: CheckedContinuation<Void, any Error>] = [:]
        /// How long each sleep was asked for, by its id.
        var lengths: [Int: Duration] = [:]
        var cancelledBeforeWaiting: Set<Int> = []
        var durations: [Duration] = []
    }

    private let state = Mutex(State())
    private let began = AsyncStream<Duration>.makeStream()

    /// Yields each sleep's duration once it is waiting.
    var sleepsBegun: AsyncStream<Duration> { began.stream }

    /// Every duration asked for, in order.
    var durations: [Duration] { state.withLock { $0.durations } }

    /// Ends the waiting sleeps of `duration` as if it had passed.
    func fire(_ duration: Duration) {
        let due = state.withLock { state in
            let ids = state.pending.keys.filter { state.lengths[$0] == duration }
            return ids.compactMap { state.pending.removeValue(forKey: $0) }
        }
        due.forEach { $0.resume() }
    }

    /// Sleeps waiting now.
    var pendingCount: Int { state.withLock { $0.pending.count } }

    func sleep(_ duration: Duration) async throws {
        let id = state.withLock { state -> Int in
            state.nextID += 1
            state.durations.append(duration)
            state.lengths[state.nextID] = duration
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { state -> Bool in
                    if state.cancelledBeforeWaiting.remove(id) != nil { return true }
                    state.pending[id] = continuation
                    return false
                }
                if cancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    began.continuation.yield(duration)
                }
            }
        } onCancel: {
            let continuation = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                if let continuation = state.pending.removeValue(forKey: id) { return continuation }
                state.cancelledBeforeWaiting.insert(id)
                return nil
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// Ends every waiting sleep normally: the deadline has passed.
    func fireAll() {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            defer { state.pending = [:] }
            return Array(state.pending.values)
        }
        for continuation in waiting { continuation.resume() }
    }
}
