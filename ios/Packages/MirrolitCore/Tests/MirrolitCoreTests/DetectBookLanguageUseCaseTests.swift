import Foundation
import Testing
@testable import MirrolitCore

/// `DetectBookLanguageUseCaseTest.kt`, every case under its Kotlin name.
@Suite struct DetectBookLanguageUseCaseTests {

    /// Answers `identify` through `answer` and records what it was asked.
    private actor Scripted: LanguageDetector {
        let answer: @Sendable (String) -> String?
        private(set) var asked: [String] = []
        init(_ answer: @escaping @Sendable (String) -> String?) { self.answer = answer }
        func identify(_ text: String) async -> String? {
            asked.append(text)
            return answer(text)
        }
        func identifyConfident(_ text: String) async -> String? {
            Issue.record("the paragraph-level call")
            return nil
        }
    }

    private func book(_ paragraphs: [String]) -> Book {
        Book(title: "T", author: "A", chapters: [Chapter(index: 0, title: "C", paragraphs: paragraphs)], filePath: "/b")
    }

    private func prose(_ tag: String, _ n: Int) -> [String] {
        (0..<n).map { "\(tag) \($0) " + String(repeating: "x", count: 60) }
    }

    @Test("a book with no text is Unknown and the detector is never asked")
    func noText() async {
        let detector = Scripted { _ in "en" }
        let result = await DetectBookLanguageUseCase(detector: detector)(book(["", "   ", "\n"]))
        #expect(result == .unknown)
        #expect(await detector.asked.isEmpty)
    }

    /// Verse and plays have short lines; a long-paragraph filter alone left them undetected and untranslated.
    @Test("a book of short lines is still detected")
    func shortLines() async {
        let verse = (0..<120).map { "Мой дядя самых честных правил \($0)" }
        let detector = Scripted { _ in "ru" }
        #expect(await DetectBookLanguageUseCase(detector: detector)(book(verse)) == .supported(.russian))
        #expect(await !detector.asked.isEmpty)
    }

    /// A collection of short Japanese poems with a long English translator's note (review, 2026-11-06): every
    /// poem is under 40 characters, so the note alone counted as "prose" and the book came out English.
    /// 30 kana and kanji are a long line, not a short one.
    @Test("short Japanese lines are prose, not outvoted by an English note")
    func japaneseLines() async {
        let poems = (0..<60).map { "古池や蛙飛び込む水の音、静かな夜の庭に月の光が落ちる\($0)" }
        let note = (0..<12).map { "This translator's note explains the meter and the seasonal words of each poem in some detail, \($0)." }
        let detector = Scripted { text in
            let latin = text.utf16.filter { (0x61...0x7A).contains($0) }.count
            return latin > text.utf16Length / 2 ? "en" : "ja"
        }
        #expect(await DetectBookLanguageUseCase(detector: detector)(book(note + poems)) == .supported(.japanese))
    }

    /// ML Kit tags romanised text ("hi-Latn"); the translators expect Hindi in Devanagari, so it isn't Hindi to them.
    @Test("a romanised non-Latin language is Unsupported")
    func romanised() async {
        let result = await DetectBookLanguageUseCase(detector: Scripted { _ in "hi-Latn" })(book(prose("p", 20)))
        #expect(result == .unsupported("hi-latn"))
    }

    @Test("a script tag on a Latin-script language still counts as the language")
    func latinScriptTag() async {
        let result = await DetectBookLanguageUseCase(detector: Scripted { _ in "de-Latn" })(book(prose("p", 20)))
        #expect(result == .supported(.german))
    }

    @Test("a majority outside the supported languages is Unsupported with its code")
    func unsupportedMajority() async {
        let detector = Scripted { $0.hasPrefix("en") ? "en" : "fi" }
        let result = await DetectBookLanguageUseCase(detector: detector)(book(prose("en", 5) + prose("fi", 95)))
        #expect(result == .unsupported("fi"))
    }

    @Test("undetermined stretches don't vote")
    func undeterminedDoNotVote() async {
        // Kotlin answers null only for a stretch that starts with "q"; no stretch does (they start
        // mid-line), so its assertion held with unknown stretches voting. Any "q" in the stretch here.
        let detector = Scripted { $0.contains("q") ? nil : "de" }
        let result = await DetectBookLanguageUseCase(detector: detector)(book(prose("q", 60) + prose("de", 40)))
        #expect(result == .supported(.german))
    }

    @Test("samples come from across the book, not its start")
    func samplesAcrossTheBook() throws {
        let samples = DetectBookLanguageUseCase.languageSamples(book((0..<200).map { "para\($0) " + String(repeating: "y", count: 60) }))
        #expect(samples.count == DetectBookLanguageUseCase.SAMPLES)
        let firsts = try samples.map { sample in
            let match = try #require(sample.firstMatch(of: /para(\d+)/))
            return try #require(Int(match.1))
        }
        #expect(try #require(firsts.first) >= 10, "first sample starts in the skipped front matter: \(firsts)")
        #expect(try #require(firsts.last) >= 140, "samples don't reach the last third: \(firsts)")
    }

    /// Rashomon (Gutenberg #1982): two English notes, then the whole story as one long paragraph.
    /// Spread over paragraphs the notes won two of three votes; spread over the text, the story wins.
    @Test("one long paragraph outweighs a few short ones in another language")
    func longParagraphWins() async {
        let notes = (0..<2).map { "This file is encoded in Japanese and was taken from a 1917 edition, note \($0). " + String(repeating: "z", count: 200) }
        let story = String(repeating: "或日の暮方の事である。一人の下人が、羅生門の下で雨やみを待っていた。", count: 150)
        // On the device ML Kit called a stretch of 271 English + 329 Japanese characters English; model
        // that: Japanese only when it clearly dominates.
        let detector = Scripted { s in
            let cjk = s.unicodeScalars.filter { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }.count
            let latin = s.unicodeScalars.filter { ("A"..."Z").contains($0) || ("a"..."z").contains($0) }.count
            return cjk > 2 * latin ? "ja" : "en"
        }
        #expect(await DetectBookLanguageUseCase(detector: detector)(book(notes + [story])) == .supported(.japanese))
    }
}
