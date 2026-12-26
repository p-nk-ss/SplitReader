import Foundation
import GRDB
import Synchronization
import Testing
@testable import MirrolitData

/// `ObservedValues`: the spec's five rules (docs: the list-streams design of 2026-12-25), each on a
/// real GRDB database. A read is failed by replacing `items` with a table the query cannot read, and
/// healed by re-creating it. The pause is a `PauseRecorder`: nothing waits on the wall clock for the
/// policy. Waits for a real observation poll a condition, bounded; an absence ("nothing more happens")
/// follows a signal where one exists (on the queue a write runs after every read already asked for);
/// where none exists without a production seam, after `settle`, a fixed pause (each such site says so).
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
            // No signal: the pause's task goes on after the pause threw on another thread, and the stream
            // reports nothing when it has decided not to observe again (a production seam not added here).
            await settle(.milliseconds(150))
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
            // No signal: the pause's task goes on after the pause returned on another thread, and the stream
            // reports nothing when it has decided not to observe again (a production seam not added here).
            await settle(.milliseconds(150))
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

            // No signal: the failure's handling goes on on the stream's private queue, and the stream
            // reports nothing when it has decided not to pause (a production seam not added here).
            await settle(.milliseconds(150))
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

    /// The pause throws something other than a cancellation while the consumer is still there: that
    /// ends the pause, not the stream.
    @Test("a pause that throws another error observes again", arguments: Engine.allCases)
    func pauseThrowingObservesAgain(engine: Engine) async throws {
        struct PauseBroke: Error {}
        try await withHarness(engine) { h in
            await h.collector.waitFor(count: 1)
            try h.breakTable()
            await waitUntil { h.pauses.requested.count == 1 }
            try h.heal(["b"])

            h.pauses.release(throwing: PauseBroke())
            await h.collector.waitFor(count: 2)

            #expect(h.values == [["a"], ["b"]])
            #expect(!h.collector.finished)
        }
    }

    /// On the queue every read and write runs on its one serial queue: the observation's failed read
    /// runs inside `breakTable`'s write; a restart that observed before its pause returned would have
    /// asked for its read before the pause was asked for (`requested`), so that read runs before
    /// `heal`'s write, the marker. No fixed pause.
    ///
    /// The marker orders only an observation asked for in the restart task before its pause. One
    /// asked for from another thread (the stream's private queue, a pause wrapper that does not
    /// suspend the restart) after the pause was requested is not ordered against `heal`; it is caught
    /// by the end count instead: after the release exactly one observation is live, so the next write
    /// is re-read once (failed read, the restart's first read, one re-read of `insert`). A second
    /// observation started anywhere before the end adds its own reads. What the test does not order:
    /// a stray observation started after the last write (it would read nothing new before the end).
    @Test("nothing is observed before the pause returns")
    func noRestartBeforePauseReturns() async throws {
        try await withHarness(.queue) { h in
            await h.collector.waitFor(count: 1)
            let beforeFailure = h.reads.attempts
            try h.breakTable()
            #expect(h.reads.attempts == beforeFailure + 1, "the failed read")
            await waitUntil { h.pauses.requested.count == 1 }
            try h.heal(["b"])

            #expect(h.reads.attempts == beforeFailure + 1)
            #expect(h.values == [["a"]])

            h.pauses.release()
            await h.collector.waitFor(count: 2)
            #expect(h.values == [["a"], ["b"]])
            try h.insert("c")
            await h.collector.waitFor(count: 3)
            #expect(h.reads.attempts == beforeFailure + 3, "a second observation is live")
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

// MARK: The test pause itself

struct PauseRecorderTests {
    /// The window between publishing a duration and registering its waiter must not exist: a
    /// `release()` made the moment `requested` shows the pause has to end that pause.
    @Test("a release made as soon as the pause is requested is never lost")
    func releaseRightAfterRequestIsKept() async {
        for _ in 0..<20 {
            let pauses = PauseRecorder()
            let paused = Task { try await pauses.pause(.seconds(2)) }
            await waitUntil { pauses.requested.count == 1 }
            pauses.release()
            let result = await settled(paused, within: 2)
            #expect(result != nil, "the release was lost: the pause still waits")
            if result == nil { paused.cancel(); return }
        }
    }
}
