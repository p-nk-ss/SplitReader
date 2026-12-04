import Foundation
import MirrolitCore
import NaturalLanguage
import Testing
@testable import MirrolitData

/// `NLLanguageDetector` with the real recognizer (it runs on macOS): the tags it gives for whole
/// samples, and what it is not sure about.
struct NLLanguageDetectorTests {

    /// About 300 characters each: one `DetectBookLanguageUseCase` sample.
    static let samples: [(text: String, tag: String)] = [
        ("The old mill still stood at the bend of the river, its wheel long silent and its windows dark. "
            + "Every evening the ferryman tied his boat to the post beside it and walked up the lane to the inn, "
            + "where the same three farmers sat by the fire and argued about the weather and the price of grain.", "en"),
        ("В тот вечер над городом долго висел тёплый туман, и фонари на набережной светили мягко, будто через "
            + "тонкую ткань. Анна медленно шла вдоль реки и думала о письме, которое получила утром от старого "
            + "друга из далёкой деревни. Она улыбнулась, вспомнив, как в детстве они собирали там яблоки.", "ru"),
        ("その夜、町の上には長いあいだ暖かい霧が垂れ込めていて、川沿いの街灯はまるで薄い布の向こうから漏れるように柔らかく光っていた。"
            + "アンナは川沿いをゆっくりと歩きながら、遠い村に住む古い友人から今朝届いた手紙のことを考えていた。"
            + "手紙には、学校の隣にある古い庭がまた花を咲かせたと書かれていて、誰もが木はもう生き返らないと思っていたのに、と続いていた。", "ja"),
        ("那天晚上，温暖的雾气在城市上空久久不散，河边的路灯发出柔和的光，仿佛透过一层薄薄的布料。"
            + "安娜沿着河边慢慢走着，想着今天早晨从远方村庄的老朋友那里收到的那封信。"
            + "信里说，学校旁边那座老花园又开花了，尽管大家都以为那些树再也不会复活了。"
            + "她笑着想起小时候他们在那里摘苹果，下雨时躲在那棵大梨树下面的情景。", "zh-Hans"),
    ]

    @Test("a sample in English, Russian, Japanese or Chinese is identified with the recognizer's tag",
          arguments: samples.indices)
    func identifies(_ index: Int) async {
        let (text, tag) = Self.samples[index]
        let detector = NLLanguageDetector()
        #expect(await detector.identify(text) == tag)
        #expect(await detector.identifyConfident(text) == tag)
    }

    @Test("empty text, digits and a two-letter word are not told confidently", arguments: ["", "12345", "ok"])
    func notConfident(_ text: String) async {
        #expect(await NLLanguageDetector().identifyConfident(text) == nil)
    }

    @Test("empty text and digits are not identified at all", arguments: ["", "12345"])
    func notIdentified(_ text: String) async {
        #expect(await NLLanguageDetector().identify(text) == nil)
    }

    @Test("a confident sample is at or above the threshold")
    func confidentSample() async throws {
        let text = Self.samples[0].text
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let top = try #require(recognizer.languageHypotheses(withMaximum: 1).first)
        #expect(top.value >= 0.8)
        #expect(await NLLanguageDetector(confidence: 0.8).identifyConfident(text) == "en")
    }

    @Test("an answer below the threshold is not confident")
    func belowThreshold() async {
        // "Hello" is English at about 0.13: identified, but not with confidence.
        let detector = NLLanguageDetector(confidence: 0.8)
        #expect(await detector.identify("Hello") == "en")
        #expect(await detector.identifyConfident("Hello") == nil)
        #expect(await NLLanguageDetector(confidence: 0.1).identifyConfident("Hello") == "en")
    }
}
