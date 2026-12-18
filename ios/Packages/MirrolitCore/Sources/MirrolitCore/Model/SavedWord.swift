import Foundation

/// A saved vocabulary word (SavedWord.kt). `id` is 0 and `savedAt` 0 until the word is stored.
/// `sourceLang` and `targetLang` are language codes.
public struct SavedWord: Equatable, Hashable, Identifiable, Sendable {
    public let id: Int64
    public let word: String
    /// Never set (as Android): the column exists and nothing writes it.
    public let partOfSpeech: String?
    public let sourceLang: String
    public let targetLang: String
    public let translation: String
    /// The book's `books.uri` (its content key); nil once the book row is hard-deleted.
    public let bookUri: String?
    public let bookTitle: String
    public let chapterIndex: Int
    public let paragraphIndex: Int
    public let contextSnippet: String
    public let note: String?
    /// Epoch milliseconds.
    public let savedAt: Int64

    public init(
        id: Int64 = 0, word: String, partOfSpeech: String? = nil, sourceLang: String, targetLang: String,
        translation: String, bookUri: String?, bookTitle: String, chapterIndex: Int, paragraphIndex: Int,
        contextSnippet: String, note: String? = nil, savedAt: Int64 = 0
    ) {
        self.id = id
        self.word = word
        self.partOfSpeech = partOfSpeech
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.translation = translation
        self.bookUri = bookUri
        self.bookTitle = bookTitle
        self.chapterIndex = chapterIndex
        self.paragraphIndex = paragraphIndex
        self.contextSnippet = contextSnippet
        self.note = note
        self.savedAt = savedAt
    }
}
