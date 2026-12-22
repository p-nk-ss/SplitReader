import Foundation
import GRDB
import MirrolitCore

/// One `reading_sessions` row, column for column (ReadingSessionEntity.kt).
struct ReadingSessionRecord: Codable, Equatable, FetchableRecord, TableRecord {
    static let databaseTableName = "reading_sessions"

    var id: Int64
    var bookUri: String?
    var bookTitle: String
    var sourceLang: String
    var startedAt: Int64
    var endedAt: Int64
    var durationSeconds: Int
    var paragraphsRead: Int

    /// Field for field (ReadingSessionMappers.kt `toDomain`).
    func toDomain() -> ReadingSession {
        ReadingSession(
            id: id, bookUri: bookUri, bookTitle: bookTitle, sourceLang: sourceLang, startedAt: startedAt,
            endedAt: endedAt, durationSeconds: durationSeconds, paragraphsRead: paragraphsRead)
    }
}
