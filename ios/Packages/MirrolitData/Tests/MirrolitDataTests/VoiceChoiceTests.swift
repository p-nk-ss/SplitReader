import Foundation
import Testing
@testable import MirrolitData

/// The voice for a code (plan "Differs" 6): the system's own voice first, then an installed voice of
/// the same language, never another language's.
struct VoiceChoiceTests {
    private func voice(_ id: String, _ language: String, quality: Int = 1, novelty: Bool = false, personal: Bool = false) -> VoiceInfo {
        VoiceInfo(identifier: id, language: language, quality: quality, isNovelty: novelty, isPersonal: personal)
    }

    // MARK: The system voice

    @Test("the system voice wins over an installed premium voice")
    func systemVoiceWins() {
        let chosen = VoiceChoice.choose(
            code: "de", system: voice("sys.de", "de-DE"),
            installed: [voice("prem.de", "de-DE", quality: 3)], deviceLanguage: "en-US"
        )
        #expect(chosen == "sys.de")
    }

    @Test("a novelty system voice is ignored and the installed list decides")
    func noveltySystemVoiceIgnored() {
        let chosen = VoiceChoice.choose(
            code: "de", system: voice("sys.de", "de-DE", novelty: true),
            installed: [voice("inst.de", "de-DE")], deviceLanguage: "en-US"
        )
        #expect(chosen == "inst.de")
    }

    @Test("a personal system voice is ignored and the installed list decides")
    func personalSystemVoiceIgnored() {
        let chosen = VoiceChoice.choose(
            code: "de", system: voice("sys.de", "de-DE", personal: true),
            installed: [voice("inst.de", "de-DE")], deviceLanguage: "en-US"
        )
        #expect(chosen == "inst.de")
    }

    @Test("a system voice of another language is never taken")
    func systemVoiceOfAnotherLanguageIgnored() {
        let chosen = VoiceChoice.choose(
            code: "la", system: voice("sys.en", "en-US"), installed: [voice("en", "en-US")], deviceLanguage: "en-US"
        )
        #expect(chosen == nil)
    }

    // MARK: Exact tag

    @Test("pt-PT picks the pt-PT voice over pt-BR")
    func exactTag() {
        let chosen = VoiceChoice.choose(
            code: "pt-PT", system: nil,
            installed: [voice("a.br", "pt-BR", quality: 3), voice("z.pt", "pt-PT")], deviceLanguage: "pt-BR"
        )
        #expect(chosen == "z.pt")
    }

    @Test("tags compare case-insensitively with _ read as -")
    func exactTagNormalised() {
        let chosen = VoiceChoice.choose(
            code: "EN_us", system: nil,
            installed: [voice("a.gb", "en-GB", quality: 3), voice("z.us", "en-US")], deviceLanguage: "en-GB"
        )
        #expect(chosen == "z.us")
    }

    // MARK: Same language

    private var english: [VoiceInfo] {
        [voice("a.au", "en-AU", quality: 3), voice("b.gb", "en-GB"), voice("c.us", "en-US")]
    }

    @Test("en prefers the device language's tag")
    func sameLanguageDeviceTag() {
        #expect(VoiceChoice.choose(code: "en", system: nil, installed: english, deviceLanguage: "en-GB") == "b.gb")
    }

    @Test("en with a device in another language takes the likely region (US)")
    func sameLanguageLikelyRegion() {
        #expect(VoiceChoice.choose(code: "en", system: nil, installed: english, deviceLanguage: "de-DE") == "c.us")
    }

    @Test("zh takes zh-CN over zh-HK and zh-TW")
    func chineseLikelyRegion() {
        let chosen = VoiceChoice.choose(
            code: "zh", system: nil,
            installed: [voice("a.hk", "zh-HK", quality: 3), voice("b.tw", "zh-TW", quality: 3), voice("c.cn", "zh-CN")],
            deviceLanguage: "en-US"
        )
        #expect(chosen == "c.cn")
    }

    @Test("pt with only pt-PT installed takes it")
    func anySameLanguage() {
        let chosen = VoiceChoice.choose(
            code: "pt", system: nil, installed: [voice("en", "en-US"), voice("p.pt", "pt-PT")], deviceLanguage: "en-US"
        )
        #expect(chosen == "p.pt")
    }

    // MARK: Quality

    @Test("within a group the highest quality wins")
    func highestQuality() {
        let chosen = VoiceChoice.choose(
            code: "de-DE", system: nil, installed: [voice("a", "de-DE", quality: 1), voice("b", "de-DE", quality: 3)],
            deviceLanguage: "en-US"
        )
        #expect(chosen == "b")
    }

    @Test("at equal quality the smallest identifier wins")
    func smallestIdentifier() {
        let chosen = VoiceChoice.choose(
            code: "de-DE", system: nil, installed: [voice("b", "de-DE"), voice("a", "de-DE")], deviceLanguage: "en-US"
        )
        #expect(chosen == "a")
    }

    // MARK: Nothing

    @Test("only novelty or personal voices for en: nil")
    func onlyNoveltyOrPersonal() {
        let chosen = VoiceChoice.choose(
            code: "en", system: nil,
            installed: [voice("n", "en-US", novelty: true), voice("p", "en-GB", personal: true)], deviceLanguage: "en-US"
        )
        #expect(chosen == nil)
    }

    @Test("an empty code: nil, even with a system voice")
    func emptyCode() {
        let chosen = VoiceChoice.choose(
            code: "", system: voice("sys", "en-US"), installed: [voice("en", "en-US")], deviceLanguage: "en-US"
        )
        #expect(chosen == nil)
    }

    @Test("hi-latn with hi-IN installed takes hi-IN (only the primary subtag counts)")
    func romanisedCodePrimarySubtag() {
        #expect(VoiceChoice.choose(code: "hi-latn", system: nil, installed: [voice("hi", "hi-IN")], deviceLanguage: "en-US") == "hi")
    }

    @Test("no voices at all: nil")
    func noVoices() {
        #expect(VoiceChoice.choose(code: "de", system: nil, installed: [], deviceLanguage: "de-DE") == nil)
    }

    @Test("la with English voices only: nil, never English")
    func neverAnotherLanguage() {
        #expect(VoiceChoice.choose(code: "la", system: nil, installed: english, deviceLanguage: "en-US") == nil)
    }
}
