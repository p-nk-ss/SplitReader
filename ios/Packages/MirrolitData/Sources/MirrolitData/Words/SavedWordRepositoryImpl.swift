import Foundation
import GRDB
import MirrolitCore

/// The saved vocabulary on the app database: a port of `SavedWordRepositoryImpl.kt` with
/// `SavedWordDao.kt`'s statements.
///
/// Differs from Android (Plan 4B): the duplicate check and the insert are one statement, and the
/// result says whether a row was written (2; Android finds, then inserts, with no transaction, and
/// there is no unique index here either); search ignores case in every script
/// (Android's `LIKE` folds ASCII letters only) and reads `%`, `_` and `\` as plain characters: the
/// rows are matched here, not in SQL (6); equal `savedAt` are ordered by `id DESC` (7); a note change
/// writes only the note (8).
public final class SavedWordRepositoryImpl: SavedWordRepository {
    private let database: AppDatabase
    private let crashReporter: any CrashReporter
    private let pause: @Sendable (Duration) async throws -> Void

    /// `pause`: the wait between a failed read and the next observation (tests inject it).
    public init(
        database: AppDatabase, crashReporter: any CrashReporter = .none,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.database = database
        self.crashReporter = crashReporter
        self.pause = pause
    }

    private static let everyWord = "SELECT * FROM saved_words ORDER BY savedAt DESC, id DESC"

    /// Whether `text` starts with `query`: Swift's matching with no locale, so every script's case is
    /// ignored, every character is plain and accents count. An empty query starts every text.
    private static func matches(_ text: String, _ query: String) -> Bool {
        query.isEmpty || text.range(of: query, options: [.caseInsensitive, .anchored]) != nil
    }

    public func observeAll() -> AsyncStream<[SavedWord]> {
        observe(sql: Self.everyWord, arguments: [])
    }

    public func observeByLang(_ code: String) -> AsyncStream<[SavedWord]> {
        observe(
            sql: "SELECT * FROM saved_words WHERE sourceLang = ? ORDER BY savedAt DESC, id DESC",
            arguments: [code])
    }

    public func search(_ query: String) -> AsyncStream<[SavedWord]> {
        observe(sql: Self.everyWord, arguments: []) {
            Self.matches($0.word, query) || Self.matches($0.translation, query)
        }
    }

    /// Every observed query: the current list (the rows `isIncluded` keeps), then each change that
    /// alters it. Never ends by itself (`ObservedValues`): a failed read is reported once per outage
    /// as "Saved words read failed" and observed again.
    private func observe(
        sql: String, arguments: StatementArguments,
        where isIncluded: @escaping @Sendable (SavedWord) -> Bool = { _ in true }
    ) -> AsyncStream<[SavedWord]> {
        let crashReporter = crashReporter
        return ObservedValues.stream(
            in: database.writer, queueLabel: "SavedWordRepositoryImpl.observe", pause: pause,
            report: { crashReporter.recordNonFatal($0, message: "Saved words read failed") },
            fetch: { db in
                try SavedWordRecord.fetchAll(db, sql: sql, arguments: arguments)
                    .map { $0.toDomain() }.filter(isIncluded)
            })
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
