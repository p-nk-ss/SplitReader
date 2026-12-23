import Foundation
import Testing
@testable import MirrolitCore

/// `domain/model/Language.kt`: the 18 languages in the picker's order, their codes (persisted and
/// sent to the engines), endonyms and badges.
@Suite struct LanguageTests {

    @Test("the 18 languages are Android's, in Android's order, with their codes")
    func casesInOrder() {
        #expect(Language.allCases.map(\.code) == [
            "en", "uk", "de", "fr", "es", "it", "pt", "nl", "pl",
            "zh", "ja", "ko", "ar", "hi", "tr", "sv", "cs", "ru",
        ])
        #expect(Language.allCases.map(\.rawValue) == Language.allCases.map(\.code))
    }

    @Test("each language is named in itself")
    func displayNames() {
        #expect(Language.allCases.map(\.displayName) == [
            "English", "Українська", "Deutsch", "Français", "Español", "Italiano", "Português",
            "Nederlands", "Polski", "中文", "日本語", "한국어", "العربية", "हिन्दी", "Türkçe",
            "Svenska", "Čeština", "Русский",
        ])
    }

    @Test("each language's English name")
    func englishNames() {
        #expect(Language.allCases.map(\.englishName) == [
            "English", "Ukrainian", "German", "French", "Spanish", "Italian", "Portuguese",
            "Dutch", "Polish", "Chinese", "Japanese", "Korean", "Arabic", "Hindi", "Turkish",
            "Swedish", "Czech", "Russian",
        ])
    }

    @Test("the badge is the uppercased code, except Ukrainian's UA")
    func badges() {
        #expect(Language.allCases.map(\.badge) == [
            "EN", "UA", "DE", "FR", "ES", "IT", "PT", "NL", "PL",
            "ZH", "JA", "KO", "AR", "HI", "TR", "SV", "CS", "RU",
        ])
    }

    @Test("fromCode finds a language by its code; an unknown code is English")
    func fromCode() {
        #expect(Language.fromCode("ru") == .russian)
        #expect(Language.fromCode("uk") == .ukrainian)
        #expect(Language.fromCode("xx") == .english)
        #expect(Language.fromCode("") == .english)
        #expect(Language.fromCode("RU") == .english) // exact code only, as Kotlin
    }

    @Test("fromCodeOrNull is nil for a code the app does not support")
    func fromCodeOrNull() {
        #expect(Language.fromCodeOrNull("hi") == .hindi)
        #expect(Language.fromCodeOrNull("fi") == nil)
        #expect(Language.fromCodeOrNull("ua") == nil) // the badge is not a code
    }
}
