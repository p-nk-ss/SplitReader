import Foundation
import Testing
@testable import MirrolitCore

/// LanguageBadgeTest.kt (2026-11-04: a book with no detected language showed "UND"), with Differs 9.
@Suite struct LanguageBadgeTests {

    @Test("a book with no detected language is Unknown, not UND")
    func noDetectedLanguageIsUnknown() {
        #expect(languageBadge("und") == "UNKNOWN")
        #expect(languageBadge("") == "UNKNOWN")
    }

    @Test("a language is its code, without the script")
    func codeWithoutScript() {
        #expect(languageBadge("de") == "DE")
        #expect(languageBadge("hi-latn") == "HI")
        #expect(languageBadge("fil") == "FIL")
    }

    @Test("und in any case, a blank base; a region dropped; Ukrainian is UA (Differs 9)")
    func more() {
        #expect(languageBadge("UND") == "UNKNOWN")
        #expect(languageBadge(" -x") == "UNKNOWN")
        #expect(languageBadge("en-GB") == "EN")
        #expect(languageBadge("uk") == "UA")
    }
}
