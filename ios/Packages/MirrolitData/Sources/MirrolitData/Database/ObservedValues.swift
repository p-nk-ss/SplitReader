import Foundation
import GRDB
import Synchronization

/// A stored-data stream that never ends by itself: a GRDB observation wrapped in an `AsyncStream`
/// that, after a failed read, pauses and observes again. The stream ends only when its consumer stops
/// (the iterating task is cancelled or the stream is dropped).
///
/// The policy, one place for every adapter:
/// 1. The consumer stopping cancels the current observation, ends a running pause at once (the pause
///    must honour cancellation, as `Task.sleep` does) and prevents any later observation, also when it
///    stops between a failure and its pause.
/// 2. A failed read yields nothing (the consumer keeps its last value), then the stream pauses and
///    observes again. The pause is `nextPause(after:)` the restarts since the last successful read:
///    2 s, doubled after each restart that read nothing, at most 60 s, back to 2 s after a read.
///    Nothing is observed before the pause returns.
/// 3. A value equal to the last delivered one is not delivered, compared across restarts too (the
///    first value of a restarted observation is usually the value from before the failure).
/// 4. One report per outage: the first failure is reported; the next report comes only after a
///    successful read and a new failure.
/// 5. A failure before the first value delivers nothing: the consumer keeps waiting.
///
/// An outage ends at a successful read, whether or not its value is delivered (rule 3): a restart
/// that reads the value from before the failure has healed, so the next failure pauses 2 s and is
/// reported again.
///
/// GRDB's own cancellation never reaches `onError`, so every error reported is a real read failure.
enum ObservedValues {
    /// The values `fetch` reads from `writer`, observed again after every failed read.
    ///
    /// - Parameters:
    ///   - queueLabel: the label of the private serial queue the observation delivers on (one queue per
    ///     stream, kept across restarts).
    ///   - bufferingPolicy: what the stream keeps for a slow consumer.
    ///   - pause: waits between a failed read and the next observation; must throw (or return) at once
    ///     when its task is cancelled. Any other throw ends only that pause: the stream observes again.
    ///     A pause that ends at once while reads keep failing -- one that returns at once or one that
    ///     always throws at once -- is a busy loop (failure, pause, observation, failure …): tests
    ///     inject a pause they release, never `{ _ in }` with a failing read.
    ///   - report: called with the error once per outage, on the private queue.
    static func stream<Value: Equatable & Sendable>(
        in writer: any DatabaseWriter,
        queueLabel: String,
        bufferingPolicy: AsyncStream<Value>.Continuation.BufferingPolicy = .unbounded,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        report: @escaping @Sendable (any Error) -> Void,
        fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: bufferingPolicy)
        let observer = Observer(
            writer: writer, queue: DispatchQueue(label: queueLabel), continuation: continuation,
            pause: pause, report: report, fetch: fetch)
        continuation.onTermination = { _ in observer.stop() }
        observer.observe()
        return stream
    }

    /// The pause after `restarts` restarts that read nothing since the last successful read:
    /// 2, 4, 8, 16, 32, 60, 60 … seconds.
    static func nextPause(after restarts: Int) -> Duration {
        // The doubling stops at 2 << 5 = 64 s, so the 60 s cap below is the only cap.
        let doublings = min(max(0, restarts), 5)
        return .seconds(min(60, 2 << doublings))
    }
}

/// One stream's observations, one at a time. Its state is shared by the private queue (GRDB's
/// callbacks), the pause task and `onTermination`, so it lives behind one lock. Every observation has
/// a generation; a callback from an observation that is no longer current is ignored.
private final class Observer<Value: Equatable & Sendable>: Sendable {
    private struct State {
        var stopped = false
        var generation = 0
        var cancellable: AnyDatabaseCancellable?
        var pauseTask: Task<Void, Never>?
        var restartsWithoutRead = 0
        var outageReported = false
        var lastDelivered: Value?
    }

    private let state = Mutex(State())
    private let writer: any DatabaseWriter
    private let queue: DispatchQueue
    private let continuation: AsyncStream<Value>.Continuation
    private let pause: @Sendable (Duration) async throws -> Void
    private let report: @Sendable (any Error) -> Void
    private let fetch: @Sendable (Database) throws -> Value

    init(
        writer: any DatabaseWriter, queue: DispatchQueue, continuation: AsyncStream<Value>.Continuation,
        pause: @escaping @Sendable (Duration) async throws -> Void,
        report: @escaping @Sendable (any Error) -> Void,
        fetch: @escaping @Sendable (Database) throws -> Value
    ) {
        self.writer = writer
        self.queue = queue
        self.continuation = continuation
        self.pause = pause
        self.report = report
        self.fetch = fetch
    }

    /// Starts an observation, unless the consumer has stopped. Started outside the lock; an
    /// observation that is stale by the time it is stored (the consumer stopped meanwhile) is cancelled.
    func observe() {
        guard let generation = state.withLock({ $0.stopped ? nil : $0.generation }) else { return }
        let cancellable = ValueObservation.tracking(fetch).start(
            in: writer,
            scheduling: .async(onQueue: queue),
            onError: { self.failed($0, generation: generation) },
            onChange: { self.changed($0, generation: generation) })
        let stale = state.withLock { state in
            guard !state.stopped, state.generation == generation else { return true }
            state.cancellable = cancellable
            return false
        }
        if stale { cancellable.cancel() }
    }

    /// Yielded outside the lock (the lock is shared with `onTermination`); every callback of one
    /// stream runs on its one serial queue, so the order is kept, and a yield after the consumer
    /// stopped is a no-op on the finished stream.
    private func changed(_ value: Value, generation: Int) {
        let deliver = state.withLock { state -> Bool in
            guard !state.stopped, state.generation == generation else { return false }
            state.restartsWithoutRead = 0
            state.outageReported = false
            guard value != state.lastDelivered else { return false }
            state.lastDelivered = value
            return true
        }
        if deliver { continuation.yield(value) }
    }

    /// The observation is over (GRDB stops it after an error). Reported outside the lock; the pause
    /// task is created only if the consumer has not stopped meanwhile.
    private func failed(_ error: any Error, generation: Int) {
        let outcome = state.withLock { state -> (reportIt: Bool, delay: Duration)? in
            guard !state.stopped, state.generation == generation else { return nil }
            state.generation += 1
            state.cancellable = nil
            let reportIt = !state.outageReported
            state.outageReported = true
            let delay = ObservedValues.nextPause(after: state.restartsWithoutRead)
            state.restartsWithoutRead += 1
            return (reportIt, delay)
        }
        guard let outcome else { return }
        if outcome.reportIt { report(error) }
        state.withLock { state in
            guard !state.stopped else { return }
            state.pauseTask = Task { await self.restart(after: outcome.delay) }
        }
    }

    /// A pause that throws because the consumer stopped (its task cancelled) observes nothing again;
    /// one that throws anything else while the consumer is there ends only the pause (so a pause that
    /// always throws at once is as much a busy loop as one that returns at once).
    private func restart(after delay: Duration) async {
        do { try await pause(delay) } catch { if Task.isCancelled { return } }
        let go = state.withLock { state in
            state.pauseTask = nil
            return !state.stopped
        }
        if go { observe() }
    }

    /// The consumer stopped: the current observation and a running pause are cancelled, and no
    /// observation starts again.
    func stop() {
        let (cancellable, pauseTask) = state.withLock { state in
            state.stopped = true
            state.generation += 1
            defer {
                state.cancellable = nil
                state.pauseTask = nil
            }
            return (state.cancellable, state.pauseTask)
        }
        cancellable?.cancel()
        pauseTask?.cancel()
    }
}
