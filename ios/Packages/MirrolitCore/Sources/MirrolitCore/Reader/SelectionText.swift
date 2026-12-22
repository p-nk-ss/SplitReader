import Foundation

/// The word a press selects in text that does not put spaces between words (Chinese, Japanese): the
/// system's word segmentation, behind a seam so tests can script it.
public protocol WordTokenizer: Sendable {
    /// The UTF-16 range of the word token holding the character at `utf16Offset` of `text`, the text
    /// segmented as `language` (a language code); nil when that character is in no word (punctuation,
    /// a space).
    func word(in text: String, at utf16Offset: Int, language: String) -> Range<Int>?
}

/// `CFStringTokenizer` by words in the language's locale: ICU's dictionary segmentation of Han and
/// kana (Foundation only, so Core keeps building on macOS). Punctuation and spaces are in no token.
public struct SystemWordTokenizer: WordTokenizer {
    public init() {}

    public func word(in text: String, at utf16Offset: Int, language: String) -> Range<Int>? {
        let length = text.utf16.count
        guard utf16Offset >= 0, utf16Offset < length else { return nil }
        let tokenizer = CFStringTokenizerCreate(
            nil, text as CFString, CFRange(location: 0, length: length), kCFStringTokenizerUnitWord,
            Locale(identifier: language) as CFLocale
        )
        guard CFStringTokenizerGoToTokenAtIndex(tokenizer, utf16Offset) != [] else { return nil }
        let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
        guard range.location != kCFNotFound, range.length > 0 else { return nil }
        return range.location..<(range.location + range.length)
    }
}

/// The text rules of the reader's selection: which characters a long press selects
/// (`ReaderPane.kt` ParagraphItem onLongPress), where a dragged handle snaps (`ReaderSelection.kt`
/// snapToWordStart/End), the range a drag reports (`ReaderViewModel.updateWordSelectionRange`) and
/// the language a lookup translates from (`ReaderViewModel.selectWord`, `popupReason`).
///
/// Every offset is a UTF-16 unit (Kotlin's `Char`, `NSLayoutManager`'s character index).
public enum SelectionText {

    /// Reader notes §7.1 item 2: the offset clamped to the last character; expanded to whitespace
    /// both ways; trimmed of non-letter-or-digit characters at both ends (Kotlin's per-`Char`
    /// `isWhitespace` / `isLetterOrDigit`). Nil when nothing is left.
    ///
    /// Differs from Kotlin in one way: the ends are widened to whole characters (grapheme clusters,
    /// within the whitespace-bounded run), so a combining mark that ends a word ("café" written
    /// with U+0301, Hindi "नमस्ते") stays with its letter — Kotlin's trim drops it. A surrogate pair
    /// is never split either way (both halves are neither letters nor whitespace for Kotlin). By the
    /// same widening a trailing zero-width joiner or non-joiner, or a variation selector, is kept
    /// with the character before it (it is part of that grapheme cluster; Kotlin drops it).
    public static func word(in text: String, at utf16Offset: Int) -> Range<Int>? {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return nil }
        let offset = min(max(utf16Offset, 0), units.count - 1)
        var runStart = offset
        while runStart > 0, !isWhitespace(units[runStart - 1]) { runStart -= 1 }
        var runEnd = offset
        while runEnd < units.count, !isWhitespace(units[runEnd]) { runEnd += 1 }
        var start = runStart, end = runEnd
        while start < end, !isLetterOrDigit(units[start]) { start += 1 }
        while end > start, !isLetterOrDigit(units[end - 1]) { end -= 1 }
        guard start < end else { return nil }
        let ns = text as NSString
        start = max(ns.rangeOfComposedCharacterSequence(at: start).location, runStart)
        end = min(NSMaxRange(ns.rangeOfComposedCharacterSequence(at: end - 1)), runEnd)
        return start..<end
    }

    /// The word a press at `utf16Offset` selects in a paragraph in `language` (`pressLanguage`; nil
    /// when unknown). Chinese and Japanese (`segmentsWords`) put no spaces between words, so there the
    /// pressed word is the `tokenizer`'s token holding the pressed character (the offset clamped to
    /// the last character, as above), widened to whole characters; punctuation, a miss, or a token
    /// with no letter or digit selects nothing. Every other language — and no language — takes
    /// `word(in:at:)` unchanged and never asks the tokenizer (the user's answer of 2026-12-19; Android
    /// selects the whole run in CJK text).
    public static func word(
        in text: String, at utf16Offset: Int, language: String?,
        tokenizer: any WordTokenizer = SystemWordTokenizer()
    ) -> Range<Int>? {
        guard let language, segmentsWords(language) else { return word(in: text, at: utf16Offset) }
        let units = Array(text.utf16)
        guard !units.isEmpty else { return nil }
        let offset = min(max(utf16Offset, 0), units.count - 1)
        guard let token = tokenizer.word(in: text, at: offset, language: language),
              token.lowerBound >= 0, token.upperBound <= units.count, token.contains(offset),
              String(decoding: units[token], as: UTF16.self).unicodeScalars.contains(where: isLetterOrDigit)
        else { return nil }
        let ns = text as NSString
        let start = ns.rangeOfComposedCharacterSequence(at: token.lowerBound).location
        let end = NSMaxRange(ns.rangeOfComposedCharacterSequence(at: token.upperBound - 1))
        return start..<end
    }

    /// Chinese and Japanese, in any script but Latin ("zh", "zh-Hant", "ja"; not "zh-Latn"): languages
    /// whose words a press finds with the tokenizer.
    public static func segmentsWords(_ language: String) -> Bool {
        let code = language.kotlinLowercased()
        if code.kotlinHasSuffix("-latn") { return false }
        let primary = code.prefix { $0 != "-" }
        return primary == "zh" || primary == "ja"
    }

    /// The language a press in a paragraph segments its words in: the paragraph's own when its note
    /// names one (`wordLanguageCode`, the language its lookup, Save and Listen use), else the book's
    /// original language (`bookCode`, the reader's `OriginalLanguage.code`); nil when neither is known.
    /// The list and the model both ask this, so they agree on whether a press finds a word.
    public static func pressLanguage(note: ParagraphNote?, bookCode: String?) -> String? {
        let code = wordLanguageCode(note: note, bookCode: bookCode ?? "")
        return code.isEmpty ? nil : code
    }

    /// §7.1 item 4: the offset when it is a word boundary, else the nearest boundary before it.
    /// Boundaries are ICU's word boundaries (UAX #29), as Android's `BreakIterator.getWordInstance`:
    /// around every word and every non-word segment (", " is two segments), never inside a
    /// character.
    public static func snapToWordStart(_ text: String, _ offset: Int) -> Int {
        let length = text.utf16.count
        let safe = min(max(offset, 0), length)
        if safe == 0 || safe == length { return safe }
        return segment(text, length, at: safe)?.lowerBound ?? safe
    }

    /// §7.1 item 4: the offset when it is a word boundary, else the nearest boundary after it.
    public static func snapToWordEnd(_ text: String, _ offset: Int) -> Int {
        let length = text.utf16.count
        let safe = min(max(offset, 0), length)
        if safe == 0 || safe == length { return safe }
        guard let segment = segment(text, length, at: safe) else { return safe }
        return segment.lowerBound == safe ? safe : segment.upperBound
    }

    /// §7.1 item 4's "keep one character" for a dragged start handle: the start of the whole
    /// character (a surrogate pair, a letter with its combining marks) that ends at `offset` — where
    /// Kotlin's `other - 1` may land inside it. 0 at or before the text's start.
    public static func characterBoundary(before offset: Int, in text: String) -> Int {
        let ns = text as NSString
        let safe = min(offset, ns.length)
        guard safe > 0 else { return 0 }
        return ns.rangeOfComposedCharacterSequence(at: safe - 1).location
    }

    /// The end handle's counterpart: the end of the whole character that starts at `offset` (Kotlin
    /// `other + 1`). The text's length at or after its end.
    public static func characterBoundary(after offset: Int, in text: String) -> Int {
        let ns = text as NSString
        let safe = max(offset, 0)
        guard safe < ns.length else { return ns.length }
        return NSMaxRange(ns.rangeOfComposedCharacterSequence(at: safe))
    }

    /// §7.1 item 5: the range clamped to the text; nil when it is empty, unchanged from `current`,
    /// or only whitespace. The text is the range's substring trimmed (Kotlin `trim`); the type is
    /// `.sentence` when that text holds whitespace, else `.word`. The range itself is not trimmed.
    /// (Keeping one character while a handle is dragged is the gesture's job, as on Android.)
    public static func range(
        in text: String, start: Int, end: Int, current: Range<Int>
    ) -> (text: String, range: Range<Int>, type: SelectionType)? {
        let units = Array(text.utf16)
        let safeStart = min(max(start, 0), units.count)
        let safeEnd = min(max(end, safeStart), units.count)
        guard safeEnd > safeStart else { return nil }
        guard safeStart != current.lowerBound || safeEnd != current.upperBound else { return nil }
        let substring = String(decoding: units[safeStart..<safeEnd], as: UTF16.self).kotlinTrim()
        guard !substring.isEmpty else { return nil }
        let type: SelectionType = substring.utf16.contains(where: isWhitespace) ? .sentence : .word
        return (substring, safeStart..<safeEnd, type)
    }

    /// §7.2 item 8: the language a lookup in this paragraph translates from, or — when the paragraph
    /// is shown as it is — no language and the reason (Kotlin `popupReason`). No note: the book's
    /// language when it can be translated (`bookSource`), else nil with no reason (the selection
    /// translator's generic text).
    public static func lookup(
        note: ParagraphNote?, bookSource: Language?, target: Language
    ) -> (source: Language?, reason: String?) {
        switch note {
        case let .translatedFrom(language):
            (language, nil)
        case let .needsModel(language, _):
            (nil, "\(LanguageName.english(language.code)) paragraph — tap Download and translate beside it")
        case let .original(code):
            (nil, code == target.code
                ? "Already in \(LanguageName.english(target.code))"
                : "\(LanguageName.english(code)) isn't supported for translation")
        case nil:
            (bookSource, nil)
        }
    }

    // MARK: Private

    /// The word-boundary segment that holds the character at `offset` (CFStringTokenizer's word
    /// boundaries: every character belongs to one segment, words and non-words alike).
    private static func segment(_ text: String, _ length: Int, at offset: Int) -> Range<Int>? {
        let tokenizer = CFStringTokenizerCreate(
            nil, text as CFString, CFRange(location: 0, length: length), kCFStringTokenizerUnitWordBoundary, nil
        )
        guard CFStringTokenizerGoToTokenAtIndex(tokenizer, offset) != [] else { return nil }
        let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
        return range.location..<(range.location + range.length)
    }

    /// Kotlin `Char.isWhitespace()` on one UTF-16 unit (a surrogate half never is).
    private static func isWhitespace(_ unit: UTF16.CodeUnit) -> Bool {
        Unicode.Scalar(unit)?.isKotlinWhitespace ?? false
    }

    /// A letter or a decimal digit, by the whole scalar: a token of supplementary-plane Han (𠮷) is a
    /// word, where the per-unit test sees two surrogate halves.
    private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: true
        default: false
        }
    }

    /// Kotlin `Char.isLetterOrDigit()` on one UTF-16 unit (a surrogate half never is).
    private static func isLetterOrDigit(_ unit: UTF16.CodeUnit) -> Bool {
        utf16UnitIsLetter(unit) || utf16UnitIsDigit(unit)
    }
}
