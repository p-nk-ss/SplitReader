import Foundation

// Kotlin text semantics for the ported parsers. Swift's `count`, `trimmingCharacters(in:)`,
// `Regex` `\s` and `lowercased()` differ from Kotlin's; parser code uses these helpers instead.
//
// Every value below was taken from kotlin-stdlib 2.0.21 (the app's Kotlin version) on JDK 17:
// - `Char.isWhitespace()` on the JVM is `Character.isWhitespace(ch) || Character.isSpaceChar(ch)`
//   (bytecode of `kotlin.text.CharsKt__CharJVMKt.isWhitespace`, read with javap); the set below is
//   every Char in 0...0xFFFF for which it returns true, enumerated with jshell. It is wider than
//   Java's `Character.isWhitespace` (adds U+00A0, U+2007, U+202F) and leaves out U+0085, U+200B,
//   U+FEFF and U+180E. `trim()`, `trimEnd()` and `isBlank()` use it.
// - Java regex `\s` (no UNICODE_CHARACTER_CLASS flag) matches exactly `[ \t\n\x0B\f\r]`
//   (enumerated with jshell).
// - `lowercase()` is `String.toLowerCase(Locale.ROOT)` (javap of `StringsKt__StringsJVMKt`).

extension Unicode.Scalar {
    /// Kotlin `Char.isWhitespace()`. All its members are in the BMP, so a scalar test equals the
    /// Kotlin Char test.
    var isKotlinWhitespace: Bool {
        switch value {
        case 0x09...0x0D, 0x1C...0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        default:
            return false
        }
    }
}

/// Java regex `\s`: `[ \t\n\x0B\f\r]`.
let asciiWhitespace: Set<Unicode.Scalar> = ["\u{20}", "\u{09}", "\u{0A}", "\u{0B}", "\u{0C}", "\u{0D}"]

/// Kotlin `String(bytes, Charsets.ISO_8859_1)`: each byte becomes the scalar of the same value.
func latin1String(_ data: Data) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(data.count)
    for byte in data { scalars.append(Unicode.Scalar(byte)) }
    return String(scalars)
}

extension String {
    /// Kotlin `String.length`: UTF-16 code units.
    var utf16Length: Int { utf16.count }

    /// Kotlin `take(n)`: the first `n` UTF-16 code units (all of them when shorter).
    ///
    /// The one place Swift cannot reproduce Kotlin: a cut inside a surrogate pair. Kotlin keeps the
    /// lone high surrogate; a Swift String cannot hold one, so the half pair is dropped and the
    /// result is one unit shorter.
    func takeUTF16(_ n: Int) -> String {
        var units = 0
        var end = unicodeScalars.startIndex
        for scalar in unicodeScalars {
            let width = UTF16.width(scalar)
            if units + width > n { break }
            units += width
            end = unicodeScalars.index(after: end)
        }
        return String(unicodeScalars[..<end])
    }

    /// Kotlin `trim()`: strips leading and trailing `Char.isWhitespace` characters.
    func kotlinTrim() -> String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.isKotlinWhitespace }) else { return "" }
        let last = scalars.lastIndex(where: { !$0.isKotlinWhitespace })!
        return String(scalars[first...last])
    }

    /// Kotlin `trimEnd()`: strips trailing `Char.isWhitespace` characters.
    func kotlinTrimEnd() -> String {
        let scalars = unicodeScalars
        guard let last = scalars.lastIndex(where: { !$0.isKotlinWhitespace }) else { return "" }
        return String(scalars[...last])
    }

    /// Kotlin `isBlank()`: empty, or only `Char.isWhitespace` characters.
    var kotlinIsBlank: Bool { unicodeScalars.allSatisfy(\.isKotlinWhitespace) }

    /// Kotlin `replace(Regex("\\s+"), " ")`: each run of ASCII whitespace becomes one space.
    /// Nothing is trimmed.
    func collapseASCIIWhitespace() -> String {
        var out = String.UnicodeScalarView()
        var inRun = false
        for scalar in unicodeScalars {
            if asciiWhitespace.contains(scalar) {
                if !inRun { out.append(" ") }
                inRun = true
            } else {
                out.append(scalar)
                inRun = false
            }
        }
        return String(out)
    }

    /// Kotlin `split(Regex("\\s+"))`: pieces between runs of ASCII whitespace. Like Kotlin, a
    /// leading or trailing run gives an empty first or last piece, and `""` gives `[""]`.
    func splitASCIIWhitespace() -> [String] {
        var pieces: [String] = []
        var current = String.UnicodeScalarView()
        var inRun = false
        for scalar in unicodeScalars {
            if asciiWhitespace.contains(scalar) {
                if !inRun { pieces.append(String(current)); current = String.UnicodeScalarView() }
                inRun = true
            } else {
                current.append(scalar)
                inRun = false
            }
        }
        pieces.append(String(current))
        return pieces
    }

    /// Kotlin `endsWith(suffix, ignoreCase = true)` (Java `regionMatches(true, …)`): characters
    /// match when equal, when their uppercase forms are equal, or when the lowercase forms of those
    /// are. Compared per scalar with the one-scalar case mappings; Java uses the simple mappings,
    /// which differ from these only where the full mapping is several scalars (then the scalar is
    /// kept as is here, e.g. ß), so a few Greek letters with iota subscript may compare differently.
    func kotlinHasSuffixIgnoringCase(_ suffix: String) -> Bool {
        let mine = Array(unicodeScalars), theirs = Array(suffix.unicodeScalars)
        guard theirs.count <= mine.count else { return false }
        for (a, b) in zip(mine[(mine.count - theirs.count)...], theirs) where !Self.equalIgnoringCase(a, b) {
            return false
        }
        return true
    }

    private static func equalIgnoringCase(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Bool {
        if a == b { return true }
        let ua = simpleUpper(a), ub = simpleUpper(b)
        return ua == ub || simpleLower(ua) == simpleLower(ub)
    }

    private static func simpleUpper(_ s: Unicode.Scalar) -> Unicode.Scalar { single(s.properties.uppercaseMapping) ?? s }
    private static func simpleLower(_ s: Unicode.Scalar) -> Unicode.Scalar { single(s.properties.lowercaseMapping) ?? s }

    private static func single(_ mapping: String) -> Unicode.Scalar? {
        var it = mapping.unicodeScalars.makeIterator()
        guard let first = it.next(), it.next() == nil else { return nil }
        return first
    }

    /// Lowercases `A`–`Z` only; every other scalar is kept.
    func asciiLowercased() -> String {
        var out = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            if (0x41...0x5A).contains(scalar.value) {
                out.append(Unicode.Scalar(scalar.value + 0x20)!)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Kotlin `lowercase()` (`toLowerCase(Locale.ROOT)`): locale-invariant full lowercase mapping
    /// (`"İ"` → `"i\u{0307}"`), with Σ mapped to the final form ς at the end of a word.
    ///
    /// The final-sigma test is Unicode's Final_Sigma condition (a cased letter before, skipping
    /// case-ignorable characters; none after), which is what ICU (Android's runtime) applies. The
    /// JVM bounds the search by a word BreakIterator instead, so the two may differ for a Σ next to
    /// a word boundary inside a run of letters and punctuation; both agree on the cases pinned in
    /// `KotlinTextTests`, and the parsers lowercase only tag names, extensions, class names and
    /// styles. The Unicode version of Swift's tables can be newer than the JDK's.
    func kotlinLowercased() -> String {
        let scalars = Array(unicodeScalars)
        var out = String.UnicodeScalarView()
        for (i, scalar) in scalars.enumerated() {
            if scalar.value == 0x03A3 {
                out.append(Self.isFinalSigma(scalars, at: i) ? "\u{03C2}" : "\u{03C3}")
            } else {
                out.append(contentsOf: scalar.properties.lowercaseMapping.unicodeScalars)
            }
        }
        return String(out)
    }

    private static func isFinalSigma(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        var before = index - 1
        while before >= 0, scalars[before].properties.isCaseIgnorable { before -= 1 }
        guard before >= 0, scalars[before].properties.isCased else { return false }
        var after = index + 1
        while after < scalars.count, scalars[after].properties.isCaseIgnorable { after += 1 }
        return !(after < scalars.count && scalars[after].properties.isCased)
    }
}
