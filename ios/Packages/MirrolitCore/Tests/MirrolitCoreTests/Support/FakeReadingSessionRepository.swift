import Foundation
@testable import MirrolitCore

/// An in-memory session store. `record` appends the session as given (every call is kept in
/// `recorded`); `failure` is thrown before anything changes. `observeSessions` yields the stored
/// sessions with `startedAt >= since` (ordered by startedAt, then id) once and never ends by itself
/// (as Data's; its consumer stopping ends it).
final class FakeReadingSessionRepository: ReadingSessionRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [ReadingSession] = []
    private var _failure: (any Error)?

    init(_ sessions: [ReadingSession] = []) { rows = sessions }

    /// Every session written, in call order.
    var recorded: [ReadingSession] { lock.withLock { rows } }

    var failure: (any Error)? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }

    func record(_ session: ReadingSession) async throws {
        try lock.withLock {
            if let error = _failure { throw error }
            rows.append(session)
        }
    }

    func observeSessions(since: Int64) -> AsyncStream<[ReadingSession]> {
        let list = lock.withLock {
            rows.filter { $0.startedAt >= since }
                .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        }
        return AsyncStream { continuation in
            continuation.yield(list)
        }
    }
}
