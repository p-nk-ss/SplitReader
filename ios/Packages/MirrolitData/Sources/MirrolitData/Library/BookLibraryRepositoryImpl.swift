import Foundation
import GRDB
import MirrolitCore

/// The library on the app database: a port of `BookLibraryRepositoryImpl.kt` with `BookDao.kt`'s
/// statements. Every read answers for the library and so excludes Removed rows (`removedAt` set),
/// except `stored(_:)`.
///
/// Differs from Android: a book's uri is its content key (`contentKey` holds the same value), and
/// `coverPath` is stored relative to `filesDir` and resolved against it on every read, because the
/// iOS data-container path changes on reinstall and restore.
public final class BookLibraryRepositoryImpl: BookLibraryRepository {
    private let database: AppDatabase
    private let filesDir: URL
    private let crashReporter: any CrashReporter
    private let now: @Sendable () -> Int64

    public init(
        database: AppDatabase,
        filesDir: URL,
        crashReporter: any CrashReporter = .none,
        now: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }
    ) {
        self.database = database
        self.filesDir = filesDir
        self.crashReporter = crashReporter
        self.now = now
    }

    /// Where every observation error of `getAllBooks` goes: a failed read (I/O error, a damaged
    /// database) is reported, a cancellation is not; either way the stream ends.
    static func libraryReadFailed(
        _ error: any Error, crashReporter: any CrashReporter,
        continuation: AsyncStream<[LibraryBook]>.Continuation
    ) {
        if !(error is CancellationError) {
            crashReporter.recordNonFatal(error, message: "Library read failed")
        }
        continuation.finish()
    }

    public func getAllBooks() -> AsyncStream<[LibraryBook]> {
        let filesDir = filesDir, crashReporter = crashReporter
        let observation = ValueObservation.tracking { db in
            try BookRecord
                .fetchAll(db, sql: "SELECT * FROM books WHERE removedAt IS NULL ORDER BY lastOpenedAt DESC")
                .map { $0.toDomain(filesDir: filesDir) }
        }
        let (stream, continuation) = AsyncStream.makeStream(of: [LibraryBook].self)
        let cancellable = observation.start(
            in: database.writer,
            scheduling: .async(onQueue: DispatchQueue(label: "BookLibraryRepositoryImpl.getAllBooks")),
            onError: { Self.libraryReadFailed($0, crashReporter: crashReporter, continuation: continuation) },
            onChange: { continuation.yield($0) })
        continuation.onTermination = { _ in cancellable.cancel() }
        return stream
    }

    /// `BookDao.saveKeepingCover`: the stored cover is read and the row written in ONE write
    /// transaction -- as two, a removal landing between them (it deletes the cover file) was undone
    /// by the write, which brought the book back with the deleted file's path.
    public func saveBook(_ book: Book) async throws {
        let filesDir = filesDir
        let given = book.coverPath.flatMap(relativeToFilesDir)
        let timestamp = now()
        try await database.writer.write { db in
            // None (a re-parse whose picture write failed): keep the stored one while its file is
            // there. A Removed book's cover file was deleted with its other files, so its stored
            // path is dead and the save that brings the book back must not inherit it.
            let cover = try given ?? String.fetchOne(
                db, sql: "SELECT coverPath FROM books WHERE uri = ? AND removedAt IS NULL",
                arguments: [book.filePath]
            ).flatMap { stored in isFile(filesDir.appendingPathComponent(stored)) ? stored : nil }
            // Must update the existing row in place: bookmarks and notes (CASCADE) and saved words
            // and reading sessions (SET NULL) reference books.uri, and INSERT OR REPLACE deletes the
            // row first. removedAt = NULL is what brings a Removed book back.
            try db.execute(
                sql: """
                    INSERT INTO books (uri, title, author, coverPath, lastOpenedAt, chapterCount, synopsis, removedAt, contentKey)
                    VALUES (?, ?, ?, ?, ?, ?, ?, NULL, ?)
                    ON CONFLICT(uri) DO UPDATE SET
                        title = excluded.title, author = excluded.author, coverPath = excluded.coverPath,
                        lastOpenedAt = excluded.lastOpenedAt, chapterCount = excluded.chapterCount,
                        synopsis = excluded.synopsis, removedAt = excluded.removedAt, contentKey = excluded.contentKey
                    """,
                arguments: [
                    book.filePath, book.title, book.author, cover, timestamp, book.chapters.count,
                    book.synopsis, book.filePath,
                ])
        }
    }

    // Not filtered: a touch changes nothing a library read can see on a removed row.
    public func touchBook(_ uri: String) async throws {
        let timestamp = now()
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE books SET lastOpenedAt = ? WHERE uri = ?", arguments: [timestamp, uri])
        }
    }

    /// Hides the book and keeps its row (and with it the book's bookmarks and notes).
    public func removeBook(_ uri: String) async throws {
        let timestamp = now()
        try await database.writer.write { db in
            try db.execute(
                sql: "UPDATE books SET removedAt = ? WHERE uri = ? AND removedAt IS NULL",
                arguments: [timestamp, uri])
        }
    }

    /// Deletes the row -- removed or not -- and with it the book's bookmarks and notes.
    public func deleteBook(_ uri: String) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "DELETE FROM books WHERE uri = ?", arguments: [uri])
        }
    }

    public func bookCount() async throws -> Int {
        try await database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM books WHERE removedAt IS NULL") ?? 0
        }
    }

    public func exists(_ uri: String) async throws -> Bool {
        try await database.writer.read { db in
            try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM books WHERE uri = ? AND removedAt IS NULL)",
                arguments: [uri]) ?? false
        }
    }

    public func stored(_ uri: String) async throws -> StoredBook? {
        try await database.writer.read { db in
            try Row.fetchOne(
                db, sql: "SELECT uri, contentKey, removedAt IS NOT NULL AS removed FROM books WHERE uri = ?",
                arguments: [uri]
            ).map { row in StoredBook(uri: row["uri"], contentKey: row["contentKey"], removed: row["removed"]) }
        }
    }

    /// `path` relative to `filesDir`, or nil when it does not lie under it. Both sides are compared
    /// as canonical paths (`..` resolved, then symlinks), so `/var/…` and `/private/var/…` -- or any
    /// other spelling through a symlink -- are the same folder.
    private func relativeToFilesDir(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let base = canonicalComponents(filesDir)
        let components = canonicalComponents(URL(fileURLWithPath: path))
        guard components.count > base.count,
              zip(base, components).allSatisfy({ $0.unicodeScalars.elementsEqual($1.unicodeScalars) })
        else { return nil }
        return components.dropFirst(base.count).joined(separator: "/")
    }
}

/// The path components of `url` with `.` and `..` removed and the symlinks of its deepest existing
/// folder resolved (`realpath`); the part that does not exist yet is kept as written.
private func canonicalComponents(_ url: URL) -> [String] {
    var existing = url.standardizedFileURL.pathComponents
    var missing: [String] = []
    while existing.count > 1 {
        let candidate = NSString.path(withComponents: existing)
        if let resolved = realpath(candidate, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved)).pathComponents + missing
        }
        missing.insert(existing.removeLast(), at: 0)
    }
    return existing + missing
}

/// Android's `File.isFile`: there, and not a folder.
private func isFile(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
}
