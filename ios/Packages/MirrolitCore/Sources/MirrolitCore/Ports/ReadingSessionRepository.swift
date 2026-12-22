import Foundation

/// ReadingSessionRepository.kt with the three aggregates replaced by one observed query (Phase 4D
/// "Differs from Android" 1: the statistics are computed in Core, `ReadingStats`).
public protocol ReadingSessionRepository: Sendable {
    /// Stores `session` (its id ignored). A `bookUri` that names no book row is stored as nil (Differs 4).
    func record(_ session: ReadingSession) async throws
    /// The sessions with startedAt >= since, ordered by startedAt, then id: the current list, then every
    /// change. Ends on a read failure (reported) or when the iteration stops.
    func observeSessions(since: Int64) -> AsyncStream<[ReadingSession]>
}
