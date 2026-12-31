import Foundation
import MirrolitCore
import Synchronization

/// Sleeps for a duration: `Task.sleep` in the app, a hand-driven one in tests.
typealias DeadlineSleep = @Sendable (Duration) async throws -> Void

let taskSleep: DeadlineSleep = { try await Task.sleep(for: $0) }

/// A reply resumed at most once: whoever comes first (the answer, a cancellation, a deadline) resumes
/// the waiting caller; every later attempt finds it settled and does nothing.
final class OnceReply<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, any Error>?
        /// The outcome, when it came before the caller started waiting.
        var early: Result<T, any Error>?
        var settled = false
    }

    private let state = Mutex(State())

    var isSettled: Bool { state.withLock { $0.settled } }

    /// Called from inside `withChecked…Continuation`.
    func attach(_ continuation: CheckedContinuation<T, any Error>) {
        let early = state.withLock { state -> Result<T, any Error>? in
            if state.settled { return state.early }
            state.continuation = continuation
            return nil
        }
        if let early { continuation.resume(with: early) }
    }

    /// True when this call settled the reply.
    @discardableResult
    func resume(with result: Result<T, any Error>) -> Bool {
        let (won, continuation) = state.withLock { state -> (Bool, CheckedContinuation<T, any Error>?) in
            guard !state.settled else { return (false, nil) }
            state.settled = true
            if let continuation = state.continuation {
                state.continuation = nil
                return (true, continuation)
            }
            state.early = result
            return (true, nil)
        }
        continuation?.resume(with: result)
        return won
    }
}

/// `body`'s value, or nil when `limit` passes first or the caller is cancelled. A body that does not
/// return is left running; its late value is dropped.
func firstWithin<T: Sendable>(
    _ limit: Duration, sleep: @escaping DeadlineSleep, _ body: @escaping @Sendable () async -> T
) async -> T? {
    let reply = OnceReply<T?>()
    let work = Task { reply.resume(with: .success(await body())) }
    let timer = Task {
        guard (try? await sleep(limit)) != nil else { return }
        reply.resume(with: .success(nil))
    }
    defer {
        timer.cancel()
        work.cancel()
    }
    return try? await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { reply.attach($0) }
    } onCancel: {
        reply.resume(with: .success(nil))
    }
}

/// Owns every session of one kind (Apple's `TranslationSession` in the app, a fake in tests) and runs
/// translations on them one at a time, in the order asked. The sessions are locals of one serving
/// task and never leave it, so a `Session` need not be `Sendable` (Apple's is not, and its
/// `translate` is nonisolated: an actor could not call it on a session it stores).
///
/// - One session per key, made on first use, reused, dropped after any error.
/// - A caller cancelled is released at once with `CancellationError`; a job whose caller is gone is
///   skipped.
/// - A job still running `deadline` after it started releases its caller with
///   `SystemTranslationUnavailableError`; that serving task (and its sessions) is abandoned and a
///   fresh one serves the jobs after it.
final class SerialSessionQueue<Key: Hashable & Sendable, Session>: Sendable {
    private let core: SessionQueueCore<Key, Session>

    init(
        deadline: Duration,
        sleep: @escaping DeadlineSleep = taskSleep,
        make: @escaping @Sendable (Key) -> Session,
        run: @escaping @Sendable (Session, String) async throws -> String
    ) {
        core = SessionQueueCore(deadline: deadline, sleep: sleep, make: make, run: run)
        core.startServing()
    }

    deinit {
        core.finish()
    }

    /// The session's answer, or its error unchanged; `CancellationError` when the caller is
    /// cancelled; `SystemTranslationUnavailableError` past the deadline (`.timedOut`) or after `finish`.
    func perform(_ text: String, key: Key) async throws -> String {
        try await core.perform(text, key: key)
    }

    /// No more jobs are taken; those already queued are still served.
    func finish() {
        core.finish()
    }

    /// Jobs waiting to start (for tests).
    var queuedCount: Int { core.queuedCount }
}

private final class SessionQueueCore<Key: Hashable & Sendable, Session>: Sendable {
    private struct Job: Sendable {
        let text: String
        let key: Key
        let reply: OnceReply<String>
    }

    private struct State {
        var queue: [Job] = []
        /// The serving task waiting for a job.
        var waiter: CheckedContinuation<Job?, Never>?
        var finished = false
    }

    /// Who ends a running job: the serving task with its answer, or the deadline.
    private final class Claim: Sendable {
        private let taken = Mutex(false)

        func take() -> Bool {
            taken.withLock { taken in
                defer { taken = true }
                return !taken
            }
        }
    }

    private let state = Mutex(State())
    private let deadline: Duration
    private let sleep: DeadlineSleep
    private let make: @Sendable (Key) -> Session
    private let run: @Sendable (Session, String) async throws -> String

    init(
        deadline: Duration, sleep: @escaping DeadlineSleep,
        make: @escaping @Sendable (Key) -> Session,
        run: @escaping @Sendable (Session, String) async throws -> String
    ) {
        self.deadline = deadline
        self.sleep = sleep
        self.make = make
        self.run = run
    }

    var queuedCount: Int { state.withLock { $0.queue.count } }

    func startServing() {
        Task(priority: .userInitiated) { await self.serve() }
    }

    func perform(_ text: String, key: Key) async throws -> String {
        let reply = OnceReply<String>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                reply.attach(continuation)
                if !reply.isSettled { enqueue(Job(text: text, key: key, reply: reply)) }
            }
        } onCancel: {
            reply.resume(with: .failure(CancellationError()))
        }
    }

    func finish() {
        let waiter = state.withLock { state -> CheckedContinuation<Job?, Never>? in
            state.finished = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: nil)
    }

    private func enqueue(_ job: Job) {
        let (waiter, refused) = state.withLock { state -> (CheckedContinuation<Job?, Never>?, Bool) in
            if state.finished { return (nil, true) }
            if let waiter = state.waiter {
                state.waiter = nil
                return (waiter, false)
            }
            state.queue.append(job)
            return (nil, false)
        }
        if refused { job.reply.resume(with: .failure(SystemTranslationUnavailableError())) }
        waiter?.resume(returning: job)
    }

    /// The next job; nil once finished and nothing is queued.
    private func next() async -> Job? {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> Job?? in
                if !state.queue.isEmpty { return .some(state.queue.removeFirst()) }
                if state.finished { return .some(nil) }
                state.waiter = continuation
                return .none
            }
            if case .some(let job) = ready { continuation.resume(returning: job) }
        }
    }

    private func serve() async {
        var sessions: [Key: Session] = [:]
        while let job = await next() {
            if job.reply.isSettled { continue }  // its caller is gone
            let session = sessions[job.key] ?? make(job.key)
            sessions[job.key] = session
            let claim = Claim()
            let timer = Task(priority: .userInitiated) {
                guard (try? await sleep(deadline)) != nil, claim.take() else { return }
                job.reply.resume(with: .failure(SystemTranslationUnavailableError(.timedOut)))
                // This task stays inside `run`: a fresh one serves the queue from here.
                startServing()
            }
            let result: Result<String, any Error>
            do {
                result = .success(try await run(session, job.text))
            } catch {
                result = .failure(error)
            }
            timer.cancel()
            // Past the deadline this task was replaced: its answer and its sessions are dropped.
            guard claim.take() else { return }
            if case .failure = result { sessions[job.key] = nil }
            job.reply.resume(with: result)
        }
    }
}
