import Foundation
import GRDB
import MirrolitCore

/// The saved vocabulary on the app database: a port of `SavedWordRepositoryImpl.kt` with
/// `SavedWordDao.kt`'s statements.
///
/// Differs from Android (Plan 4B): the duplicate check and the insert are one statement, and the
/// result says whether a row was written (2; Android finds, then inserts, with no transaction, and
/// there is no unique index here either); search escapes `%`, `_` and `\` (6); equal `savedAt` are
/// ordered by `id DESC` (7); a note change writes only the note (8).
public final class SavedWordRepositoryImpl: SavedWordRepository {
    private let database: AppDatabase
    private let crashReporter: any CrashReporter

    public init(database: AppDatabase, crashReporter: any CrashReporter = .none) {
        self.database = database
        self.crashReporter = crashReporter
    }

    /// Where every observation error goes: a failed read is reported, a cancellation is not; either
    /// way the stream ends.
    static func readFailed(
        _ error: any Error, crashReporter: any CrashReporter,
        continuation: AsyncStream<[SavedWord]>.Continuation
    ) {
        if !(error is CancellationError) {
            crashReporter.recordNonFatal(error, message: "Saved words read failed")
        }
        continuation.finish()
    }

    /// A `LIKE … ESCAPE '\'` pattern matching every text that starts with `query` literally.
    static func likePrefix(_ query: String) -> String {
        var pattern = ""
        for character in query.unicodeScalars {
            if character == "\\" || character == "%" || character == "_" { pattern.unicodeScalars.append("\\") }
            pattern.unicodeScalars.append(character)
        }
        return pattern + "%"
    }

    public func observeAll() -> AsyncStream<[SavedWord]> {
        observe(sql: "SELECT * FROM saved_words ORDER BY savedAt DESC, id DESC", arguments: [])
    }

    public func observeByLang(_ code: String) -> AsyncStream<[SavedWord]> {
        observe(
            sql: "SELECT * FROM saved_words WHERE sourceLang = ? ORDER BY savedAt DESC, id DESC",
            arguments: [code])
    }

    public func search(_ query: String) -> AsyncStream<[SavedWord]> {
        let pattern = Self.likePrefix(query)
        return observe(
            sql: """
                SELECT * FROM saved_words WHERE word LIKE ? ESCAPE '\\' OR translation LIKE ? ESCAPE '\\'
                ORDER BY savedAt DESC, id DESC
                """,
            arguments: [pattern, pattern])
    }

    /// Every observed query: the current list, then each change that alters it.
    private func observe(sql: String, arguments: StatementArguments) -> AsyncStream<[SavedWord]> {
        let crashReporter = crashReporter
        let observation = ValueObservation.tracking { db in
            try SavedWordRecord.fetchAll(db, sql: sql, arguments: arguments).map { $0.toDomain() }
        }.removeDuplicates()
        let (stream, continuation) = AsyncStream.makeStream(of: [SavedWord].self)
        let cancellable = observation.start(
            in: database.writer,
            scheduling: .async(onQueue: DispatchQueue(label: "SavedWordRepositoryImpl.observe")),
            onError: { Self.readFailed($0, crashReporter: crashReporter, continuation: continuation) },
            onChange: { continuation.yield($0) })
        continuation.onTermination = { _ in cancellable.cancel() }
        return stream
    }

    /// Throws (a foreign-key failure) when `bookUri` names no book row; then nothing is written.
    public func insertIfAbsent(_ word: SavedWord) async throws -> Bool {
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO saved_words (word, partOfSpeech, sourceLang, targetLang, translation, bookUri,
                        bookTitle, chapterIndex, paragraphIndex, contextSnippet, note, savedAt)
                    SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
                    WHERE NOT EXISTS (SELECT 1 FROM saved_words WHERE word = ? AND sourceLang = ?)
                    """,
                arguments: [
                    word.word, word.partOfSpeech, word.sourceLang, word.targetLang, word.translation,
                    word.bookUri, word.bookTitle, word.chapterIndex, word.paragraphIndex, word.contextSnippet,
                    word.note, word.savedAt, word.word, word.sourceLang,
                ])
            return db.changesCount > 0
        }
    }

    public func updateNote(id: Int64, note: String) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE saved_words SET note = ? WHERE id = ?", arguments: [note, id])
        }
    }

    public func delete(id: Int64) async throws {
        try await database.writer.write { db in
            try db.execute(sql: "DELETE FROM saved_words WHERE id = ?", arguments: [id])
        }
    }
}
