import Foundation
import Testing
@testable import MirrolitCore

/// `SelectionText`: the word a long press selects (`ReaderPane.kt` onLongPress), where a dragged
/// handle snaps (`ReaderSelection.kt` snapToWordStart/End), the range a drag reports
/// (`ReaderViewModel.updateWordSelectionRange`) and the language a lookup translates from
/// (`ReaderViewModel.selectWord`, `popupReason`). Offsets are UTF-16 units.
struct SelectionTextTests {

    /// The selected text, for readable failures.
    private func word(_ text: String, _ offset: Int) -> String? {
        SelectionText.word(in: text, at: offset).map { range in
            String(decoding: Array(text.utf16)[range], as: UTF16.self)
        }
    }

    // MARK: word(in:at:)

    @Test("a press in the middle, on the first and on the last character selects the whole word")
    func wordInTheMiddleAndAtTheEnds() {
        let text = "The quick brown fox"
        #expect(SelectionText.word(in: text, at: 6) == 4..<9)
        #expect(SelectionText.word(in: text, at: 0) == 0..<3)
        #expect(SelectionText.word(in: text, at: 18) == 16..<19)
        #expect(SelectionText.word(in: text, at: 4) == 4..<9)
        #expect(SelectionText.word(in: text, at: 8) == 4..<9)
    }

    @Test("a press on a space selects the word before it (Kotlin); on the second of two spaces nothing")
    func pressOnASpace() {
        #expect(SelectionText.word(in: "The quick", at: 3) == 0..<3)
        #expect(SelectionText.word(in: "a  b", at: 2) == nil)
    }

    @Test("punctuation around a word is trimmed: «word», → word")
    func punctuationAround() {
        let text = "He said «word», then"
        #expect(word(text, 10) == "word")
        #expect(SelectionText.word(in: text, at: 10) == 9..<13)
        #expect(SelectionText.word(in: text, at: 8) == 9..<13)
        #expect(SelectionText.word(in: text, at: 14) == 9..<13)
    }

    @Test("an apostrophe, a hyphen and a dash inside a word keep it whole (Kotlin splits only at whitespace)")
    func compounds() {
        #expect(word("a don't b", 3) == "don't")
        #expect(word("a well-known b", 9) == "well-known")
        #expect(word("yes\u{2014}no", 0) == "yes\u{2014}no")
    }

    @Test("digits are a word, with their inner punctuation")
    func digits() {
        let text = "in 1984 and 3.14."
        #expect(SelectionText.word(in: text, at: 5) == 3..<7)
        #expect(SelectionText.word(in: text, at: 16) == 12..<16)
    }

    @Test("only punctuation, an emoji alone and empty text select nothing")
    func nothingToSelect() {
        #expect(SelectionText.word(in: "a ... b", at: 3) == nil)
        #expect(SelectionText.word(in: "\u{2014}", at: 0) == nil)
        #expect(SelectionText.word(in: "go 😀 now", at: 4) == nil)
        #expect(SelectionText.word(in: "", at: 0) == nil)
    }

    @Test("an emoji at the offset: whole characters, never half a surrogate pair")
    func emojiAtTheOffset() {
        let text = "hi😀there you"
        #expect(SelectionText.word(in: text, at: 2) == 0..<9)
        #expect(SelectionText.word(in: text, at: 3) == 0..<9)
        // Kotlin's per-Char test: an emoji's surrogates are not letters, so the edges drop the whole pair.
        #expect(SelectionText.word(in: "😀word😀", at: 1) == 2..<6)
        // A non-BMP letter is two Chars that are not letters either (Kotlin): dropped whole at an edge.
        #expect(SelectionText.word(in: "\u{1D400}bc", at: 0) == 2..<4)
    }

    @Test("a combining mark at the end stays with its letter (Kotlin would drop it)")
    func combiningMarkAtTheOffset() {
        let text = "un cafe\u{301} noir"
        #expect(SelectionText.word(in: text, at: 7) == 3..<8)
        #expect(SelectionText.word(in: text, at: 3) == 3..<8)
        // Hindi: the vowel sign े (U+0947, a mark) ends the word.
        #expect(SelectionText.word(in: "नमस्ते दुनिया", at: 0) == 0..<6)
    }

    @Test("without a Chinese or Japanese language, text with no spaces: a press selects the whole run, inner \"，\" \"。\" \"、\" included, and the run reads as a word, as on Android")
    func chineseRun() throws {
        #expect(SelectionText.word(in: "我爱北京天安门。", at: 3) == 0..<7)
        // 我爱北京，天安门。东京です。: the inner comma and full stop are not whitespace; only the last
        // full stop is trimmed.
        let chinese = "我爱北京，天安门。东京です。"
        #expect(SelectionText.word(in: chinese, at: 1) == 0..<13)
        #expect(SelectionText.word(in: chinese, at: 10) == 0..<13)
        let japanese = "東京は、雨です。"
        #expect(SelectionText.word(in: japanese, at: 5) == 0..<7)
        // The run with its inner punctuation is a word, not a sentence (no whitespace in it).
        let run = try #require(SelectionText.range(in: chinese, start: 0, end: 13, current: 0..<2))
        #expect(run.type == .word)
    }

    @Test("an offset beyond either end is clamped to the text")
    func offsetOutside() {
        #expect(SelectionText.word(in: "word", at: 10) == 0..<4)
        #expect(SelectionText.word(in: "word", at: 4) == 0..<4)
        #expect(SelectionText.word(in: "word", at: -3) == 0..<4)
    }

    @Test("whitespace is Kotlin's: a no-break space separates words, a zero-width space does not")
    func kotlinWhitespace() {
        #expect(SelectionText.word(in: "a\u{00A0}word", at: 3) == 2..<6)
        #expect(SelectionText.word(in: "a\u{200B}word", at: 3) == 0..<6)
    }

    // MARK: word(in:at:language:tokenizer:) — Chinese and Japanese (batch 2, A5)

    /// A tokenizer the test scripts: every call recorded, `answer` decides the token.
    final class FakeTokenizer: WordTokenizer, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [(offset: Int, language: String)] = []
        let answer: @Sendable (Int) -> Range<Int>?

        init(_ answer: @escaping @Sendable (Int) -> Range<Int>?) { self.answer = answer }

        var calls: [(offset: Int, language: String)] { lock.withLock { _calls } }

        func word(in text: String, at utf16Offset: Int, language: String) -> Range<Int>? {
            lock.withLock { _calls.append((utf16Offset, language)) }
            return answer(utf16Offset)
        }
    }

    @Test("in a Chinese or Japanese paragraph a press selects the tokenizer's token holding the pressed character, asked with that language")
    func cjkUsesTheTokenizer() {
        let text = "我今天去北京大学看朋友。"
        let tokenizer = FakeTokenizer { _ in 4..<8 }
        #expect(SelectionText.word(in: text, at: 5, language: "zh", tokenizer: tokenizer) == 4..<8)
        #expect(SelectionText.word(in: text, at: 5, language: "ja", tokenizer: tokenizer) == 4..<8)
        #expect(SelectionText.word(in: text, at: 5, language: "zh-Hant", tokenizer: tokenizer) == 4..<8)
        #expect(tokenizer.calls.map(\.language) == ["zh", "ja", "zh-Hant"])
        #expect(tokenizer.calls.map(\.offset) == [5, 5, 5])
    }

    @Test("in a Chinese paragraph a press on punctuation, a miss, or a token that is not a word selects nothing")
    func cjkPunctuationOrMiss() {
        let text = "我今天去北京大学看朋友。"
        #expect(SelectionText.word(in: text, at: 11, language: "zh", tokenizer: FakeTokenizer { _ in nil }) == nil)
        // A token of punctuation only, or one that does not hold the pressed character.
        #expect(SelectionText.word(in: text, at: 11, language: "zh", tokenizer: FakeTokenizer { _ in 11..<12 }) == nil)
        #expect(SelectionText.word(in: text, at: 5, language: "zh", tokenizer: FakeTokenizer { _ in 0..<1 }) == nil)
        #expect(SelectionText.word(in: text, at: 5, language: "zh", tokenizer: FakeTokenizer { _ in 4..<40 }) == nil)
    }

    @Test("a token of supplementary-plane Han alone (𠮷, two UTF-16 units) is a word")
    func supplementaryHanToken() {
        let text = "𠮷。"
        #expect(SelectionText.word(in: text, at: 1, language: "ja", tokenizer: FakeTokenizer { _ in 0..<2 }) == 0..<2)
    }

    @Test("an offset past the end is clamped to the last character before the tokenizer is asked")
    func cjkClamped() {
        let tokenizer = FakeTokenizer { $0 == 10 ? 9..<11 : nil }
        #expect(SelectionText.word(in: "我今天去北京大学看朋友", at: 40, language: "zh", tokenizer: tokenizer) == 9..<11)
        #expect(tokenizer.calls.map(\.offset) == [10])
    }

    @Test("a Latin paragraph, romanised Chinese and no language never ask the tokenizer and select as before")
    func latinSkipsTheTokenizer() {
        let tokenizer = FakeTokenizer { _ in 0..<1 }
        let text = "The quick brown fox"
        #expect(SelectionText.word(in: text, at: 6, language: "en", tokenizer: tokenizer) == 4..<9)
        #expect(SelectionText.word(in: text, at: 6, language: "zh-Latn", tokenizer: tokenizer) == 4..<9)
        #expect(SelectionText.word(in: text, at: 6, language: nil, tokenizer: tokenizer) == 4..<9)
        #expect(SelectionText.word(in: "我爱北京天安门。", at: 3, language: "ko", tokenizer: tokenizer) == 0..<7)
        #expect(tokenizer.calls.isEmpty, "\(tokenizer.calls)")
    }

    @Test("the system tokenizer: 朋友 in a Chinese sentence and 首都 / 東京 in a Japanese one; the full stop is no word")
    func systemTokenizer() {
        let chinese = "我今天去北京大学看朋友。"
        #expect(SelectionText.word(in: chinese, at: 9, language: "zh") == 9..<11)
        #expect(SelectionText.word(in: chinese, at: 10, language: "zh") == 9..<11)
        #expect(SelectionText.word(in: chinese, at: 11, language: "zh") == nil)
        let japanese = "東京は日本の首都です。"
        #expect(SelectionText.word(in: japanese, at: 7, language: "ja") == 6..<8)
        #expect(SelectionText.word(in: japanese, at: 1, language: "ja") == 0..<2)
        #expect(SelectionText.word(in: japanese, at: 10, language: "ja") == nil)
    }

    @Test("the language a press uses: the paragraph's own when its note names one, else the book's; none without either")
    func pressLanguage() {
        #expect(SelectionText.pressLanguage(note: nil, bookCode: "zh") == "zh")
        #expect(SelectionText.pressLanguage(note: .translatedFrom(.japanese), bookCode: "en") == "ja")
        #expect(SelectionText.pressLanguage(note: .needsModel(.chinese, .bergamot), bookCode: "en") == "zh")
        #expect(SelectionText.pressLanguage(note: .original("ja"), bookCode: "en") == "ja")
        #expect(SelectionText.pressLanguage(note: .translatedFrom(.japanese), bookCode: nil) == "ja")
        #expect(SelectionText.pressLanguage(note: nil, bookCode: nil) == nil)
    }

    // MARK: snapping

    // ICU's word boundaries (UAX #29) of "Hello, world again": 0 5 6 7 12 13 18.
    private let hello = "Hello, world again"

    @Test("snapping inside a word goes to its start or its end")
    func snapInsideAWord() {
        #expect(SelectionText.snapToWordStart(hello, 9) == 7)
        #expect(SelectionText.snapToWordEnd(hello, 9) == 12)
        #expect(SelectionText.snapToWordStart(hello, 15) == 13)
        #expect(SelectionText.snapToWordEnd(hello, 15) == 18)
    }

    @Test("an offset on a boundary stays, also between a comma and a space")
    func snapOnABoundary() {
        #expect(SelectionText.snapToWordStart(hello, 7) == 7)
        #expect(SelectionText.snapToWordEnd(hello, 12) == 12)
        #expect(SelectionText.snapToWordStart(hello, 5) == 5)
        // ", " is two segments for BreakIterator (Foundation's .byWords would give 5 and 7 here).
        #expect(SelectionText.snapToWordStart(hello, 6) == 6)
        #expect(SelectionText.snapToWordEnd(hello, 6) == 6)
    }

    @Test("at 0 and at the length; beyond them clamped; empty text 0")
    func snapAtTheEnds() {
        #expect(SelectionText.snapToWordStart(hello, 0) == 0)
        #expect(SelectionText.snapToWordEnd(hello, 0) == 0)
        #expect(SelectionText.snapToWordStart(hello, 18) == 18)
        #expect(SelectionText.snapToWordEnd(hello, 18) == 18)
        #expect(SelectionText.snapToWordStart(hello, 40) == 18)
        #expect(SelectionText.snapToWordEnd(hello, -2) == 0)
        #expect(SelectionText.snapToWordStart("", 3) == 0)
        #expect(SelectionText.snapToWordEnd("", 3) == 0)
    }

    @Test("an apostrophe joins a word, a hyphen splits it")
    func snapApostropheAndHyphen() {
        let text = "don't well-known"
        #expect(SelectionText.snapToWordEnd(text, 2) == 5)
        #expect(SelectionText.snapToWordStart(text, 4) == 0)
        #expect(SelectionText.snapToWordEnd(text, 8) == 10)
        #expect(SelectionText.snapToWordStart(text, 12) == 11)
    }

    @Test("never inside a surrogate pair or between a letter and its mark")
    func snapWholeCharacters() {
        let emoji = "hi😀there"
        #expect(SelectionText.snapToWordStart(emoji, 3) == 2)
        #expect(SelectionText.snapToWordEnd(emoji, 3) == 4)
        let cafe = "cafe\u{301} au"
        #expect(SelectionText.snapToWordStart(cafe, 4) == 0)
        #expect(SelectionText.snapToWordEnd(cafe, 4) == 5)
    }

    @Test("the one character a dragged handle keeps is a whole character: a surrogate pair, a letter with its mark, a plain letter; clamped at both ends")
    func characterBoundaries() {
        let emoji = "a😀b"  // a | 😀 (2 units) | b
        #expect(SelectionText.characterBoundary(before: 3, in: emoji) == 1)
        #expect(SelectionText.characterBoundary(after: 1, in: emoji) == 3)
        let cafe = "cafe\u{301}s"  // e + U+0301 is units 3…4
        #expect(SelectionText.characterBoundary(before: 5, in: cafe) == 3)
        #expect(SelectionText.characterBoundary(after: 3, in: cafe) == 5)
        #expect(SelectionText.characterBoundary(before: 2, in: "abc") == 1)
        #expect(SelectionText.characterBoundary(after: 1, in: "abc") == 2)
        #expect(SelectionText.characterBoundary(before: 0, in: "abc") == 0)
        #expect(SelectionText.characterBoundary(before: 9, in: "abc") == 2)
        #expect(SelectionText.characterBoundary(after: 3, in: "abc") == 3)
        #expect(SelectionText.characterBoundary(after: -2, in: "abc") == 1)
        #expect(SelectionText.characterBoundary(after: 0, in: "") == 0)
    }

    @Test("Chinese snaps to dictionary words: 我|爱|北京|天安门|。")
    func snapChinese() {
        let text = "我爱北京天安门。"
        #expect(SelectionText.snapToWordStart(text, 3) == 2)
        #expect(SelectionText.snapToWordEnd(text, 3) == 4)
        #expect(SelectionText.snapToWordEnd(text, 5) == 7)
    }

    // MARK: range(in:start:end:current:)

    private let fox = "The quick brown fox"

    @Test("a dragged range reports its trimmed text, a word without whitespace, a sentence with it")
    func rangeTextAndType() throws {
        let sentence = try #require(SelectionText.range(in: fox, start: 4, end: 15, current: 4..<9))
        #expect(sentence.text == "quick brown")
        #expect(sentence.range == 4..<15)
        #expect(sentence.type == .sentence)
        let trimmed = try #require(SelectionText.range(in: fox, start: 3, end: 10, current: 4..<9))
        #expect(trimmed.text == "quick")
        #expect(trimmed.range == 3..<10)
        #expect(trimmed.type == .word)
        let nbsp = try #require(SelectionText.range(in: "a\u{00A0}b c", start: 0, end: 3, current: 0..<1))
        #expect(nbsp.type == .sentence)
    }

    @Test("one character is kept; an empty, reversed, blank or unchanged range reports nothing")
    func rangeKeepsOneCharacter() throws {
        let one = try #require(SelectionText.range(in: fox, start: 4, end: 5, current: 4..<9))
        #expect(one.text == "q")
        #expect(one.range == 4..<5)
        #expect(one.type == .word)
        #expect(SelectionText.range(in: fox, start: 6, end: 6, current: 4..<9) == nil)
        // Reversed: the end is clamped up to the start (Kotlin), not swapped.
        #expect(SelectionText.range(in: fox, start: 10, end: 4, current: 4..<9) == nil)
        #expect(SelectionText.range(in: fox, start: 3, end: 4, current: 4..<9) == nil)
        #expect(SelectionText.range(in: fox, start: 4, end: 9, current: 4..<9) == nil)
    }

    @Test("a range beyond the text is clamped to it")
    func rangeClamped() throws {
        let all = try #require(SelectionText.range(in: fox, start: -3, end: 99, current: 4..<9))
        #expect(all.range == 0..<19)
        #expect(all.text == fox)
        #expect(SelectionText.range(in: fox, start: 99, end: 120, current: 4..<9) == nil)
    }

    // MARK: lookup(note:bookSource:target:)

    @Test("a paragraph translated from another language is looked up in that language")
    func lookupTranslatedFrom() {
        let lookup = SelectionText.lookup(note: .translatedFrom(.german), bookSource: .english, target: .russian)
        #expect(lookup.source == .german)
        #expect(lookup.reason == nil)
    }

    @Test("a paragraph already in the target: no lookup, Already in <Name>")
    func lookupAlreadyInTarget() {
        let lookup = SelectionText.lookup(note: .original("ru"), bookSource: .english, target: .russian)
        #expect(lookup.source == nil)
        #expect(lookup.reason == "Already in Russian")
    }

    @Test("a paragraph in an unsupported language: no lookup, <Name> isn't supported for translation")
    func lookupUnsupported() {
        let latin = SelectionText.lookup(note: .original("la"), bookSource: .english, target: .russian)
        #expect(latin.source == nil)
        #expect(latin.reason == "Latin isn't supported for translation")
        #expect(SelectionText.lookup(note: .original("hi-latn"), bookSource: .english, target: .russian).reason
            == "Hindi (Latin) isn't supported for translation")
        #expect(SelectionText.lookup(note: .original("xx-zz"), bookSource: .english, target: .russian).reason
            == "XX-ZZ isn't supported for translation")
    }

    @Test("a paragraph whose model is missing: no lookup, <Name> paragraph — tap Download and translate beside it")
    func lookupNeedsModel() {
        let lookup = SelectionText.lookup(note: .needsModel(.ukrainian, .bergamot), bookSource: .english, target: .russian)
        #expect(lookup.source == nil)
        #expect(lookup.reason == "Ukrainian paragraph — tap Download and translate beside it")
    }

    @Test("no note: the book's language when it has one, else nothing and no reason")
    func lookupWithoutANote() {
        let book = SelectionText.lookup(note: nil, bookSource: .french, target: .russian)
        #expect(book.source == .french)
        #expect(book.reason == nil)
        let none = SelectionText.lookup(note: nil, bookSource: nil, target: .russian)
        #expect(none.source == nil)
        #expect(none.reason == nil)
    }

    @Test("the reasons name a language as the paragraph note does")
    func languageNames() {
        #expect(LanguageName.english("de") == "German")
        #expect(LanguageName.english("hi-latn") == "Hindi (Latin)")
        #expect(LanguageName.english("xx-zz") == "XX-ZZ")
    }
}
