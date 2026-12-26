import Foundation
import MirrolitCoreTestSupport
import Synchronization

/// The task's result, or nil when it has none within `seconds` of real time. A safety net for tests
/// whose product code could leave a caller waiting for ever (a trait's time limit cannot free a
/// continuation that is never resumed): it elapses only when the code under test is broken.
func settled<T: Sendable, F: Error>(_ task: Task<T, F>, within seconds: Int = 5) async -> Result<T, F>? {
    let first = FirstAnswer<Result<T, F>?>()
    return await withCheckedContinuation { continuation in
        first.wait(continuation)
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            first.answer(nil)
        }
        // The safety net ends with the answer: no task is left asleep for its bound.
        Task { first.answer(await task.result); timer.cancel() }
    }
}

/// Resumes the one waiting continuation with the first answer; later answers are dropped.
private final class FirstAnswer<Value: Sendable>: Sendable {
    private let continuation = Mutex<CheckedContinuation<Value, Never>?>(nil)

    func wait(_ waiting: CheckedContinuation<Value, Never>) { continuation.withLock { $0 = waiting } }

    func answer(_ value: Value) { continuation.withLock { $0.take() }?.resume(returning: value) }
}

extension Optional {
    /// A settled task's value (nil when it failed or never settled).
    func value<T, F>() -> T? where Wrapped == Result<T, F> {
        guard case .success(let value)? = self else { return nil }
        return value
    }

    /// A settled task's error (nil when it returned or never settled).
    func error<T, F>() -> F? where Wrapped == Result<T, F> {
        guard case .failure(let error)? = self else { return nil }
        return error
    }
}

/// Returns once the calling task is cancelled, or after `seconds` of real time: a safety net that
/// elapses only when the code under test fails to cancel, so a broken test fails instead of hanging.
func untilCancelled(orAfter seconds: Int = 10) async {
    let gate = Gate()
    let waiting = Task { await gate.wait() }
    await withTaskCancellationHandler {
        _ = await settled(waiting, within: seconds)
    } onCancel: {
        gate.open()
    }
    gate.open()  // frees the waiter when the safety net elapsed first
}
