import Foundation
import Testing
@testable import MirrolitCore

/// What one Save stores (ReaderViewModel.kt:668-691) and when there is nothing to save (Phase 4B
/// Review Focus 1; DownloadParagraphLanguageTest.kt's request half).
@Suite struct SaveWordRequestTests {

    private let book = Book(
        title: "The Book",
        author: "A",
        chapters: [
            Chapter(index: 0, title: "One", paragraphs: ["run fast now"]),
            Chapter(index: 1, title: "Two", paragraphs: ["first", "Er läuft schnell"]),
        ],
        filePath: "key"
    )

    private func selection(
        _ word: String = "run", chapter: Int = 0, paragraph: Int = 0, type: SelectionType = .word,
        translation: SelectionTranslation = .ready(text: "бежать", notice: nil)
    ) -> WordSelection {
        WordSelection(
            word: word, chapter: chapter, paragraph: paragraph, start: 0, end: word.utf16.count, type: type,
            translation: translation
        )
    }

    private func make(
        _ selection: WordSelection?, note: ParagraphNote? = nil, bookSource: Language? = .english,
        in book: Book? = nil
    ) -> SaveWordRequest? {
        SaveWordRequest.make(
            selection: selection, book: book ?? self.book, bookUri: "key", note: note, bookSource: bookSource,
            target: .russian
        )
    }

    @Test("a ready word selection forms the request the reader saves")
    func aReadyWordFormsTheRequest() {
        #expect(
            make(selection()) == SaveWordRequest(
                word: "run", contextSnippet: "run fast now", sourceLang: .english, targetLang: .russian,
                bookUri: "key", bookTitle: "The Book", chapterIndex: 0, paragraphIndex: 0, translation: "бежать"
            )
        )
    }

    @Test("nothing to save without a ready word selection or a book language")
    func nothingToSaveWithoutAReadyWord() {
        #expect(make(selection(translation: .pending)) == nil)
        #expect(make(selection(translation: .translating(downloadProgress: nil))) == nil)
        #expect(make(selection(translation: .failed("x"))) == nil)
        #expect(make(selection("run fast", type: .sentence)) == nil)
        #expect(make(nil) == nil)
        #expect(make(selection(), bookSource: nil) == nil)
        // An untranslatable book saves nothing, even from a paragraph noted as another language.
        #expect(make(selection(), note: .translatedFrom(.german), bookSource: nil) == nil)
    }

    @Test("a popup opened before the paragraph was found to be German is closed, never saved as English")
    func aPopupOpenedBeforeTheParagraphWasFoundToBeGermanIsNeverSavedAsEnglish() {
        let läuft = selection("läuft", chapter: 1, paragraph: 1)
        #expect(make(läuft, note: .needsModel(.german, .bergamot)) == nil)
        #expect(make(läuft, note: .original("la")) == nil)
        let request = make(läuft, note: .translatedFrom(.german))
        #expect(request?.sourceLang == .german)
        #expect(request?.contextSnippet == "Er läuft schnell")
        #expect(request?.chapterIndex == 1)
        #expect(request?.paragraphIndex == 1)
    }

    @Test("a paragraph or chapter past the book gives an empty context, and the request still forms")
    func aMissingParagraphGivesAnEmptyContext() {
        let pastChapter = make(selection(chapter: 0, paragraph: 5))
        #expect(pastChapter?.contextSnippet == "")
        #expect(pastChapter?.paragraphIndex == 5)
        let pastBook = make(selection(chapter: 7, paragraph: 0))
        #expect(pastBook?.contextSnippet == "")
        #expect(pastBook?.chapterIndex == 7)
    }

    @Test("a context cut through an emoji keeps 119 units")
    func aCutThroughAnEmojiKeeps119Units() {
        // 119 + 2 + 9 = 130 UTF-16 units; the emoji is units 119–120.
        let paragraph = String(repeating: "a", count: 119) + "😀" + String(repeating: "b", count: 9)
        let emojiBook = Book(
            title: "E", author: "A", chapters: [Chapter(index: 0, title: "", paragraphs: [paragraph])], filePath: "key"
        )
        let request = make(selection(), in: emojiBook)
        #expect(request?.contextSnippet == String(repeating: "a", count: 119))
    }
}
