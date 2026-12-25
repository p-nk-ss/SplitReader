import Foundation
import GRDB
import Synchronization
import Testing
@testable import MirrolitData

/// `ObservedValues`: the spec's five rules (docs: the list-streams design of 2026-12-25), each on a
/// real GRDB database. A read is failed by replacing `items` with a table the query cannot read, and
/// healed by re-creating it. The pause is a `PauseRecorder`: nothing waits on the wall clock for the
/// policy. Waits for a real observation poll a condition, bounded; an absence ("nothing more happens")
/// is checked after `settle()`, a short bounded wait.
struct ObservedValuesTests {
    enum Engine: String, CustomTestStringConvertible, CaseIterable, Sendable {
        case queue, pool
        var testDescription: String { rawValue }

        func open(in root: URL) throws -> any DatabaseWriter {
            switch self {
            case .queue: try DatabaseQueue()
            case .pool: try DatabasePool(path: root.appendingPathComponent("observed.sqlite").path)
            }
        }
    }

    /// One stream over `items`, with its pause, reports and read counts.
    final class Harness: Sendable {
        let writer: any DatabaseWriter
        let pauses: PauseRecorder
        let reads = ReadCounter()
        let reports = ReportLog()
        let collector: StreamCollector<[String]>

        init(
            _ writer: any DatabaseWriter, pauses: PauseRecorder = PauseRecorder(),
            report: (@Sendable (any Error) -> Void)? = nil
        ) {
            self.writer = writer
            self.pauses = pauses
            let reads = reads, reports = reports
            let stream = ObservedValues.stream(
                in: writer, queueLabel: "ObservedValuesTests",
                pause: { try await pauses.pause($0) },
                report: { error in
                    reports.append(error)
                    report?(error)
                },
                fetch: { db in
                    reads.attempted()
                    let names = try String.fetchAll(db, sql: "SELECT name FROM items ORDER BY rowid")
                    reads.succeeded()
                    return names
                })
            collector = StreamCollector(stream)
        }

        var values: [[String]] { collector.values }
        var reportCount: Int { reports.errors.count }

        func insert(_ name: String) throws {
            try writer.write { db in try db.execute(sql: "INSERT INTO items (name) VALUES (?)", arguments: [name]) }
        }

        /// The query no longer runs: `items` comes back without its column.
        func breakTable() throws {
            try writer.write { db in
                try db.execute(sql: "DROP TABLE items")
                try db.execute(sql: "CREATE TABLE items (other TEXT)")
                try db.execute(sql: "INSERT INTO items (other) VALUES ('x')")
            }
        }

        /// `items` readable again, holding `names`.
        func heal(_ names: [String]) throws {
            try writer.write { db in
                try db.execute(sql: "DROP TABLE IF EXISTS items")
                try db.execute(sql: "CREATE TABLE items (name TEXT NOT NULL)")
                for name in names {
                    try db.execute(sql: "INSERT INTO items (name) VALUES (?)", arguments: [name])
                }
            }
        }
    }

    private func withHarness(
        _ engine: Engine, initial: [String]? = ["a"], report: (@Sendable (any Error) -> Void)? = nil,
        _ body: (Harness) async throws -> Void
    ) async throws {
        try await withTempDir { root in
            let writer = try engine.open(in: root)
            try await writer.write { db in
                if let initial {
                    try db.execute(sql: "CREATE TABLE items (name TEXT NOT NULL)")
                    for name in initial {
                        try db.execute(sql: "INSERT INTO items (name) VALUES (?)", arguments: [name])
                    }
                } else {
                    try db.execute(sql: "CREATE TABLE items (other TEXT)")
                }
            }
            let harness = Harness(writer, report: report)
            defer { harness.collector.stop() }
            try await body(harness)
        }
    }

    // MARK: The pause

    @Test("nextPause: 2, 4, 8, 16, 32, 60, 60 seconds, and 60 for any later restart")
    func nextPauseSequence() {
        #expect((0...6).map { ObservedValues.nextPause(after: $0) }
            == [2, 4, 8, 16, 32, 60, 60].map { Duration.seconds($0) })
        #expect(ObservedValues.nextPause(after: 100) == .seconds(60))
        #expect(ObservedValues.nextPause(after: Int.max) == .seconds(60))
    }

    // MARK: Rule 1 — the stream ends only when the consumer stops

    /// On the queue a live observation re-reads inside the write that changed the table, so a read
    /// count unchanged after the write proves the observation is gone.
    @Test("the consumer stopping ends the stream and cancels the observation")
    func consumerStopCancelsObservation() async throws {
        try await withHarness(.queue) { h in
            await h.collector.waitFor(count: 1)
            h.collector.stop()
            await h.collector.waitForEnd()
            let before = h.reads.attempts

            try h.insert("b")

            #expect(h.reads.attempts == before)
        }
    }

    @Test("dropping the stream cancels the observation")
    func droppedStreamCancelsObservation() async throws {
        let writer = try DatabaseQueue()
        try await writer.write { db in try db.execute(sql: "CREATE TABLE items (name TEXT NOT NULL)") }
        let reads = ReadCounter()
        do {
            let stream = ObservedValues.stream(
                in: writer, queueLabel: "ObservedValuesTests", pause: { _ in }, report: { _ in },
                fetch: { db in
                    reads.attempted()
                    return try String.fetchAll(db, sql: "SELECT name FROM items")
                })
            await waitUntil { reads.attempts == 1 }
            _ = stream
        }
        try await writer.write { db in try db.execute(sql: "INSERT INTO items (name) VALUES ('b')") }
        #expect(reads.attempts == 1)
    }

    @Test("the consumer stopping during a pause ends the pause at once, and nothing is observed again",
          arguments: Engine.allCases)
    func consumerStopDuringPause(engine: Engine) async throws {
        try await withHarness(engine) { h in
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 1 }
            try h.heal(["b"])
            let before = h.reads.attempts

            h.collector.stop()

            await waitUntil { h.pauses.cancelled == 1 }
            #expect(h.pauses.cancelled == 1)
            h.pauses.release()
            await settle()
            #expect(h.reads.attempts == before)
            #expect(h.pauses.requested.count == 1)
            #expect(h.values == [["a"]])
        }
    }

    /// A pause that does not throw on cancellation: the stream still observes nothing once its
    /// consumer stopped.
    @Test("a pause that returns after the consumer stopped observes nothing again")
    func pauseReturningAfterStop() async throws {
        try await withTempDir { root in
            let writer = try Engine.queue.open(in: root)
            try await writer.write { db in
                try db.execute(sql: "CREATE TABLE items (name TEXT NOT NULL)")
                try db.execute(sql: "INSERT INTO items (name) VALUES ('a')")
            }
            let h = Harness(writer, pauses: PauseRecorder(ignoresCancellation: true))
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 1 }
            try h.heal(["b"])
            let before = h.reads.attempts
            h.collector.stop()
            await h.collector.waitForEnd()

            h.pauses.release()

            await waitUntil { h.pauses.returned == 1 }
            await settle()
            #expect(h.reads.attempts == before)
            #expect(h.pauses.requested.count == 1)
        }
    }

    /// The report blocks the private queue, so the consumer stops after the failure was handled and
    /// before its pause began.
    @Test("the consumer stopping between a failure and its pause: no pause, nothing observed again")
    func consumerStopBetweenFailureAndPause() async throws {
        let reported = Mutex(false)
        let gate = DispatchSemaphore(value: 0)
        try await withHarness(.queue, report: { _ in
            reported.withLock { $0 = true }
            gate.wait()
        }) { h in
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            await waitUntil { reported.withLock { $0 } }
            h.collector.stop()
            await h.collector.waitForEnd()
            let before = h.reads.attempts

            gate.signal()

            await settle()
            #expect(h.pauses.requested.isEmpty)
            #expect(h.reads.attempts == before)
        }
    }

    // MARK: Rule 2 — a failed read pauses, then observes again

    @Test("a failed read yields nothing, pauses 2 s, observes again, and later writes arrive",
          arguments: Engine.allCases)
    func failedReadObservesAgain(engine: Engine) async throws {
        try await withHarness(engine) { h in
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 1 }
            #expect(h.pauses.requested == [.seconds(2)])
            #expect(h.values == [["a"]])
            #expect(!h.collector.finished)

            try h.heal(["b"])
            h.pauses.release()
            await h.collector.waitFor(count: 2)
            try h.insert("c")
            await h.collector.waitFor(count: 3)

            #expect(h.values == [["a"], ["b"], ["b", "c"]])
        }
    }

    @Test("nothing is observed before the pause returns")
    func noRestartBeforePauseReturns() async throws {
        try await withHarness(.pool) { h in
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 1 }
            try h.heal(["b"])
            let before = h.reads.attempts

            await settle()
            #expect(h.reads.attempts == before)
            #expect(h.values == [["a"]])

            h.pauses.release()
            await h.collector.waitFor(count: 2)
            #expect(h.values == [["a"], ["b"]])
        }
    }

    @Test("the pauses are 2, 4, 8, 16, 32, 60, 60 s while nothing is read, back to 2 s after a value",
          arguments: Engine.allCases)
    func pausesGrowThenReset(engine: Engine) async throws {
        try await withHarness(engine) { h in
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            for n in 1...7 {
                await waitUntil { h.pauses.requested.count == n }
                if n < 7 { h.pauses.release() }
            }
            #expect(h.pauses.requested == [2, 4, 8, 16, 32, 60, 60].map { Duration.seconds($0) })
            #expect(h.values == [["a"]])

            try h.heal(["b"])
            h.pauses.release()
            await h.collector.waitFor(count: 2)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 8 }

            #expect(h.pauses.requested.last == .seconds(2))
        }
    }

    // MARK: Rule 3 — a value equal to the last delivered one is not delivered

    @Test("a restart's first value equal to the last delivered one is not delivered; later ones are",
          arguments: Engine.allCases)
    func equalValueAfterRestartNotDelivered(engine: Engine) async throws {
        try await withHarness(engine) { h in
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 1 }
            try h.heal(["a"])
            let before = h.reads.successes

            h.pauses.release()
            await waitUntil { h.reads.successes > before }
            try h.insert("b")
            await h.collector.waitFor(count: 2)

            #expect(h.values == [["a"], ["a", "b"]])
        }
    }

    /// The builder's reading of "an outage": it ends at a successful read even when the value read is
    /// the one from before the failure (and so is not delivered).
    @Test("a restart that reads the last delivered value ends the outage: the next failure reports, pause 2 s")
    func equalValueAfterRestartEndsOutage() async throws {
        try await withHarness(.queue) { h in
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 1 }
            try h.heal(["a"])
            let before = h.reads.successes
            h.pauses.release()
            await waitUntil { h.reads.successes > before }

            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 2 }

            #expect(h.pauses.requested == [.seconds(2), .seconds(2)])
            #expect(h.reportCount == 2)
            #expect(h.values == [["a"]])
        }
    }

    // MARK: Rule 4 — one report per outage

    @Test("one report per outage, a second outage reports again", arguments: Engine.allCases)
    func oneReportPerOutage(engine: Engine) async throws {
        try await withHarness(engine) { h in
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 1 }
            #expect(h.reportCount == 1)
            #expect(h.reports.errors.first is DatabaseError)

            h.pauses.release()
            await waitUntil { h.pauses.requested.count == 2 }
            h.pauses.release()
            await waitUntil { h.pauses.requested.count == 3 }
            #expect(h.reportCount == 1)

            try h.heal(["b"])
            h.pauses.release()
            await h.collector.waitFor(count: 2)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 4 }

            #expect(h.reportCount == 2)
        }
    }

    // MARK: Rule 5 — a failure before the first value delivers nothing

    @Test("a failure before the first value delivers nothing; the first value arrives after healing",
          arguments: Engine.allCases)
    func failureBeforeFirstValue(engine: Engine) async throws {
        try await withHarness(engine, initial: nil) { h in
            await waitUntil { h.pauses.requested.count == 1 }
            #expect(!h.collector.finished)
            #expect(h.reportCount == 1)

            try h.heal(["a"])
            h.pauses.release()
            await h.collector.waitFor(count: 1)

            #expect(h.values == [["a"]])
        }
    }
}

// MARK: Support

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
final class PauseRecorder: Sendable {
    private struct State {
        var requested: [Duration] = []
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
            state.requested.append(duration)
            return state.requested.count
        }
        if ignoresCancellation {
            try await wait(id)
        } else {
            try await withTaskCancellationHandler {
                try await wait(id)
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

    private func wait(_ id: Int) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let cancelledAlready = state.withLock { state in
                if !ignoresCancellation, state.cancelledIds.contains(id) { return true }
                state.waiting.append((id, continuation))
                return false
            }
            if cancelledAlready { continuation.resume(throwing: CancellationError()) }
        }
    }

    /// Ends the oldest pause still waiting, if any.
    func release() {
        let continuation = state.withLock { state in
            state.waiting.isEmpty ? nil : state.waiting.removeFirst().continuation
        }
        continuation?.resume()
    }
}

/// Polls `condition` (bounded, about 5 s); a timeout is recorded.
private func waitUntil(
    sourceLocation: SourceLocation = #_sourceLocation, _ condition: @Sendable () -> Bool
) async {
    for _ in 0..<5_000 where !condition() {
        try? await Task.sleep(for: .milliseconds(1))
    }
    if !condition() { Issue.record("the condition never held", sourceLocation: sourceLocation) }
}

/// A short bounded wait before checking that something did not happen.
private func settle() async {
    try? await Task.sleep(for: .milliseconds(150))
}
