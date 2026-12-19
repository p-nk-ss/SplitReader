import Foundation
import Testing
@testable import MirrolitCore

/// A paragraph's words' language (ParagraphNoteLine.kt:28-38; ParagraphNoteUiTest.kt).
@Suite struct WordLanguageTests {

    @Test("a word's language is its paragraph's for every kind of note, the same for lookup, Save and Listen")
    func wordLanguageForEveryNote() {
        let notes: [ParagraphNote?] = [
            nil,
            .translatedFrom(.german),
            .needsModel(.german, .bergamot),
            .original("ru"),
            .original("la"),
            // Romanised: no voice and no dictionary of its own, the book's are used.
            .original("hi-latn"),
        ]
        #expect(notes.map { wordLanguageCode(note: $0, bookCode: "en") } == ["en", "de", "de", "ru", "la", "en"])
        // Save files the word under a language the app knows; an unsupported one falls back to the book's.
        #expect(
            notes.map { wordLanguage(note: $0, book: .english) }
                == [.english, .german, .german, .russian, .english, .english]
        )
    }

    @Test("romanised text is read with the book's voice, not a voice for another script")
    func romanisedTextUsesTheBooksLanguage() {
        #expect(wordLanguageCode(note: .original("hi-latn"), bookCode: "en") == "en")
        #expect(wordLanguageCode(note: .original("la"), bookCode: "en") == "la")
    }

    @Test("the romanised rule is case-sensitive, as Kotlin's endsWith")
    func romanisedRuleIsCaseSensitive() {
        #expect(wordLanguageCode(note: .original("hi-Latn"), bookCode: "en") == "hi-Latn")
    }

    @Test("the romanised rule compares code points, as Kotlin's endsWith, not whole characters")
    func romanisedRuleComparesCodePoints() {
        // U+0600 is a grapheme "Prepend": with it, "-" is not a character of its own, so Swift's
        // `hasSuffix("-latn")` is false while Kotlin's `endsWith` is true.
        #expect(wordLanguageCode(note: .original("hi\u{0600}-latn"), bookCode: "en") == "en")
    }
}
