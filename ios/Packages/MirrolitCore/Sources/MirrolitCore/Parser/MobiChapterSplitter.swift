import Foundation

/// Splits decompressed classic-MOBI HTML into per-chapter fragments. The primary signal is a page
/// break (`<mbp:pagebreak>` or an inline `page-break-before`); when a book has none — which would
/// otherwise collapse the whole book into one giant chapter — it falls back to splitting before each
/// heading of the shallowest level present. Pure and string-based; the split may cut through nesting,
/// but HtmlChapterExtractor tolerates that and extracts text either way.
///
/// A port of `MobiChapterSplitter.kt`. Its two Kotlin regexes are hand-written scans here, because
/// `NSRegularExpression` (ICU) differs from them on non-ASCII input. What the Kotlin/JVM regexes do
/// (JDK 17, kotlin-stdlib 2.0.21; every point run in jshell against the app's classes, task-6 report):
/// - `PAGE_BREAK` = `<\s*mbp:pagebreak\b[^>]*>|<[^>]*page-break-before\s*:\s*(?:always|left|right)\b[^>]*>`
///   and the heading pattern `(?=<\s*hN[\s/>])`, both `RegexOption.IGNORE_CASE`.
/// - Kotlin's `Regex` adds `UNICODE_CASE` to `IGNORE_CASE`, so a letter matches its ASCII upper/lower
///   case and, beyond ASCII, exactly: U+212A KELVIN SIGN for `k`, U+017F LONG S for `s`, U+0130 and
///   U+0131 for `i` (every code point enumerated against each letter in jshell). ICU's case folding
///   is wider (it is not limited to these).
/// - `\s` is ASCII: `[ \t\n\x0B\f\r]` (NBSP and U+2028 are not; ICU's `\s` takes both).
/// - `\b` after the literal (always a letter) is JDK 17's `Pattern.Bound`: no boundary before a
///   code point that is a letter or a decimal digit (`Character.isLetterOrDigit`, any script, non-BMP
///   too), `_`, or a non-spacing mark (`Mn`, its base being the letter before); a boundary before
///   anything else (`-`, `/`, `>`, an emoji) and at the end of the input.
/// - Kotlin's `Regex.split` keeps leading and trailing empty strings and cuts at every match, a
///   zero-width one at position 0 included; `split` trims and drops empty fragments, so only the cut
///   positions matter. Matches never overlap (`find` continues after the previous match, one past a
///   zero-width one).
///
/// The scan runs on the UTF-8 bytes; every cut is before `<` or after `>`, so the fragments are the
/// same text as Kotlin's UTF-16 cuts. Linear in the input: a `PAGE_BREAK` match can only run from a
/// `<` to the first `>` after it, so each stretch up to a `>` is looked at once (the regex itself
/// would backtrack quadratically on a run of `<` with no `>`; the matches are the same).
public enum MobiChapterSplitter {

    private static let HEADING_LEVELS: [UInt8] = [UInt8(ascii: "1"), UInt8(ascii: "2"), UInt8(ascii: "3")] // h1, h2, h3

    public static func split(_ html: String) -> [String] {
        let u = Array(html.utf8)
        let byBreaks = fragments(u, cuts: pageBreakMatches(u))
        if byBreaks.count >= 2 { return byBreaks }

        // Fall back to headings: use the shallowest level that actually divides the book into >=2
        // fragments (so a lone <h1> title page above <h2> chapters doesn't still collapse to one).
        for level in HEADING_LEVELS {
            let fragments = fragments(u, cuts: headingStarts(u, level).map { $0..<$0 })
            if fragments.count >= 2 { return fragments }
        }
        return [html]
    }

    /// Kotlin `regex.split(input).map { it.trim() }.filter { it.isNotEmpty() }` for the matches `cuts`.
    private static func fragments(_ u: [UInt8], cuts: [Range<Int>]) -> [String] {
        var pieces: [String] = []
        var lastStart = 0
        for cut in cuts {
            pieces.append(String(decoding: u[lastStart..<cut.lowerBound], as: UTF8.self))
            lastStart = cut.upperBound
        }
        pieces.append(String(decoding: u[lastStart..<u.count], as: UTF8.self))
        return pieces.map { $0.kotlinTrim() }.filter { !$0.isEmpty }
    }

    // MARK: - PAGE_BREAK

    /// The `PAGE_BREAK` matches, in order. Both alternatives start at a `<` and end just after the first
    /// `>` that follows it (`[^>]*>`; nothing else in them can be a `>`). So within each stretch that
    /// ends at a `>`, the leftmost match starts at the first `<` of the stretch when the second
    /// alternative's `page-break-before…` occurs after that `<` (it then matches from every `<` before
    /// it), else at the first `<` where the first alternative matches.
    private static func pageBreakMatches(_ u: [UInt8]) -> [Range<Int>] {
        var matches: [Range<Int>] = []
        let n = u.count
        var stretchStart = 0
        while stretchStart < n {
            var gt = stretchStart
            while gt < n && u[gt] != UInt8(ascii: ">") { gt += 1 }
            if gt == n { break } // no `>` left: nothing more can match
            var firstLt: Int?
            var mbpAt: Int?
            var styleAfterFirstLt = false
            for i in stretchStart..<gt {
                if u[i] == UInt8(ascii: "<") {
                    if firstLt == nil { firstLt = i }
                    if mbpAt == nil && mbpPagebreakAt(u, i) { mbpAt = i }
                } else if firstLt != nil && !styleAfterFirstLt && pageBreakBeforeAt(u, i) {
                    styleAfterFirstLt = true
                }
            }
            if let start = styleAfterFirstLt ? firstLt : mbpAt { matches.append(start..<(gt + 1)) }
            stretchStart = gt + 1
        }
        return matches
    }

    /// `<\s*mbp:pagebreak\b` at `i` (the `[^>]*>` after it is the caller's).
    private static func mbpPagebreakAt(_ u: [UInt8], _ i: Int) -> Bool {
        var p = skipWhitespace(u, i + 1)
        guard let end = literal(u, p, "mbp:pagebreak") else { return false }
        p = end
        return !isWordAt(u, p)
    }

    /// `page-break-before\s*:\s*(?:always|left|right)\b` at `i`.
    private static func pageBreakBeforeAt(_ u: [UInt8], _ i: Int) -> Bool {
        guard var p = literal(u, i, "page-break-before") else { return false }
        p = skipWhitespace(u, p)
        guard p < u.count, u[p] == UInt8(ascii: ":") else { return false }
        p = skipWhitespace(u, p + 1)
        for word in ["always", "left", "right"] {
            if let end = literal(u, p, word), !isWordAt(u, end) { return true }
        }
        return false
    }

    // MARK: - Headings

    /// Every position where `<\s*h<level>[\s/>]` starts (the lookahead `(?=…)` of the Kotlin split).
    private static func headingStarts(_ u: [UInt8], _ level: UInt8) -> [Int] {
        var starts: [Int] = []
        for i in u.indices where u[i] == UInt8(ascii: "<") {
            let p = skipWhitespace(u, i + 1)
            guard p + 2 < u.count, u[p] | 0x20 == UInt8(ascii: "h"), u[p + 1] == level else { continue }
            let next = u[p + 2]
            if isJavaWhitespace(next) || next == UInt8(ascii: "/") || next == UInt8(ascii: ">") { starts.append(i) }
        }
        return starts
    }

    // MARK: - Java regex rules

    /// Java `\s`: `[ \t\n\x0B\f\r]`.
    private static func isJavaWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || (0x09...0x0D).contains(b)
    }

    /// `\s*` from `i`: the index after the run of ASCII whitespace.
    private static func skipWhitespace(_ u: [UInt8], _ i: Int) -> Int {
        var p = i
        while p < u.count && isJavaWhitespace(u[p]) { p += 1 }
        return p
    }

    /// `text` (lowercase ASCII) at `i` under Kotlin's IGNORE_CASE (see the type's comment): the index
    /// after it, or nil.
    private static func literal(_ u: [UInt8], _ i: Int, _ text: String) -> Int? {
        var p = i
        for c in text.utf8 {
            guard p < u.count else { return nil }
            let b = u[p]
            if b < 0x80 {
                let isLetter = c >= UInt8(ascii: "a") && c <= UInt8(ascii: "z")
                guard b == c || (isLetter && b | 0x20 == c) else { return nil }
                p += 1
                continue
            }
            guard let (scalar, length) = scalar(u, p) else { return nil }
            switch (c, scalar.value) {
            case (UInt8(ascii: "k"), 0x212A), (UInt8(ascii: "s"), 0x017F), (UInt8(ascii: "i"), 0x0130), (UInt8(ascii: "i"), 0x0131):
                p += length
            default:
                return nil
            }
        }
        return p
    }

    /// JDK 17 `\b` right after a letter: true when the code point at `i` is a "word" one (no boundary).
    private static func isWordAt(_ u: [UInt8], _ i: Int) -> Bool {
        guard let (scalar, _) = scalar(u, i) else { return false } // end of input: a boundary
        if scalar == "_" { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .nonspacingMark:
            return true
        default:
            return false
        }
    }

    /// The scalar whose UTF-8 encoding starts at `i` (the bytes come from a String: always valid).
    private static func scalar(_ u: [UInt8], _ i: Int) -> (Unicode.Scalar, Int)? {
        guard i < u.count else { return nil }
        let b0 = u[i]
        let length = b0 < 0x80 ? 1 : b0 < 0xE0 ? 2 : b0 < 0xF0 ? 3 : 4
        guard i + length <= u.count else { return nil }
        if length == 1 { return (Unicode.Scalar(b0), 1) }
        var value = UInt32(b0) & (0xFF >> (length + 1))
        for k in 1..<length { value = (value << 6) | UInt32(u[i + k] & 0x3F) }
        guard let s = Unicode.Scalar(value) else { return nil }
        return (s, length)
    }
}
