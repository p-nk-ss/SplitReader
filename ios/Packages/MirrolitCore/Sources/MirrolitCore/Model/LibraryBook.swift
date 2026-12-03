import Foundation

/// A book in the reader's library (a persisted library row), distinct from the parsed `Book`.
/// A port of `LibraryBook.kt`. `uri` is the book's content key (see `CONTEXT.md` "Same book").
public struct LibraryBook: Equatable, Sendable {
    public var uri: String
    public var title: String
    public var author: String
    /// An absolute path, resolved against the current `filesDir` when the row is read (the row
    /// stores it relative: the iOS data-container path changes on reinstall and restore).
    public var coverPath: String?
    /// Milliseconds since 1970, as on Android.
    public var lastOpenedAt: Int64
    public var chapterCount: Int
    public var synopsis: String?

    public init(
        uri: String,
        title: String,
        author: String,
        coverPath: String?,
        lastOpenedAt: Int64,
        chapterCount: Int,
        synopsis: String?
    ) {
        self.uri = uri
        self.title = title
        self.author = author
        self.coverPath = coverPath
        self.lastOpenedAt = lastOpenedAt
        self.chapterCount = chapterCount
        self.synopsis = synopsis
    }
}

/// A book the library holds a row for -- in the library, or a Removed book (`removed`). A port of
/// `StoredBook.kt`. On iOS `uri` is the content key, so `contentKey` holds the same value (nil only
/// for a row written without one).
public struct StoredBook: Equatable, Sendable {
    public var uri: String
    public var contentKey: String?
    public var removed: Bool

    public init(uri: String, contentKey: String?, removed: Bool) {
        self.uri = uri
        self.contentKey = contentKey
        self.removed = removed
    }
}
