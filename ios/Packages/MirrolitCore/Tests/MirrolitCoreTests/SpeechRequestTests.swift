import Foundation
import Testing
@testable import MirrolitCore

/// What Listen says and in which language (ReaderScreen.kt `speak`; ParagraphNoteLine.kt
/// `speechCode`; ParagraphNoteUiTest.kt; plan "Differs" 5).
@Suite struct SpeechRequestTests {

    @Test("Listen speaks the paragraph's language for every kind of note, as lookup and Save")
    func speechLanguageForEveryNote() {
        let notes: [ParagraphNote?] = [
            nil,
            .translatedFrom(.german),
            .needsModel(.german, .bergamot),
            .original("ru"),
            .original("la"),
            .original("hi-latn"),
        ]
        #expect(
            notes.map {
                speechLanguageCode(note: $0, bookSource: .english, translatable: true, detection: .supported(.english))
            } == ["en", "de", "de", "ru", "la", "en"]
        )
    }

    @Test("the romanised rule of a paragraph's note is case-sensitive, as wordLanguageCode")
    func romanisedNoteRuleIsCaseSensitive() {
        #expect(
            speechLanguageCode(
                note: .original("hi-Latn"), bookSource: .english, translatable: true, detection: .supported(.english)
            ) == "hi-Latn"
        )
    }

    @Test("a source language the reader chose is spoken, not the detected one")
    func chosenSourceWins() {
        #expect(
            speechLanguageCode(note: nil, bookSource: .french, translatable: true, detection: .supported(.english))
                == "fr"
        )
    }

    @Test("an untranslatable book speaks its detected code, whatever the paragraph's note")
    func untranslatableBookSpeaksItsDetectedCode() {
        let notes: [ParagraphNote?] = [nil, .translatedFrom(.german), .original("ru")]
        #expect(
            notes.map {
                speechLanguageCode(note: $0, bookSource: nil, translatable: false, detection: .unsupported("fi"))
            } == ["fi", "fi", "fi"]
        )
    }

    @Test("an untranslatable book detected as romanised text has no speech language, in either case")
    func untranslatableRomanisedHasNoLanguage() {
        #expect(speechLanguageCode(note: nil, bookSource: nil, translatable: false, detection: .unsupported("hi-latn")) == nil)
        #expect(speechLanguageCode(note: nil, bookSource: nil, translatable: false, detection: .unsupported("hi-Latn")) == nil)
    }

    @Test("an untranslatable book detected as nothing has no speech language")
    func untranslatableUnknownHasNoLanguage() {
        #expect(speechLanguageCode(note: nil, bookSource: nil, translatable: false, detection: .unknown) == nil)
    }

    @Test("a translatable book without a source language has no speech language")
    func noBookSourceHasNoLanguage() {
        #expect(speechLanguageCode(note: nil, bookSource: nil, translatable: true, detection: .supported(.english)) == nil)
    }

    private static func brief(_ translation: SelectionTranslation) -> WordSelection {
        WordSelection(word: "Brief", chapter: 0, paragraph: 1, start: 0, end: 5, type: .word, translation: translation)
    }

    @Test("Listen on a word from a German paragraph speaks the word in German, never its translation")
    func listenSpeaksTheWordNotTheTranslation() {
        let request = SpeechRequest.listen(
            selection: Self.brief(.ready(text: "письмо", notice: nil)), note: .translatedFrom(.german),
            bookSource: .english, translatable: true, detection: .supported(.english)
        )
        #expect(request == SpeechRequest(text: "Brief", languageCode: "de"))
    }

    @Test("Listen works in every translation state of the selection")
    func listenInEveryTranslationState() {
        let states: [SelectionTranslation] = [
            .pending, .translating(downloadProgress: nil), .translating(downloadProgress: 0.4), .failed("x"),
        ]
        let requests = states.map {
            SpeechRequest.listen(
                selection: Self.brief($0), note: .translatedFrom(.german),
                bookSource: .english, translatable: true, detection: .supported(.english)
            )
        }
        #expect(requests == Array(repeating: SpeechRequest(text: "Brief", languageCode: "de"), count: states.count))
    }

    @Test("Listen on a sentence speaks the whole selected text")
    func listenOnASentence() {
        let selection = WordSelection(word: "run fast", chapter: 0, paragraph: 1, start: 0, end: 8, type: .sentence)
        let request = SpeechRequest.listen(
            selection: selection, note: nil, bookSource: .english, translatable: true, detection: .supported(.english)
        )
        #expect(request == SpeechRequest(text: "run fast", languageCode: "en"))
    }

    @Test("without a selection Listen has nothing to say")
    func listenWithoutSelection() {
        #expect(
            SpeechRequest.listen(
                selection: nil, note: nil, bookSource: .english, translatable: true, detection: .supported(.english)
            ) == nil
        )
    }

    @Test("Listen in a book with no speech language still asks, so the caller says no voice")
    func listenWithoutLanguageStillAsks() {
        let request = SpeechRequest.listen(
            selection: Self.brief(.pending), note: nil, bookSource: nil, translatable: false, detection: .unknown
        )
        #expect(request == SpeechRequest(text: "Brief", languageCode: nil))
    }
}
