import Foundation

/// Splits a paragraph into sentences for the on-device engine, and joins their translations
/// (`domain/translator/Sentences.kt`).
///
/// Offline HQ does not split on "。": a Chinese chapter written as one paragraph went in as a single
/// "sentence", and Japanese sentences came back glued together. Chinese and Japanese sources are
/// always split. Any other paragraph longer than `MAX_PIECE` is split too: Offline HQ dropped the end
/// or the middle of sentences of ~600 chars, while pieces of at most 300 came back whole. A full stop
/// after a known abbreviation (`Abbreviations`, the lists Offline HQ reads) is not a break.
///
/// Sentence boundaries come from Foundation's sentence enumeration (Android: `BreakIterator`); the
/// abbreviation merge and the cut rules after it are Android's. Every length and cut index is in
/// UTF-16 units, as Kotlin's.
public enum Sentences {
    /// The longest piece sent to an on-device engine; a longer sentence is cut at a comma or a space.
    public static let MAX_PIECE = 300

    private static let unspaced: Set<Language> = [.chinese, .japanese]

    public static func needsSplitting(_ text: String, _ source: Language) -> Bool {
        unspaced.contains(source) || text.utf16Length > MAX_PIECE
    }

    /// The pieces of `text`, in order; concatenated they are `text` exactly, minus the blank pieces
    /// (whitespace-only runs between sentences), which are dropped.
    ///
    /// `source` names the language for parity with Android; Foundation's sentence enumeration takes
    /// no locale (its `.localized` option means the device's), so the boundaries are the root
    /// rules for every language, as `BreakIterator`'s are apart from its data.
    public static func split(
        _ text: String,
        _ source: Language,
        maxChars: Int = MAX_PIECE,
        abbreviations: Abbreviations = .none
    ) -> [String] {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return [] }
        var sentences: [String] = []
        for range in sentenceRanges(text, length: units.count) {
            let sentence = String(decoding: units[range], as: UTF16.self)
            if let last = sentences.last, abbreviations.holds(last, next: sentence) {
                sentences[sentences.count - 1] = last + sentence
            } else {
                sentences.append(sentence)
            }
        }
        return sentences.flatMap { cut($0, maxChars: maxChars) }.filter { !$0.kotlinIsBlank }
    }

    /// `text` translated a piece at a time, line by line: verse and epigraphs keep their line breaks
    /// (`\r\n`, `\n` and `\r`, each copied as it was), blank lines and leading indentation; a line's
    /// trailing whitespace is dropped (`join` trims). Pieces are translated one after another.
    public static func translateInPieces(
        _ text: String,
        _ source: Language,
        _ target: Language,
        _ abbreviations: Abbreviations,
        translate: (String) async throws -> String
    ) async throws -> String {
        let units = Array(text.utf16)
        var out = ""
        var start = 0
        for lineBreak in lineBreaks(units) + [nil] {
            let end = lineBreak?.lowerBound ?? units.count
            let line = String(decoding: units[start..<end], as: UTF16.self)
            if line.kotlinIsBlank {
                out += line
            } else {
                var pieces: [String] = []
                for piece in split(line, source, abbreviations: abbreviations) {
                    pieces.append(try await translate(piece))
                }
                out += String(String.UnicodeScalarView(line.unicodeScalars.prefix { $0.isKotlinWhitespace }))
                out += join(pieces, target)
            }
            if let lineBreak {
                out += String(decoding: units[lineBreak], as: UTF16.self)
                start = lineBreak.upperBound
            }
        }
        return out
    }

    /// Translated pieces as one paragraph: spaced, except into a language written without spaces.
    public static func join(_ pieces: [String], _ target: Language) -> String {
        pieces.map { $0.kotlinTrim() }.filter { !$0.isEmpty }
            .joined(separator: unspaced.contains(target) ? "" : " ")
    }

    // MARK: - Internals

    /// The sentences of `text` as UTF-16 ranges that tile `0..<length`: each runs from where
    /// Foundation starts it to where the next one starts, so a gap Foundation leaves out goes to the
    /// sentence before it (and a leading one to the first).
    private static func sentenceRanges(_ text: String, length: Int) -> [Range<Int>] {
        var starts: [Int] = [0]
        (text as NSString).enumerateSubstrings(
            in: NSRange(location: 0, length: length),
            options: [.bySentences, .substringNotRequired]
        ) { _, _, enclosing, _ in
            if enclosing.location > starts[starts.count - 1], enclosing.location < length {
                starts.append(enclosing.location)
            }
        }
        return starts.indices.map { i in starts[i]..<(i + 1 < starts.count ? starts[i + 1] : length) }
    }

    /// The ranges of `\r\n`, `\n` and `\r` in `units`, in order (Kotlin `Regex("\r\n|\n|\r")`).
    static func lineBreaks(_ units: [UInt16]) -> [Range<Int>] {
        var breaks: [Range<Int>] = []
        var i = 0
        while i < units.count {
            switch units[i] {
            case 0x0D where i + 1 < units.count && units[i + 1] == 0x0A:
                breaks.append(i..<(i + 2)); i += 2
            case 0x0A, 0x0D:
                breaks.append(i..<(i + 1)); i += 1
            default:
                i += 1
            }
        }
        return breaks
    }

    /// Break tiers, strongest first: a clause, then a comma, then a space. A cut at a plain space
    /// mid-clause ("to take | possession") comes back with a full stop.
    private static let breaks: [Set<UInt16>] = ["；：;:—؛", "，、,،", " \u{3000}"].map { Set($0.utf16) }

    private static func cut(_ sentence: String, maxChars: Int) -> [String] {
        let units = Array(sentence.utf16)
        if units.count <= maxChars { return [sentence] }
        // Two units keep a surrogate pair whole even when a caller asks for less.
        let maxChars = max(maxChars, 2)
        var pieces: [String] = []
        var start = 0
        while units.count - start > maxChars {
            let window = start..<(start + maxChars)
            // The strongest break in the second half of the window; else a cut at `maxChars`.
            var at = breaks.lazy.compactMap { tier -> Int? in
                guard let i = window.reversed().first(where: { tier.contains(units[$0]) }),
                      i - start >= maxChars / 2 else { return nil }
                return i + 1
            }.first ?? window.upperBound
            // Never between the halves of a character outside the BMP: the engine would get, and
            // give back, two broken halves.
            if UTF16.isLeadSurrogate(units[at - 1]) && UTF16.isTrailSurrogate(units[at]) { at -= 1 }
            pieces.append(String(decoding: units[start..<at], as: UTF16.self))
            start = at
        }
        if start < units.count { pieces.append(String(decoding: units[start...], as: UTF16.self)) }
        return pieces
    }
}

/// Words whose full stop does not end a sentence ("Mrs. Long"), in Moses' `nonbreaking_prefix`
/// format: one word per line, `#` comments, and `word #NUMERIC_ONLY#` for words that hold only before
/// a number ("No. 5") (`domain/translator/Abbreviations.kt`). The same lists Offline HQ reads, so
/// both splitters agree. Words are compared exactly and case-sensitively.
public struct Abbreviations: Sendable {
    public static let none = Abbreviations(always: [], beforeNumber: [])

    private let alwaysKeys: Set<ExactKey>
    private let beforeNumberKeys: Set<ExactKey>

    private init(always: [String], beforeNumber: [String]) {
        alwaysKeys = Set(always.map(ExactKey.init))
        beforeNumberKeys = Set(beforeNumber.map(ExactKey.init))
    }

    /// The words that always hold.
    public var always: Set<String> { Set(alwaysKeys.map(\.string)) }
    /// The words that hold only before a number.
    public var beforeNumber: Set<String> { Set(beforeNumberKeys.map(\.string)) }

    public static func parse(_ text: String) -> Abbreviations {
        var always: [String] = [], beforeNumber: [String] = []
        let units = Array(text.utf16)
        var start = 0
        for lineBreak in Sentences.lineBreaks(units) + [nil] {
            let end = lineBreak?.lowerBound ?? units.count
            let line = String(decoding: units[start..<end], as: UTF16.self).kotlinTrim()
            start = lineBreak?.upperBound ?? units.count
            if line.isEmpty || line.unicodeScalars.first == "#" { continue }
            let word = line.kotlinSubstringBefore("#").kotlinTrim()
            if line.kotlinContains("#NUMERIC_ONLY#") { beforeNumber.append(word) } else { always.append(word) }
        }
        return Abbreviations(always: always, beforeNumber: beforeNumber)
    }

    /// Whether the full stop ending `sentence` belongs to an abbreviation, given the text that follows.
    public func holds(_ sentence: String, next: String) -> Bool {
        let s = Array(sentence.kotlinTrimEnd().utf16)
        guard let dot = s.indices.last, s[dot] == 0x2E else { return false }
        // The word before the full stop: after the last whitespace, leading non-letters/digits trimmed.
        var from = dot
        while from > 0, !Self.isWhitespace(s[from - 1]) { from -= 1 }
        while from < dot, !(utf16UnitIsLetter(s[from]) || utf16UnitIsDigit(s[from])) { from += 1 }
        guard from < dot else { return false }
        let word = ExactKey(String(decoding: s[from..<dot], as: UTF16.self))
        if alwaysKeys.contains(word) { return true }
        return beforeNumberKeys.contains(word) && next.kotlinTrimStart().utf16.first.map(utf16UnitIsDigit) == true
    }

    /// Kotlin `Char.isWhitespace()` of one UTF-16 unit (every such Char is in the BMP).
    private static func isWhitespace(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit)?.isKotlinWhitespace ?? false
    }
}

/// The `Abbreviations` of a source language; `.none` when there is no list.
public protocol AbbreviationSource: Sendable {
    func forLanguage(_ language: Language) -> Abbreviations
}
