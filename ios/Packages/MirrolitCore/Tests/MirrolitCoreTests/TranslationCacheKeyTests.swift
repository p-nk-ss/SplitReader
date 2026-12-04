import Foundation
import Testing
@testable import MirrolitCore

/// A port of `data/repository/TranslationCacheKeyTest.kt` (ML Kit, which iOS lacks, is Offline HQ
/// here; the Kotlin "MLKIT_" prefix check is "BERGAMOT_").
@Suite struct TranslationCacheKeyTests {

    private func key(
        _ text: String, p: TranslationProvider = .bergamot,
        s: Language = .english, t: Language = .russian
    ) -> String {
        TranslationCacheKey.compute(p, text, s, t)
    }

    @Test("deterministic_sameInputSameKey")
    func deterministic() {
        #expect(key("Hello world") == key("Hello world"))
    }

    @Test("differentText_differentKey")
    func differentText() {
        #expect(key("Hello world") != key("Goodbye world"))
    }

    @Test("providerChangesKey")
    func provider() {
        #expect(key("x", p: .bergamot) != key("x", p: .deepl))
    }

    @Test("targetLanguageChangesKey")
    func target() {
        #expect(key("x", t: .russian) != key("x", t: .german))
    }

    @Test("sourceLanguageChangesKey")
    func source() {
        #expect(key("x", s: .english) != key("x", s: .german))
    }

    @Test("containsProviderAndLangCodes")
    func containsProviderAndCodes() {
        let k = TranslationCacheKey.compute(.bergamot, "x", .english, .russian)
        #expect(k.hasPrefix("BERGAMOT_"))
        #expect(k.hasSuffix("_\(Language.english.code)_\(Language.russian.code)"))
    }

    @Test("knownVector_sha256OfEmpty")
    func emptyVector() {
        #expect(key("").contains("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"))
    }

    /// Android's keys are the SHA-256 of the UTF-8 bytes: the whole key, pinned on non-ASCII text.
    @Test("the key is NAME_<sha256 of the UTF-8 text>_<src>_<tgt>")
    func wholeKey() {
        // printf 'привет' | shasum -a 256
        #expect(TranslationCacheKey.compute(.deepl, "привет", .russian, .english)
            == "DEEPL_e58f1e8c55fa105bdd3f40e5037eb0b039b5998d52c05e6cd98878dd2da5cab2_ru_en")
    }
}
