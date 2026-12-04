import Foundation

/// Which language one paragraph is in, against the book's: a letter quoted in French, a German line
/// in an English novel, a Latin epigraph. Only a long enough paragraph the detector is sure about is
/// rerouted; anything else is the book's, so a short reply or a name never goes astray
/// (`domain/usecase/ParagraphLanguage.kt`).
///
/// An actor: its memory of the detector's answers is its state. One instance per reader (Plan 2B).
public actor ParagraphLanguage {
    public enum Decision: Equatable, Sendable {
        /// In the book's language: translated as usual.
        case book
        /// Shown as it is: already in the target language, or in one that can't be translated (the code).
        case keep(String)
        /// In another supported language: translated from it.
        case other(Language)
    }

    /// Shorter lines (replies, names, headings) are too short to tell a language by reliably.
    public static let MIN_CHARS = 60
    /// A Chinese/Japanese/Korean character carries about a word: it counts as this many letters.
    private static let CJK_WEIGHT = 3
    private static let MAX_SAMPLE = 1000
    private static let CACHE_SIZE = 2000

    private let detector: any LanguageDetector
    /// The detector's answers (nil ones too) by sample, least recently used evicted first.
    private var answers: [String: Answer] = [:]
    private var tick = 0

    private struct Answer {
        var tag: String?
        var used: Int
    }

    public init(detector: any LanguageDetector) {
        self.detector = detector
    }

    /// `bookDetectedAs` is what the whole book was detected as (a normalised tag) when the reader
    /// chose another language for it: paragraphs detected as that are the book's too. Otherwise a
    /// Belarusian book read as Russian would show every paragraph "not translated", and a book
    /// misdetected as Spanish but read as Portuguese would be translated from Spanish after all.
    public func decide(_ text: String, book: Language, target: Language, bookDetectedAs: String? = nil) async -> Decision {
        if Self.weightedLength(text.kotlinTrim(), cap: Self.MIN_CHARS) < Self.MIN_CHARS { return .book }
        guard let tag = await identify(text) else { return .book }
        if let bookDetectedAs, SourceDetection.normalizeTag(tag) == bookDetectedAs { return .book }
        switch SourceDetection.fromTag(tag) {
        case .supported(let language):
            if language == book { return .book }
            if language == target { return .keep(target.code) }
            return .other(language)
        case .unsupported(let code):
            return .keep(code)
        case .unknown:
            return .book
        }
    }

    /// The detector's answer for `text`, remembered: a paragraph comes back on every scroll back,
    /// chapter fill and language change, and asking the detector again each time is pure cost. Only
    /// the start of a long paragraph is sent: a whole chapter as one paragraph says no more than that.
    private func identify(_ text: String) async -> String? {
        let sample = text.takeUTF16(Self.MAX_SAMPLE)
        tick += 1
        if answers[sample] != nil {
            answers[sample]!.used = tick
            return answers[sample]!.tag
        }
        let tag = await detector.identifyConfident(sample)
        tick += 1
        answers[sample] = Answer(tag: tag, used: tick)
        if answers.count > Self.CACHE_SIZE, let eldest = answers.min(by: { $0.value.used < $1.value.used }) {
            answers.removeValue(forKey: eldest.key)
        }
        return tag
    }

    /// Length in "letters" for `MIN_CHARS`: 49 Chinese characters are a long sentence, not a short
    /// line (found 2026-11-06: in an English book such a paragraph went to EN→RU and came out as
    /// garbage). Counts code points (one outside the BMP once). Counting stops at `cap`: a chapter
    /// stored as one paragraph needn't be scanned to the end.
    static func weightedLength(_ text: String, cap: Int = .max) -> Int {
        var n = 0
        for scalar in text.unicodeScalars {
            if n >= cap { break }
            n += isCjk(scalar) ? CJK_WEIGHT : 1
        }
        return n
    }

    /// Han, Hiragana, Katakana or Hangul script (`Character.UnicodeScript`); CJK punctuation is
    /// Common script and counts as one letter. The ranges are ICU's script data for these four
    /// scripts (macOS 26), as `\p{sc=…}` gives them.
    static func isCjk(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        var lo = 0, hi = cjkRanges.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let range = cjkRanges[mid]
            if v < range.lowerBound { hi = mid - 1 } else if v > range.upperBound { lo = mid + 1 } else { return true }
        }
        return false
    }

    private static let cjkRanges: [ClosedRange<UInt32>] = [
        0x1100...0x11FF, 0x2E80...0x2E99, 0x2E9B...0x2EF3, 0x2F00...0x2FD5, 0x3005...0x3005,
        0x3007...0x3007, 0x3021...0x3029, 0x302E...0x302F, 0x3038...0x303B, 0x3041...0x3096,
        0x309D...0x309F, 0x30A1...0x30FA, 0x30FD...0x30FF, 0x3131...0x318E, 0x31F0...0x321E,
        0x3260...0x327E, 0x32D0...0x32FE, 0x3300...0x3357, 0x3400...0x4DBF, 0x4E00...0x9FFF,
        0xA960...0xA97C, 0xAC00...0xD7A3, 0xD7B0...0xD7C6, 0xD7CB...0xD7FB, 0xF900...0xFA6D,
        0xFA70...0xFAD9, 0xFF66...0xFF6F, 0xFF71...0xFF9D, 0xFFA0...0xFFBE, 0xFFC2...0xFFC7,
        0xFFCA...0xFFCF, 0xFFD2...0xFFD7, 0xFFDA...0xFFDC, 0x16FE2...0x16FE3, 0x16FF0...0x16FF1,
        0x1AFF0...0x1AFF3, 0x1AFF5...0x1AFFB, 0x1AFFD...0x1AFFE, 0x1B000...0x1B122, 0x1B132...0x1B132,
        0x1B150...0x1B152, 0x1B155...0x1B155, 0x1B164...0x1B167, 0x1F200...0x1F200, 0x20000...0x2A6DF,
        0x2A700...0x2B739, 0x2B740...0x2B81D, 0x2B820...0x2CEA1, 0x2CEB0...0x2EBE0, 0x2EBF0...0x2EE5D,
        0x2F800...0x2FA1D, 0x30000...0x3134A, 0x31350...0x323AF,
    ]
}
