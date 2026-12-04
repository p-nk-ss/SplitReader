import Foundation

/// Detects the language a book is written in: identifies `SAMPLES` stretches of prose taken evenly
/// across the whole book and takes the majority (`domain/usecase/DetectBookLanguageUseCase.kt`).
///
/// One stretch from the start was not enough (found with 25 books, 2026-11-04): Don Quixote opens with
/// Latin epigraphs and Rashomon with an English digitizer's note, and both came out English. A vote
/// across the book outweighs such a start, a quoted passage or a licence at the end.
public struct DetectBookLanguageUseCase: Sendable {
    public static let SAMPLES = 7
    /// Long enough for a confident answer, short enough that one stretch stays in one language.
    public static let SAMPLE_CHARS = 300
    /// Shorter paragraphs are mostly headings, names and dialogue tags, which mislead the detector.
    public static let MIN_PARAGRAPH = 40

    private let detector: any LanguageDetector

    public init(detector: any LanguageDetector) {
        self.detector = detector
    }

    public func callAsFunction(_ book: Book) async -> SourceDetection {
        let samples = Self.languageSamples(book)
        var votes: [String] = []
        for sample in samples {
            if let tag = await detector.identify(sample) { votes.append(SourceDetection.normalizeTag(tag)) }
        }
        // A tie goes to the language seen first, i.e. nearer the book's start (Kotlin's eachCount
        // keeps first-seen order and maxBy takes the first maximum). It takes a 3/3/1 split to matter.
        var order: [String] = []
        var counts: [String: Int] = [:]
        for vote in votes {
            if counts[vote] == nil { order.append(vote) }
            counts[vote, default: 0] += 1
        }
        var winner: String?
        for tag in order where winner == nil || counts[tag]! > counts[winner!]! { winner = tag }
        guard let winner else { return .unknown }
        return SourceDetection.fromTag(winner)
    }

    /// Up to `SAMPLES` stretches of `SAMPLE_CHARS` characters (UTF-16 units, as Kotlin's), spread
    /// evenly over the book's text by length, not by paragraph count: Rashomon is two English notes
    /// and then the whole story as one 6,000-character paragraph, and spread over paragraphs the notes
    /// won two votes of three.
    ///
    /// From paragraphs of at least `MIN_PARAGRAPH` characters, unless there is too little of them
    /// (verse, plays): then every line. The first and last 5% of the text are skipped when it is
    /// long enough (front matter, licences). Empty only for a book with no text at all.
    public static func languageSamples(_ book: Book) -> [String] {
        let lines = book.chapters.flatMap(\.paragraphs).map { $0.kotlinTrim() }.filter { !$0.isEmpty }
        // Weighted: 30 kana and kanji are a long line (a book of short Japanese poems and a long English
        // note came out English when only the note counted as prose).
        let long = lines.filter { ParagraphLanguage.weightedLength($0, cap: MIN_PARAGRAPH) >= MIN_PARAGRAPH }
        // Verse and plays are short lines; with too little long prose, sample every line instead.
        let longWeight = long.reduce(0) { $0 + ParagraphLanguage.weightedLength($1) }
        let prose = longWeight >= SAMPLES * SAMPLE_CHARS / 2 ? long : lines
        if prose.isEmpty { return [] }
        let text = Array(prose.joined(separator: "\n").utf16)
        let trim = text.count >= 2 * SAMPLES * SAMPLE_CHARS ? text.count / 20 : 0
        let span = text.count - 2 * trim
        let count = min(max(span / SAMPLE_CHARS, 1), SAMPLES)
        return (0..<count).map { k in
            let start = trim + k * span / count
            return substring(text, start, min(start + SAMPLE_CHARS, text.count))
        }
    }

    /// Kotlin `substring(start, end)` on UTF-16 units. A Swift String cannot hold a lone surrogate:
    /// a half pair at either cut is dropped (as `takeUTF16` does), not decoded as U+FFFD.
    private static func substring(_ units: [UTF16.CodeUnit], _ start: Int, _ end: Int) -> String {
        var from = start, to = end
        if from < to, UTF16.isTrailSurrogate(units[from]) { from += 1 }
        if from < to, UTF16.isLeadSurrogate(units[to - 1]) { to -= 1 }
        return String(decoding: units[from..<to], as: UTF16.self)
    }
}
