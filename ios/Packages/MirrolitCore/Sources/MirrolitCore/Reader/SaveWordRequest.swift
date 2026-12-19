import Foundation

/// What one Save stores (ReaderViewModel.kt:668-691's arguments to the use case).
public struct SaveWordRequest: Equatable, Sendable {
    /// The selection's text, not normalised (the use case normalises).
    public let word: String
    /// The paragraph's text, its first 120 UTF-16 units; "" when the paragraph is missing.
    public let contextSnippet: String
    public let sourceLang: Language
    public let targetLang: Language
    public let bookUri: String?
    public let bookTitle: String
    public let chapterIndex: Int
    public let paragraphIndex: Int
    public let translation: String

    public init(
        word: String, contextSnippet: String, sourceLang: Language, targetLang: Language, bookUri: String?,
        bookTitle: String, chapterIndex: Int, paragraphIndex: Int, translation: String
    ) {
        self.word = word
        self.contextSnippet = contextSnippet
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.bookUri = bookUri
        self.bookTitle = bookTitle
        self.chapterIndex = chapterIndex
        self.paragraphIndex = paragraphIndex
        self.translation = translation
    }

    /// Nil unless `selection` is a `.word` whose translation is `.ready` and the paragraph's lookup
    /// has a language (`SelectionText.lookup(note:bookSource:target:).source != nil`, so never for a
    /// `.needsModel` / `.original` paragraph or an untranslatable book): a Save never translates and
    /// never files a word under a language its lookup did not use. `sourceLang` =
    /// `wordLanguage(note:book: bookSource)`; `note` is the selected paragraph's. A nil `bookSource`
    /// (an untranslatable book) gives nil even for a paragraph noted as another language.
    public static func make(
        selection: WordSelection?, book: Book, bookUri: String, note: ParagraphNote?,
        bookSource: Language?, target: Language
    ) -> SaveWordRequest? {
        guard let selection, selection.type == .word,
              case let .ready(translation, _) = selection.translation,
              let bookSource,
              SelectionText.lookup(note: note, bookSource: bookSource, target: target).source != nil
        else { return nil }
        let chapter = book.chapters.indices.contains(selection.chapter) ? book.chapters[selection.chapter] : nil
        let paragraph = chapter.flatMap {
            $0.paragraphs.indices.contains(selection.paragraph) ? $0.paragraphs[selection.paragraph] : nil
        }
        return SaveWordRequest(
            word: selection.word,
            contextSnippet: paragraph?.takeUTF16(120) ?? "",
            sourceLang: wordLanguage(note: note, book: bookSource),
            targetLang: target,
            bookUri: bookUri,
            bookTitle: book.title,
            chapterIndex: selection.chapter,
            paragraphIndex: selection.paragraph,
            translation: translation
        )
    }
}
