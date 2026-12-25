import Foundation
@testable import MirrolitCore

/// An in-memory vocabulary. `insertIfAbsent` writes unless a row with the same `word` and
/// `sourceLang` exists (as MirrolitData's), giving the row the next id; every call is counted, and
/// `failInsert` is thrown before anything changes. The three streams yield the current list
/// (savedAt DESC, id DESC) once and never end by itself (as Data's; the consumer stopping ends them).
final class FakeSavedWordRepository: SavedWordRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [SavedWord] = []
    private var nextId: Int64 = 1
    private var _insertCalls = 0
    private var _failInsert: (any Error)?

    /// Every row written, in insertion order.
    var inserted: [SavedWord] { lock.withLock { rows } }

    var insertCalls: Int { lock.withLock { _insertCalls } }

    var failInsert: (any Error)? {
        get { lock.withLock { _failInsert } }
        set { lock.withLock { _failInsert = newValue } }
    }

    func observeAll() -> AsyncStream<[SavedWord]> { once { _ in true } }

    func observeByLang(_ code: String) -> AsyncStream<[SavedWord]> { once { $0.sourceLang == code } }

    func search(_ query: String) -> AsyncStream<[SavedWord]> {
        once { $0.word.hasPrefix(query) || $0.translation.hasPrefix(query) }
    }

    func insertIfAbsent(_ word: SavedWord) async throws -> Bool {
        try lock.withLock {
            _insertCalls += 1
            if let error = _failInsert { throw error }
            if rows.contains(where: { $0.word == word.word && $0.sourceLang == word.sourceLang }) { return false }
            rows.append(
                SavedWord(
                    id: nextId, word: word.word, partOfSpeech: word.partOfSpeech, sourceLang: word.sourceLang,
                    targetLang: word.targetLang, translation: word.translation, bookUri: word.bookUri,
                    bookTitle: word.bookTitle, chapterIndex: word.chapterIndex, paragraphIndex: word.paragraphIndex,
                    contextSnippet: word.contextSnippet, note: word.note, savedAt: word.savedAt
                )
            )
            nextId += 1
            return true
        }
    }

    func updateNote(id: Int64, note: String) async throws {
        lock.withLock {
            guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
            let w = rows[i]
            rows[i] = SavedWord(
                id: w.id, word: w.word, partOfSpeech: w.partOfSpeech, sourceLang: w.sourceLang,
                targetLang: w.targetLang, translation: w.translation, bookUri: w.bookUri, bookTitle: w.bookTitle,
                chapterIndex: w.chapterIndex, paragraphIndex: w.paragraphIndex, contextSnippet: w.contextSnippet,
                note: note, savedAt: w.savedAt
            )
        }
    }

    func delete(id: Int64) async throws {
        lock.withLock { rows.removeAll { $0.id == id } }
    }

    private func once(_ include: (SavedWord) -> Bool) -> AsyncStream<[SavedWord]> {
        let list = lock.withLock { rows }.filter(include).sorted {
            ($0.savedAt, $0.id) > ($1.savedAt, $1.id)
        }
        return AsyncStream { continuation in
            continuation.yield(list)
        }
    }
}
