import Foundation
import MirrolitCoreTestSupport
import Synchronization
import Testing

/// Test support for stored-data streams (`ObservedValues` and the adapters built on it): the injected
/// pause, read and report logs, and bounded waits.

/// Every error reported, in order.
final class ReportLog: Sendable {
    private let recorded = Mutex<[any Error]>([])
    var errors: [any Error] { recorded.withLock { $0 } }
    func append(_ error: any Error) { recorded.withLock { $0.append(error) } }
}

/// Counts the reads a fetch attempted and the ones that returned.
final class ReadCounter: Sendable {
    private let counts = Mutex((attempts: 0, successes: 0))
    var attempts: Int { counts.withLock { $0.attempts } }
    var successes: Int { counts.withLock { $0.successes } }
    func attempted() { counts.withLock { $0.attempts += 1 } }
    func succeeded() { counts.withLock { $0.successes += 1 } }
}

/// An injected pause: records each duration asked and waits until `release()` (oldest first). A
/// cancelled pause throws at once (counted in `cancelled`), unless `ignoresCancellation`: then it waits
/// for `release()` and returns normally.
///
/// A duration is published in `requested` in the same critical section that registers its waiter, so
/// a `release()` made as soon as `requested` shows the pause always reaches it.
final class PauseRecorder: Sendable {
    private struct State {
        var requested: [Duration] = []
        var nextId = 0
        var waiting: [(id: Int, continuation: CheckedContinuation<Void, any Error>)] = []
        var cancelledIds: Set<Int> = []
        var returned = 0
    }

    private let state = Mutex(State())
    private let ignoresCancellation: Bool

    init(ignoresCancellation: Bool = false) { self.ignoresCancellation = ignoresCancellation }

    var requested: [Duration] { state.withLock { $0.requested } }
    var cancelled: Int { state.withLock { $0.cancelledIds.count } }
    var returned: Int { state.withLock { $0.returned } }

    func pause(_ duration: Duration) async throws {
        let id = state.withLock { state in
            state.nextId += 1
            return state.nextId
        }
        if ignoresCancellation {
            try await wait(id, duration)
        } else {
            try await withTaskCancellationHandler {
                try await wait(id, duration)
            } onCancel: {
                let continuation = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                    state.cancelledIds.insert(id)
                    guard let index = state.waiting.firstIndex(where: { $0.id == id }) else { return nil }
                    return state.waiting.remove(at: index).continuation
                }
                continuation?.resume(throwing: CancellationError())
            }
        }
        state.withLock { $0.returned += 1 }
    }

    private func wait(_ id: Int, _ duration: Duration) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let cancelledAlready = state.withLock { state in
                state.requested.append(duration)
                if !ignoresCancellation, state.cancelledIds.contains(id) { return true }
                state.waiting.append((id, continuation))
                return false
            }
            if cancelledAlready { continuation.resume(throwing: CancellationError()) }
        }
    }

    /// Ends the oldest pause still waiting, if any: it returns, or throws `error` when one is given.
    func release(throwing error: (any Error)? = nil) {
        let continuation = state.withLock { state in
            state.waiting.isEmpty ? nil : state.waiting.removeFirst().continuation
        }
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
    }
}

/// Waits until `condition` holds: the library's one bounded poll (`pollUntil`, 5 s, the condition
/// evaluated on the caller's actor). A timeout is recorded as an issue at the caller's line, with
/// `comment` when given. A poll never shows that something did NOT happen.
func waitUntil(
    _ comment: Comment? = nil,
    isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async {
    if await pollUntil(isolation: isolation, condition) { return }
    Issue.record(comment ?? "the condition never held", sourceLocation: sourceLocation)
}

/// A fixed pause of `duration` -- the one fixed pause of this target. It decides no rule: an absence
/// check ("it did not happen") follows a deterministic signal (a clock advanced, a gate opened, a
/// pause released, a marker through the same serial path, the task awaited), never this. It stands
/// only where real work must be given time before a positive check, or before an absence check
/// that has no signal without a production seam -- each such site says why in a comment ("no
/// signal: ..."); there a late forbidden effect can make the check pass wrongly, never fail a
/// correct test, so the pause is never shortened.
func settle(_ duration: Duration) async {
    try? await Task.sleep(for: duration)
}
