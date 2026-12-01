import Foundation
import GRDB
import MirrolitCore

/// One `books` row, column for column (Android's `BookEntity`). `coverPath` is relative to the
/// files folder; `removedAt` set means a Removed book, kept only for its bookmarks and notes.
struct BookRecord: Codable, Equatable, FetchableRecord, TableRecord {
    static let databaseTableName = "books"

    var uri: String
    var title: String
    var author: String
    var coverPath: String?
    var lastOpenedAt: Int64
    var chapterCount: Int
    var synopsis: String?
    var removedAt: Int64?
    var contentKey: String?

    /// The library's view of the row (Android's `BookEntity.toDomain`), the cover resolved against
    /// the current `filesDir`.
    func toDomain(filesDir: URL) -> LibraryBook {
        LibraryBook(
            uri: uri,
            title: title,
            author: author,
            coverPath: coverPath.map { filesDir.appendingPathComponent($0).path },
            lastOpenedAt: lastOpenedAt,
            chapterCount: chapterCount,
            synopsis: synopsis)
    }
}
