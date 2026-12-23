import Foundation
import Testing
@testable import MirrolitCore

/// ReaderViewModel.kt `ReaderUiState.sourceCode`: the language a session is stored under.
@Suite struct ReadingSessionTests {

    @Test("a translatable book is its source's code")
    func translatable() {
        #expect(ReadingSession.languageCode(translatable: true, source: .german, detection: .supported(.german)) == "de")
        // The reader chose German for a Latin book.
        #expect(
            ReadingSession.languageCode(translatable: true, source: .german, detection: .unsupported("la")) == "de")
    }

    @Test("an untranslatable book is its unsupported detection's code")
    func unsupported() {
        #expect(ReadingSession.languageCode(translatable: false, source: nil, detection: .unsupported("la")) == "la")
        #expect(
            ReadingSession.languageCode(translatable: false, source: nil, detection: .unsupported("hi-latn"))
                == "hi-latn")
    }

    @Test("nothing detected and not translatable is und")
    func unknown() {
        #expect(ReadingSession.languageCode(translatable: false, source: nil, detection: .unknown) == "und")
        #expect(ReadingSession.languageCode(translatable: false, source: .german, detection: .unknown) == "und")
    }

    @Test("translatable with no source is English (Kotlin's default)")
    func defaultEnglish() {
        #expect(ReadingSession.languageCode(translatable: true, source: nil, detection: .unknown) == "en")
    }
}
