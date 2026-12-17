import Foundation
import GRDB
import MirrolitCore

/// One `bookmarks` row, column for column (Android's `BookmarkEntity`). `label` is never set by
/// any UI (the column exists and nothing writes it).
struct BookmarkRecord: Codable, Equatable, FetchableRecord, TableRecord {
    static let databaseTableName = "bookmarks"

    var id: Int64
    var bookUri: String
    var chapterIndex: Int
    var paragraphIndex: Int
    var label: String?
    var createdAt: Int64

    /// Field for field (Android's `BookmarkEntity.toDomain`).
    func toDomain() -> Bookmark {
        Bookmark(
            id: id, bookUri: bookUri, chapterIndex: chapterIndex, paragraphIndex: paragraphIndex,
            label: label, createdAt: createdAt)
    }
}
