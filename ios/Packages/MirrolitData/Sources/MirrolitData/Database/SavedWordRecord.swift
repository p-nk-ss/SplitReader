import Foundation
import GRDB
import MirrolitCore

/// One `saved_words` row, column for column (Android's `SavedWordEntity`). `partOfSpeech` is never
/// set by any UI (the column exists and nothing writes it).
struct SavedWordRecord: Codable, Equatable, FetchableRecord, TableRecord {
    static let databaseTableName = "saved_words"

    var id: Int64
    var word: String
    var partOfSpeech: String?
    var sourceLang: String
    var targetLang: String
    var translation: String
    var bookUri: String?
    var bookTitle: String
    var chapterIndex: Int
    var paragraphIndex: Int
    var contextSnippet: String
    var note: String?
    var savedAt: Int64

    /// Field for field (Android's `SavedWordEntity.toDomain`).
    func toDomain() -> SavedWord {
        SavedWord(
            id: id, word: word, partOfSpeech: partOfSpeech, sourceLang: sourceLang, targetLang: targetLang,
            translation: translation, bookUri: bookUri, bookTitle: bookTitle, chapterIndex: chapterIndex,
            paragraphIndex: paragraphIndex, contextSnippet: contextSnippet, note: note, savedAt: savedAt)
    }
}
