import Foundation
import Testing
@testable import MirrolitCore

/// `domain/model/SourceDetection.kt`'s tag rules: the tag cases of `DetectBookLanguageUseCaseTest.kt`
/// (detector stubs answering one tag), plus the tags NaturalLanguage gives that ML Kit does not.
@Suite struct SourceDetectionTests {

    @Test("a romanised non-Latin language is Unsupported")
    func romanisedIsUnsupported() {
        #expect(SourceDetection.fromTag("hi-Latn") == .unsupported("hi-latn"))
        #expect(SourceDetection.normalizeTag("ru-Latn") == "ru-latn")
    }

    @Test("a script tag on a Latin-script language still counts as the language")
    func latinScriptTag() {
        #expect(SourceDetection.fromTag("de-Latn") == .supported(.german))
        #expect(SourceDetection.normalizeTag("de-Latn") == "de")
    }

    @Test("a majority outside the supported languages is Unsupported with its code")
    func unsupportedCode() {
        #expect(SourceDetection.fromTag("fi") == .unsupported("fi"))
        #expect(SourceDetection.fromTag("FIL") == .unsupported("fil"))
    }

    @Test("NaturalLanguage's Chinese script tags are Chinese")
    func chineseScripts() {
        #expect(SourceDetection.normalizeTag("zh-Hans") == "zh")
        #expect(SourceDetection.normalizeTag("zh-Hant") == "zh")
        #expect(SourceDetection.fromTag("zh-Hant") == .supported(.chinese))
    }

    @Test("a plain supported tag is its language, whatever its case")
    func plainTag() {
        #expect(SourceDetection.fromTag("ja") == .supported(.japanese))
        #expect(SourceDetection.fromTag("UK") == .supported(.ukrainian))
    }
}
