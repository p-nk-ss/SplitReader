import Foundation
import MirrolitCore
@testable import Mirrolit

/// An in-memory `ReadingSessionRepository` (after Data's `ReadingSessionRepositoryImpl`): `record`
/// stores the session with the next id; `observeSessions(since:)` lists the sessions with
/// startedAt >= since, ordered by startedAt, then id.
///
/// Every call is recorded in order when it arrives, before the gate. With `recordGate`, a record waits
/// for it; with `recordFailure`, a record throws it and stores nothing. A stream gets the current list
/// first, then each change to its list (Data's `removeDuplicates`: a record outside its window sends it
/// nothing); with `deferStreams` on when it is made, it yields nothing until `flush()`, which sends each
/// held stream its current list and lets it run on as any other. `finishStreams()` ends every open
/// stream by itself, as a read failure ends an observation.
final class FakeReadingSessionRepository: ReadingSessionRepository, @unchecked Sendable {
    enum Call: Equatable {
        case record(ReadingSession)
        case observe(since: Int64)
    }

    private struct Subscriber {
        let since: Int64
        let continuation: AsyncStream<[ReadingSession]>.Continuation
        var held: Bool
        /// The list it was sent last.
        var last: [ReadingSession]?
    }

    private let lock = NSLock()
    private var rows: [ReadingSession] = []
    private var made: [Call] = []
    private var nextId: Int64 = 1
    private var subscribers: [UUID: Subscriber] = [:]
    private var terminated = 0
    private var gate: Gate?
    private var failure: (any Error)?
    private var deferring = false

    var calls: [Call] { lock.withLock { made } }
    /// Every stored session, in the order recorded (ids given).
    var recorded: [ReadingSession] { lock.withLock { rows } }
    var recordGate: Gate? {
        get { lock.withLock { gate } }
        set { lock.withLock { gate = newValue } }
    }
    var recordFailure: (any Error)? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }
    /// Streams made while this is on yield nothing until `flush()`.
    var deferStreams: Bool {
        get { lock.withLock { deferring } }
        set { lock.withLock { deferring = newValue } }
    }
    /// How many streams have ended (cancelled or finished).
    var streamsTerminated: Int { lock.withLock { terminated } }

    /// Puts `sessions` in place of what is stored (their ids kept) and tells every stream.
    func seed(_ sessions: [ReadingSession]) {
        lock.withLock {
            rows = sessions
            nextId = (sessions.map(\.id).max() ?? 0) + 1
        }
        publish()
    }

    /// Sends every held stream its current list; from then on it gets every change.
    func flush() {
        let updates = lock.withLock { () -> [(AsyncStream<[ReadingSession]>.Continuation, [ReadingSession])] in
            var updates: [(AsyncStream<[ReadingSession]>.Continuation, [ReadingSession])] = []
            for (id, subscriber) in subscribers where subscriber.held {
                let current = list(since: subscriber.since)
                subscribers[id]?.held = false
                subscribers[id]?.last = current
                updates.append((subscriber.continuation, current))
            }
            return updates
        }
        updates.forEach { $0.0.yield($0.1) }
    }

    /// Ends every open stream now.
    func finishStreams() {
        let continuations = lock.withLock { subscribers.values.map(\.continuation) }
        continuations.forEach { $0.finish() }
    }

    func record(_ session: ReadingSession) async throws {
        let gate = lock.withLock { () -> Gate? in
            made.append(.record(session))
            return self.gate
        }
        if let gate { await gate.wait() }
        try lock.withLock {
            if let failure { throw failure }
            rows.append(ReadingSession(
                id: nextId, bookUri: session.bookUri, bookTitle: session.bookTitle, sourceLang: session.sourceLang,
                startedAt: session.startedAt, endedAt: session.endedAt, durationSeconds: session.durationSeconds,
                paragraphsRead: session.paragraphsRead))
            nextId += 1
        }
        publish()
    }

    func observeSessions(since: Int64) -> AsyncStream<[ReadingSession]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [ReadingSession].self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock {
                subscribers[id] = nil
                terminated += 1
            }
        }
        lock.withLock {
            made.append(.observe(since: since))
            let current = deferring ? nil : list(since: since)
            subscribers[id] = Subscriber(since: since, continuation: continuation, held: deferring, last: current)
            // Under the lock: a record on another thread cannot publish a newer list before this one.
            if let current { continuation.yield(current) }
        }
        return stream
    }

    /// The sessions since `since`, by startedAt, then id (Data's order). Called under the lock.
    private func list(since: Int64) -> [ReadingSession] {
        rows.filter { $0.startedAt >= since }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    /// Sends each stream that is not held its list, when it differs from the one it was sent last.
    private func publish() {
        let updates = lock.withLock { () -> [(AsyncStream<[ReadingSession]>.Continuation, [ReadingSession])] in
            var updates: [(AsyncStream<[ReadingSession]>.Continuation, [ReadingSession])] = []
            for (id, subscriber) in subscribers where !subscriber.held {
                let current = list(since: subscriber.since)
                guard current != subscriber.last else { continue }
                subscribers[id]?.last = current
                updates.append((subscriber.continuation, current))
            }
            return updates
        }
        updates.forEach { $0.0.yield($0.1) }
    }
}

/// A settable epoch-ms clock shared by the tracker and the use case in tests. With `stepPerRead`, every
/// read moves it on by that much after returning (a clock that is read later reads later).
final class ManualMillis: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64
    private var step: Int64 = 0

    var now: Int64 {
        get {
            lock.withLock {
                defer { value += step }
                return value
            }
        }
        set { lock.withLock { value = newValue } }
    }

    var stepPerRead: Int64 {
        get { lock.withLock { step } }
        set { lock.withLock { step = newValue } }
    }

    init(_ now: Int64) { value = now }
}

/// Background work whose `run` throws `CancellationError` before the body runs: the system's expiry
/// cutting the write.
struct ExpiringBackgroundWork: BackgroundWork {
    func run<T: Sendable>(_ name: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        throw CancellationError()
    }
}

/// Background work that logs "begin <name>" and waits at `gate` before it runs the body (the system's
/// background task begun late, as when the main actor is busy).
struct GatedBackgroundWork: BackgroundWork {
    let gate: Gate
    let log: EventLog

    func run<T: Sendable>(_ name: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        log.add("begin \(name)")
        await gate.wait()
        let value = try await body()
        log.add("end \(name)")
        return value
    }
}
