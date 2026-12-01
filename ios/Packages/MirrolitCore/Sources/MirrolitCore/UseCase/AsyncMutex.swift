import Foundation

/// Kotlin's `Mutex.withLock` for async code: one body at a time, in arrival order, the lock held
/// across the body's suspension points. An actor alone does not do this -- it is reentrant: at each
/// `await` inside one call, another call may run.
///
/// A waiter is not woken by cancellation: it gets the lock in its turn, and its body sees the
/// cancellation then.
final class AsyncMutex: @unchecked Sendable {
    private let state = NSLock() // guards `locked` and `waiters`; never held across a suspension
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func lock() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let acquired = state.withLock { () -> Bool in
                if locked {
                    waiters.append(waiter)
                    return false
                }
                locked = true
                return true
            }
            if acquired { waiter.resume() }
        }
    }

    /// Hands the lock to the next waiter, or frees it.
    private func unlock() {
        let next = state.withLock { () -> CheckedContinuation<Void, Never>? in
            if waiters.isEmpty {
                locked = false
                return nil
            }
            return waiters.removeFirst()
        }
        next?.resume()
    }

    /// Runs `body` alone, in the caller's isolation.
    func withLock<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        await lock()
        defer { unlock() }
        return try await body()
    }
}
