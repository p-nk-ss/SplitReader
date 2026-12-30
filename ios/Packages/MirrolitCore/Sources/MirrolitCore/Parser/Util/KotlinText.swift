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

    /// Java `Character.toUpperCase(int)`: the simple (one-scalar) uppercase mapping.
    ///
    /// Swift exposes only the full mappings. Where the full mapping is one scalar it is the simple
    /// one; where it is several, Swift has no simple mapping, so the exceptions are listed here. They
    /// come from comparing every scalar 0...0x10FFFF against JDK 17 with jshell (PARITY.md
    /// §1): exactly 28 scalars have a multi-scalar full mapping and a different simple mapping
    /// — U+0130 (lowercase `i`) and 27 Greek letters with ypogegrammeni (uppercase to the
    /// prosgegrammeni form). Every other difference found was Unicode-version drift: Swift's tables
    /// (Unicode 16) have letters and mappings added after JDK 17's Unicode 13, which Java leaves
    /// unmapped (e.g. U+019B, U+0264, U+2C2F, U+A7C0).
    var javaSimpleUpper: Unicode.Scalar {
        switch value {
        case 0x1F80...0x1F87, 0x1F90...0x1F97, 0x1FA0...0x1FA7: return Unicode.Scalar(value + 8)!
        case 0x1FB3: return "\u{1FBC}"
        case 0x1FC3: return "\u{1FCC}"
        case 0x1FF3: return "\u{1FFC}"
        default: return Self.single(properties.uppercaseMapping) ?? self
        }
    }

    /// Java `Character.toLowerCase(int)`: the simple (one-scalar) lowercase mapping; see
    /// `javaSimpleUpper` for the exceptions.
    var javaSimpleLower: Unicode.Scalar {
        if value == 0x0130 { return "i" }
        return Self.single(properties.lowercaseMapping) ?? self
    }

    private static func single(_ mapping: String) -> Unicode.Scalar? {
        var it = mapping.unicodeScalars.makeIterator()
        guard let first = it.next(), it.next() == nil else { return nil }
        return first
    }
}

/// Java `Character.isLetter(char)`: general category Lu, Ll, Lt, Lm or Lo. A surrogate unit (half of
/// a non-BMP character) is category Cs, never a letter — so Kotlin's per-Char tests reject an
/// emoji or a CJK Extension B character. (Swift's Unicode tables can be newer than JDK 17's.)
func utf16UnitIsLetter(_ unit: UTF16.CodeUnit) -> Bool {
    guard let scalar = Unicode.Scalar(unit) else { return false }
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
    default: return false
    }
}

/// Java `Character.isDigit(char)`: general category Nd; false for a surrogate unit.
func utf16UnitIsDigit(_ unit: UTF16.CodeUnit) -> Bool {
    guard let scalar = Unicode.Scalar(unit) else { return false }
    return scalar.properties.generalCategory == .decimalNumber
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

/// The JDK 17 UTF-8 `CharsetDecoder` with `REPLACE` (what `InputStreamReader`, and so Jsoup,
/// uses): each malformed sequence becomes one U+FFFD, with the JDK's sequence lengths
/// (`sun.nio.cs.UTF_8.Decoder`). Unlike Swift's `String(decoding:as:)` — Unicode's "maximal
/// subpart" — an encoded surrogate (`ED A0 80`) is one U+FFFD, and `ED A0 41` is one U+FFFD and
/// "A". Bytes cut off at the end of the input are one U+FFFD.
func javaDecodeUTF8(_ data: Data) -> String {
    let b = [UInt8](data)
    var out = String.UnicodeScalarView()
    out.reserveCapacity(b.count)
    let replacement: Unicode.Scalar = "\u{FFFD}"
    func cont(_ x: UInt8) -> Bool { x & 0xC0 == 0x80 }
    var i = 0
    while i < b.count {
        let b1 = b[i]
        let remaining = b.count - i
        if b1 < 0x80 {
            out.append(Unicode.Scalar(b1))
            i += 1
        } else if b1 >> 5 == 0b110 && b1 & 0x1E != 0 { // C2...DF
            if remaining < 2 { out.append(replacement); break }
            if !cont(b[i + 1]) { out.append(replacement); i += 1; continue }
            out.append(Unicode.Scalar((UInt32(b1 & 0x1F) << 6) | UInt32(b[i + 1] & 0x3F))!)
            i += 2
        } else if b1 >> 4 == 0b1110 { // E0...EF
            let malformed2 = { (b2: UInt8) in (b1 == 0xE0 && b2 & 0xE0 == 0x80) || !cont(b2) }
            if remaining < 3 {
                if remaining > 1 && malformed2(b[i + 1]) { out.append(replacement); i += 1; continue }
                out.append(replacement); break
            }
            let b2 = b[i + 1], b3 = b[i + 2]
            if malformed2(b2) || !cont(b3) {
                out.append(replacement)
                i += malformed2(b2) ? 1 : 2
                continue
            }
            let c = (UInt32(b1 & 0x0F) << 12) | (UInt32(b2 & 0x3F) << 6) | UInt32(b3 & 0x3F)
            guard let scalar = Unicode.Scalar(c) else { out.append(replacement); i += 3; continue } // a surrogate
            out.append(scalar)
            i += 3
        } else if b1 >> 3 == 0b11110 { // F0...F7
            let malformed4_2 = { (b2: UInt8) in
                (b1 == 0xF0 && (b2 < 0x90 || b2 > 0xBF)) || (b1 == 0xF4 && b2 & 0xF0 != 0x80) || !cont(b2)
            }
            if remaining < 4 {
                if b1 > 0xF4 || (remaining > 1 && malformed4_2(b[i + 1])) { out.append(replacement); i += 1; continue }
                if remaining > 2 && !cont(b[i + 2]) { out.append(replacement); i += 2; continue }
                out.append(replacement); break
            }
            let b2 = b[i + 1], b3 = b[i + 2], b4 = b[i + 3]
            let cp = (UInt32(b1 & 0x07) << 18) | (UInt32(b2 & 0x3F) << 12) | (UInt32(b3 & 0x3F) << 6) | UInt32(b4 & 0x3F)
            if !cont(b2) || !cont(b3) || !cont(b4) || !(0x10000...0x10FFFF).contains(cp) {
                out.append(replacement)
                if b1 > 0xF4 || malformed4_2(b2) { i += 1 } else if !cont(b3) { i += 2 } else { i += 3 }
                continue
            }
            out.append(Unicode.Scalar(cp)!)
            i += 4
        } else {
            out.append(replacement)
            i += 1
        }
    }
    return String(out)
}

/// Java `URLDecoder.decode(s, "UTF-8")` (JDK 17), or nil where it throws `IllegalArgumentException`.
///
/// `+` becomes a space; each run of `%xx` escapes is collected as bytes and decoded as UTF-8 with
/// the JDK's replacement (`javaDecodeUTF8`); everything else is kept. The two units after `%` go
/// through `Integer.parseInt(…, 16)`, so a sign is accepted (`%+1` is byte 1, `%-0` byte 0, `%-1`
/// throws) and a digit is anything `Character.digit(ch, 16)` takes: ASCII hex, the fullwidth Latin
/// letters A–F / a–f, and any decimal digit (`%٣٣` is "3"). A `%` with fewer than two units after
/// it throws. All checked in jshell (PARITY.md §1).
func javaURLDecode(_ s: String) -> String? {
    let units = Array(s.utf16)
    let n = units.count
    var out: [UInt16] = []
    var i = 0
    func digit(_ u: UInt16) -> Int? {
        switch u {
        case 0x30...0x39: return Int(u - 0x30)
        case 0x41...0x46: return Int(u - 0x41 + 10)
        case 0x61...0x66: return Int(u - 0x61 + 10)
        case 0xFF21...0xFF26: return Int(u - 0xFF21 + 10)
        case 0xFF41...0xFF46: return Int(u - 0xFF41 + 10)
        default:
            guard let scalar = Unicode.Scalar(u), scalar.properties.generalCategory == .decimalNumber,
                  let v = scalar.properties.numericValue else { return nil }
            return Int(v)
        }
    }
    /// `Integer.parseInt(s, from, from + 2, 16)`.
    func parseHex(_ from: Int) -> Int? {
        var j = from, negative = false
        if units[j] == 0x2D || units[j] == 0x2B { negative = units[j] == 0x2D; j += 1 }
        guard j < from + 2 else { return nil }
        var v = 0
        while j < from + 2 {
            guard let d = digit(units[j]) else { return nil }
            v = v * 16 + d
            j += 1
        }
        return negative ? -v : v
    }
    while i < n {
        let c = units[i]
        if c == 0x2B { // '+'
            out.append(0x20)
            i += 1
        } else if c == 0x25 { // '%'
            var bytes: [UInt8] = []
            var cur = c
            while i + 2 < n && cur == 0x25 {
                guard let v = parseHex(i + 1), v >= 0 else { return nil }
                bytes.append(UInt8(truncatingIfNeeded: v))
                i += 3
                if i < n { cur = units[i] }
            }
            if i < n && cur == 0x25 { return nil } // incomplete trailing escape
            out.append(contentsOf: javaDecodeUTF8(Data(bytes)).utf16)
        } else {
            out.append(c)
            i += 1
        }
    }
    return String(decoding: out, as: UTF16.self)
}

/// Java's `windows-1251` decoder (JDK 17, `new String(bytes, "windows-1251")`), byte by byte: 0x00–0x7F
/// are ASCII, 0xC0–0xFF are U+0410–U+044F, and 0x80–0xBF are listed (0x98 is undefined: U+FFFD).
/// The whole 256-entry table was dumped with jshell (PARITY.md §2) and is
/// compared with that dump in `KotlinTextTests`.
let javaWindows1251: [Unicode.Scalar] = {
    let high: [UInt32] = [
        0x0402, 0x0403, 0x201A, 0x0453, 0x201E, 0x2026, 0x2020, 0x2021, 0x20AC, 0x2030, 0x0409, 0x2039, 0x040A, 0x040C, 0x040B, 0x040F,
        0x0452, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0xFFFD, 0x2122, 0x0459, 0x203A, 0x045A, 0x045C, 0x045B, 0x045F,
        0x00A0, 0x040E, 0x045E, 0x0408, 0x00A4, 0x0490, 0x00A6, 0x00A7, 0x0401, 0x00A9, 0x0404, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x0407,
        0x00B0, 0x00B1, 0x0406, 0x0456, 0x0491, 0x00B5, 0x00B6, 0x00B7, 0x0451, 0x2116, 0x0454, 0x00BB, 0x0458, 0x0405, 0x0455, 0x0457,
    ]
    return (0..<256).map { b in
        switch b {
        case 0..<0x80: return Unicode.Scalar(UInt8(b))
        case 0x80..<0xC0: return Unicode.Scalar(high[b - 0x80])!
        default: return Unicode.Scalar(UInt32(0x0410 + b - 0xC0))!
        }
    }
}()

/// Java's `windows-1252` decoder (JDK 17, `new String(bytes, Charset.forName("windows-1252"))`), byte
/// by byte: 0x00–0x7F and 0xA0–0xFF are the scalar of the same value, 0x80–0x9F are listed. Java
/// leaves 0x81, 0x8D, 0x8F, 0x90 and 0x9D undefined (U+FFFD), where Foundation's `.windowsCP1252`
/// maps them to the C1 controls -- so book text never goes through `String(data:encoding:)`. The
/// whole 256-entry table was dumped with jshell (PARITY.md §2) and is compared with that dump in
/// `KotlinTextTests`.
let javaWindows1252: [Unicode.Scalar] = {
    let high: [UInt32] = [
        0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
    ]
    return (0..<256).map { b in
        (0x80..<0xA0).contains(b) ? Unicode.Scalar(high[b - 0x80])! : Unicode.Scalar(UInt8(b))
    }
}()

/// Kotlin `String(bytes, CP1252)` (Java's windows-1252 decoder, `javaWindows1252`): one scalar per byte.
func javaDecodeWindows1252(_ data: Data) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(data.count)
    for byte in data { scalars.append(javaWindows1252[Int(byte)]) }
    return String(scalars)
}

/// Kotlin `String(bytes, Charsets.US_ASCII)`: bytes 0x00–0x7F are ASCII, every byte from 0x80 on is
/// one U+FFFD (JDK 17, checked in jshell -- PARITY.md §2).
func javaUSASCIIString(_ data: Data) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(data.count)
    for byte in data { scalars.append(byte < 0x80 ? Unicode.Scalar(byte) : "\u{FFFD}") }
    return String(scalars)
}

/// `javaDecodeUTF8` for input that arrives in chunks (what `InputStreamReader` sees): `feed` returns
/// the text of every complete sequence so far, `finish` the rest. Splitting the input anywhere gives
/// the same text as one `javaDecodeUTF8` of all of it: a chunk is cut only before a byte that is not
/// a continuation byte -- the JDK decoder never takes such a byte into the sequence before it -- and
/// the up to 3 bytes from the last lead byte on are kept for the next chunk (a sequence is at most 4).
struct JavaUTF8StreamDecoder {
    private var carry: [UInt8] = []

    mutating func feed(_ chunk: [UInt8]) -> String {
        var bytes = carry
        bytes.append(contentsOf: chunk)
        var cut = bytes.count
        // The last non-continuation byte among the final 3: a lead byte there may still be incomplete.
        var j = bytes.count - 1
        while j >= 0 && j >= bytes.count - 3 {
            if bytes[j] & 0xC0 != 0x80 {
                if bytes[j] >= 0xC0 { cut = j }
                break
            }
            j -= 1
        }
        carry = Array(bytes[cut...])
        if cut == 0 { return "" }
        if bytes[..<cut].allSatisfy({ $0 < 0x80 }) { return String(decoding: bytes[..<cut], as: UTF8.self) }
        return javaDecodeUTF8(Data(bytes[..<cut]))
    }

    mutating func finish() -> String {
        defer { carry = [] }
        return carry.isEmpty ? "" : javaDecodeUTF8(Data(carry))
    }
}

/// `java.util.Base64.getDecoder().decode(s)` (JDK 17, the basic RFC 4648 decoder), or nil where it
/// throws `IllegalArgumentException`. `decode(String)` takes the ISO-8859-1 bytes of `s`, so any
/// character outside the base64 alphabet -- every non-ASCII one included -- throws. Padding is
/// optional, but a final unit with padding must be complete (`xx=` throws, `xx==` does not); one
/// leftover character throws; anything after the padding throws; the unused low bits of the last
/// unit are ignored (`YR==` is "a"). Taken from `Base64.Decoder.decode0`/`decodedOutLength` and
/// checked in jshell (PARITY.md §1).
func javaBase64Decode(_ s: String) -> Data? { javaBase64Decode(Array(s.utf8)) }

/// `javaBase64Decode` of the ISO-8859-1 bytes of a text: every byte over 0x7F is outside the
/// alphabet, so the UTF-8 bytes of the String give the same answer.
func javaBase64Decode(_ src: [UInt8]) -> Data? {
    let sl = src.count
    if sl == 0 { return Data() }
    if sl < 2 { return nil } // "Input byte[] should at least have 2 bytes for base64 bytes"
    func value(_ b: UInt8) -> Int {
        switch b {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): return Int(b - UInt8(ascii: "A"))
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return Int(b - UInt8(ascii: "a")) + 26
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return Int(b - UInt8(ascii: "0")) + 52
        case UInt8(ascii: "+"): return 62
        case UInt8(ascii: "/"): return 63
        case UInt8(ascii: "="): return -2
        default: return -1
        }
    }
    var out = [UInt8]()
    out.reserveCapacity(sl / 4 * 3 + 2)
    var bits = 0
    var shiftto = 18
    var sp = 0
    while sp < sl {
        let b = value(src[sp])
        sp += 1
        if b < 0 {
            if b == -2 {
                // =   shiftto==18 unnecessary padding; x= shiftto==12 a dangling single x;
                // xx= shiftto==6 && sp==sl missing last =; xx=y shiftto==6 last is not =
                if (shiftto == 6 && (sp == sl || { let c = src[sp]; sp += 1; return c != UInt8(ascii: "=") }())) || shiftto == 18 {
                    return nil
                }
                break
            }
            return nil // "Illegal base64 character"
        }
        bits |= b << shiftto
        shiftto -= 6
        if shiftto < 0 {
            out.append(UInt8(truncatingIfNeeded: bits >> 16))
            out.append(UInt8(truncatingIfNeeded: bits >> 8))
            out.append(UInt8(truncatingIfNeeded: bits))
            shiftto = 18
            bits = 0
        }
    }
    if shiftto == 6 {
        out.append(UInt8(truncatingIfNeeded: bits >> 16))
    } else if shiftto == 0 {
        out.append(UInt8(truncatingIfNeeded: bits >> 16))
        out.append(UInt8(truncatingIfNeeded: bits >> 8))
    } else if shiftto == 12 {
        return nil // "Last unit does not have enough valid bits"
    }
    if sp < sl { return nil } // "Input byte array has incorrect ending byte"
    return Data(out)
}

extension String {
    /// Kotlin `endsWith(suffix)` (case-sensitive): compares characters exactly, not by canonical
    /// equivalence as Swift's `hasSuffix` does.
    func kotlinHasSuffix(_ suffix: String) -> Bool {
        let mine = Array(unicodeScalars), theirs = Array(suffix.unicodeScalars)
        return mine.count >= theirs.count && Array(mine.suffix(theirs.count)) == theirs
    }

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

    /// Kotlin `trim()`: strips leading and trailing `Char.isWhitespace` characters. Public for the
    /// app's Words search (Plan 4B "Differs from Android" 6).
    public func kotlinTrim() -> String {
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

    /// Kotlin `trimStart()`: strips leading `Char.isWhitespace` characters.
    func kotlinTrimStart() -> String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.isKotlinWhitespace }) else { return "" }
        return String(scalars[first...])
    }

    /// Kotlin `trim(vararg chars)`: strips leading and trailing characters in `chars`. The callers
    /// pass BMP characters only, so a scalar test equals Kotlin's Char test.
    func kotlinTrim(_ chars: Set<Unicode.Scalar>) -> String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !chars.contains($0) }) else { return "" }
        let last = scalars.lastIndex(where: { !chars.contains($0) })!
        return String(scalars[first...last])
    }

    /// Kotlin `trimEnd(vararg chars)`: strips trailing characters in `chars` (BMP, see `kotlinTrim`).
    func kotlinTrimEnd(_ chars: Set<Unicode.Scalar>) -> String {
        let scalars = unicodeScalars
        guard let last = scalars.lastIndex(where: { !chars.contains($0) }) else { return "" }
        return String(scalars[...last])
    }

    /// Kotlin `contains(other)` / `other in this`: an exact code-unit match, not Swift's
    /// `contains`, which compares Characters (canonical equivalence, grapheme boundaries).
    func kotlinContains(_ other: String) -> Bool {
        let hay = Array(unicodeScalars), needle = Array(other.unicodeScalars)
        if needle.isEmpty { return true }
        guard needle.count <= hay.count else { return false }
        for start in 0...(hay.count - needle.count) where hay[start] == needle[0] {
            if hay[start..<(start + needle.count)].elementsEqual(needle) { return true }
        }
        return false
    }

    /// Kotlin `Char.isLetter()` of the first UTF-16 unit (`this[0]`); false for an empty string.
    var kotlinFirstCharIsLetter: Bool { utf16.first.map(utf16UnitIsLetter) ?? false }

    /// Kotlin `all { it.isDigit() }` over UTF-16 units (true for an empty string).
    var kotlinAllCharsAreDigits: Bool { utf16.allSatisfy(utf16UnitIsDigit) }

    /// Kotlin `any { it.isLetterOrDigit() }` over UTF-16 units.
    var kotlinAnyCharIsLetterOrDigit: Bool { utf16.contains { utf16UnitIsLetter($0) || utf16UnitIsDigit($0) } }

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
    /// are. Compared per scalar with Java's simple case mappings (`Character.toUpperCase` /
    /// `toLowerCase`), see `javaSimpleUpper` / `javaSimpleLower`.
    func kotlinHasSuffixIgnoringCase(_ suffix: String) -> Bool {
        let mine = Array(unicodeScalars), theirs = Array(suffix.unicodeScalars)
        guard theirs.count <= mine.count else { return false }
        for (a, b) in zip(mine[(mine.count - theirs.count)...], theirs) where !Self.equalIgnoringCase(a, b) {
            return false
        }
        return true
    }

    /// Kotlin `equals(other, ignoreCase = true)` (Java `equalsIgnoreCase`): every scalar pair matching
    /// as in `kotlinHasSuffixIgnoringCase` (JDK 17 compares a surrogate pair as one code point;
    /// checked in jshell: U+10400 equals U+10428, "ß" not "SS"). Java also requires the same UTF-16
    /// length; no simple case mapping crosses planes, so equal scalar counts imply it.
    func kotlinEqualsIgnoringCase(_ other: String) -> Bool {
        let mine = Array(unicodeScalars), theirs = Array(other.unicodeScalars)
        guard mine.count == theirs.count else { return false }
        return zip(mine, theirs).allSatisfy { Self.equalIgnoringCase($0, $1) }
    }

    /// Kotlin `contains(other, ignoreCase = true)`: some window of this text equals `other` ignoring
    /// case as in `kotlinHasSuffixIgnoringCase`. Windows start at scalars, not at UTF-16 units (Kotlin
    /// also tries the unit inside a surrogate pair, where no BMP needle can match -- the callers
    /// search for ASCII words).
    func kotlinContainsIgnoringCase(_ other: String) -> Bool {
        let hay = Array(unicodeScalars), needle = Array(other.unicodeScalars)
        if needle.isEmpty { return true }
        guard needle.count <= hay.count else { return false }
        for start in 0...(hay.count - needle.count)
        where zip(hay[start..<(start + needle.count)], needle).allSatisfy({ Self.equalIgnoringCase($0, $1) }) {
            return true
        }
        return false
    }

    /// Kotlin `substringBefore(delimiter)`: the text before the first `delimiter`, all of it when
    /// there is none. (`delimiter` is a scalar, so a scalar search equals Kotlin's Char search.)
    func kotlinSubstringBefore(_ delimiter: Unicode.Scalar) -> String {
        guard let i = unicodeScalars.firstIndex(of: delimiter) else { return self }
        return String(unicodeScalars[..<i])
    }

    /// Kotlin `substringBeforeLast(delimiter, missingDelimiterValue)`.
    func kotlinSubstringBeforeLast(_ delimiter: Unicode.Scalar, missing: String? = nil) -> String {
        guard let i = unicodeScalars.lastIndex(of: delimiter) else { return missing ?? self }
        return String(unicodeScalars[..<i])
    }

    /// Kotlin `substringAfterLast(delimiter, missingDelimiterValue)`.
    func kotlinSubstringAfterLast(_ delimiter: Unicode.Scalar, missing: String? = nil) -> String {
        guard let i = unicodeScalars.lastIndex(of: delimiter) else { return missing ?? self }
        return String(unicodeScalars[unicodeScalars.index(after: i)...])
    }

    /// Kotlin `split(delimiter)` for one scalar: every piece, empty ones included (`""` gives `[""]`).
    func kotlinSplit(_ delimiter: Unicode.Scalar) -> [String] {
        unicodeScalars.split(separator: delimiter, omittingEmptySubsequences: false).map { String($0) }
    }

    /// A key two strings share exactly when `kotlinEqualsIgnoringCase` calls them equal: every scalar's
    /// lowercase of its uppercase, which is what `equalIgnoringCase` compares in the end.
    var kotlinCaseFolded: ExactKey {
        var folded = String.UnicodeScalarView()
        for c in unicodeScalars { folded.append(c.javaSimpleUpper.javaSimpleLower) }
        return ExactKey(String(folded))
    }

    private static func equalIgnoringCase(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Bool {
        if a == b { return true }
        let ua = a.javaSimpleUpper, ub = b.javaSimpleUpper
        return ua == ub || ua.javaSimpleLower == ub.javaSimpleLower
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
