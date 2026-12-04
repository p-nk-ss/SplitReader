import Foundation
import Testing
@testable import MirrolitCore

/// `ParagraphLanguageTest.kt`, every case under its Kotlin name.
@Suite struct ParagraphLanguageTests {

    /// Answers `identifyConfident` with a fixed tag and records what it was asked.
    private actor Confident: LanguageDetector {
        let answer: String?
        private(set) var asked: [String] = []
        init(_ answer: String?) { self.answer = answer }
        func identify(_ text: String) async -> String? {
            Issue.record("the book-level call")
            return nil
        }
        func identifyConfident(_ text: String) async -> String? {
            asked.append(text)
            return answer
        }
    }

    private let long = "Ein ganzer Absatz in einer anderen Sprache, lang genug für eine sichere Erkennung."

    private func decide(_ answer: String?, _ text: String? = nil) async -> ParagraphLanguage.Decision {
        await ParagraphLanguage(detector: Confident(answer)).decide(text ?? long, book: .english, target: .russian)
    }

    @Test("a paragraph in the book's language is the book's")
    func bookLanguage() async {
        #expect(await decide("en") == .book)
    }

    @Test("a paragraph in another supported language is translated from it")
    func otherSupported() async {
        #expect(await decide("de") == .other(.german))
    }

    @Test("a paragraph already in the target language is kept")
    func targetKept() async {
        #expect(await decide("ru") == .keep("ru"))
    }

    @Test("a paragraph in an unsupported language is kept")
    func unsupportedKept() async {
        #expect(await decide("la") == .keep("la"))
    }

    @Test("an unsure answer leaves the paragraph to the book's language")
    func unsure() async {
        #expect(await decide(nil) == .book)
    }

    @Test("short lines are never rerouted, and the detector isn't asked")
    func shortLines() async {
        let detector = Confident("de")
        let d = await ParagraphLanguage(detector: detector).decide("Ja, natürlich!", book: .english, target: .russian)
        #expect(d == .book)
        #expect(await detector.asked.isEmpty)
    }

    @Test("a paragraph in what the whole book was detected as is the book's, when the reader chose another language")
    func bookDetectedAs() async {
        // A Belarusian book the reader reads as Russian: its paragraphs detect as "be", and must
        // not each show "BE · not translated".
        let d = await ParagraphLanguage(detector: Confident("be"))
            .decide(long, book: .russian, target: .english, bookDetectedAs: "be")
        #expect(d == .book)
    }

    @Test("the detector is asked once per text, with at most the first thousand characters")
    func askedOnce() async {
        let detector = Confident("de")
        let pl = ParagraphLanguage(detector: detector)
        let chapter = String(repeating: long, count: 40)
        _ = await pl.decide(chapter, book: .english, target: .russian)
        _ = await pl.decide(chapter, book: .english, target: .russian)
        let asked = await detector.asked
        #expect(asked.count == 1)
        #expect(asked.first.map { $0.utf16Length <= 1000 } == true)
    }

    // ── CJK (2026-11-06): 49 Chinese characters are a long sentence, not a "short line" ──
    // In an English book they went to EN→RU as if English and came out as garbage.

    @Test("a Chinese sentence of fifty characters is told apart, though under sixty characters")
    func chineseSentence() async {
        let zh = "此開卷第一回也。作者自云：因曾歷過一番夢幻之後，故將真事隱去，而借通靈之說，撰此《石頭記》一書也。"
        #expect(await ParagraphLanguage(detector: Confident("zh")).decide(zh, book: .english, target: .russian) == .other(.chinese))
    }

    @Test("a Japanese sentence is told apart too, but a two-word reply still isn't")
    func japaneseSentence() async {
        let ja = "或日の暮方の事である。一人の下人が、羅生門の下で雨やみを待っていた。"
        #expect(await ParagraphLanguage(detector: Confident("ja")).decide(ja, book: .english, target: .russian) == .other(.japanese))
        let detector = Confident("ja")
        #expect(await ParagraphLanguage(detector: detector).decide("はい、そうです。", book: .english, target: .russian) == .book)
        #expect(await detector.asked.isEmpty)
    }

    @Test("twenty Han characters reach the bar, nineteen don't")
    func twentyHan() async {
        let nineteen = Confident("zh")
        #expect(await ParagraphLanguage(detector: nineteen).decide(String(repeating: "天", count: 19), book: .english, target: .russian) == .book)
        #expect(await nineteen.asked.isEmpty)
        let twenty = Confident("zh")
        _ = await ParagraphLanguage(detector: twenty).decide(String(repeating: "天", count: 20), book: .english, target: .russian)
        #expect(await twenty.asked.count == 1)
    }

    @Test("a character outside the BMP counts once, and CJK punctuation as a letter")
    func weights() {
        #expect(ParagraphLanguage.weightedLength("𠀀") == 3)
        #expect(ParagraphLanguage.weightedLength("。、「」ー") == 5)
    }

    @Test("romanised text of a non-Latin language is kept, not translated as that language")
    func romanised() async {
        #expect(await decide("hi-Latn") == .keep("hi-latn"))
    }
}
