import Foundation
import MirrolitCore

/// The reading sessions in memory, following `ReadingSessionRepositoryImpl`'s rules (its contract
/// suite in Data's tests runs both):
/// - `record` stores the session with the next id (the given id is ignored);
/// - `observeSessions(since:)` lists the sessions with startedAt >= since, ordered by startedAt, then
///   id: the current list first, then each change to that list, never one equal to the last it was
///   sent; it never ends by itself (as Data's);
/// - over a shared `InMemoryDatabase`, a session for a book with no row is stored with no book (the
///   real insert's `(SELECT uri FROM books WHERE uri = ?)`), and a deleted book leaves its sessions
///   with none. Made alone, the book is kept as given.
///
/// Not modelled: a failed read's report and pause.
///
/// Test switches: every call is recorded in `calls` in order when it arrives, before the gate. With
/// `recordGate`, a record waits for it; with `recordFailure` (also named `failure`), a record throws it
/// and stores nothing. With `deferStreams` on when a stream is made, it yields nothing until `flush()`.
public final class FakeReadingSessionRepository: ReadingSessionRepository, @unchecked Sendable {
    public enum Call: Equatable, Sendable {
        case record(ReadingSession)
        case observe(since: Int64)
    }

    private let database: InMemoryDatabase
    private let ends = Counter()
    // Touched only under the database's lock.
    private var made: [Call] = []
    private var gate: Gate?
    private var failureValue: (any Error)?
    private var deferring = false

    /// `sessions`: stored before anything else (their ids kept, no book checked). `database`: the
    /// stored data this repository shares with other adapters made over it (by default its own,
    /// which checks no book).
    public init(_ sessions: [ReadingSession] = [], database: InMemoryDatabase? = nil) {
        self.database = database ?? .alone()
        if !sessions.isEmpty { seed(sessions) }
    }

    public var calls: [Call] { database.locked { made } }
    /// Every stored session, in the order recorded (ids given).
    public var recorded: [ReadingSession] { database.read { $0.sessions } }
    public var recordGate: Gate? {
        get { database.locked { gate } }
        set { database.locked { gate = newValue } }
    }
    public var recordFailure: (any Error)? {
        get { database.locked { failureValue } }
        set { database.locked { failureValue = newValue } }
    }
    /// The same switch as `recordFailure`.
    public var failure: (any Error)? {
        get { recordFailure }
        set { recordFailure = newValue }
    }
    /// Streams made while this is on yield nothing until `flush()`.
    public var deferStreams: Bool {
        get { database.locked { deferring } }
        set { database.locked { deferring = newValue } }
    }
    /// How many streams have ended (their consumer stopped).
    public var streamsTerminated: Int { ends.value }

    /// Puts `sessions` in place of what is stored (their ids kept, no book checked) and tells every stream.
    public func seed(_ sessions: [ReadingSession]) {
        database.write { db in
            db.sessions = sessions
            db.nextSessionId = (sessions.map(\.id).max() ?? 0) + 1
        }
    }

    /// Sends every held stream its current list (unless equal to the last it was sent); from then on
    /// it gets every change.
    public func flush() { database.release(owner: self) }

    public func record(_ session: ReadingSession) async throws {
        let gate = database.locked { () -> Gate? in
            made.append(.record(session))
            return self.gate
        }
        if let gate { await gate.wait() }
        try database.write { db in
            if let failureValue { throw failureValue }
            let book = session.bookUri.flatMap { uri in !db.checksRelations || db.hasBook(uri) ? uri : nil }
            db.sessions.append(session.with(id: db.nextSessionId, bookUri: book))
            db.nextSessionId += 1
        }
    }

    public func observeSessions(since: Int64) -> AsyncStream<[ReadingSession]> {
        database.locked {
            made.append(.observe(since: since))
            let ends = ends
            return database.stream(owner: self, held: deferring, onEnd: { ends.add() }) { db in
                db.sessions.filter { $0.startedAt >= since }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
            }
        }
    }
}
