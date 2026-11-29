import Foundation

// The part of KXmlCompat that has to know where in the markup a char is (task-5 follow-ups): which
// raw C0 control chars KXmlParser keeps, ignores or treats as a space, and where an entity is declared.
//
// KXmlParser (observed with the KXmlParser harness, task-5 report "Follow-up round" and "round 2"):
// - keeps a raw C0 char (U+0000–U+001F but tab, LF, CR) in text, in attribute values (an `<!ATTLIST`
//   default included), in CDATA and so in a `<binary>`'s text; skips it with a comment or PI; outside
//   the root element it is ignorable whitespace (`c <= ' '`), so NUL padding after `</FictionBook>` or
//   before the root is ignored -- but not before an XML declaration (`\0<?xml …` is "Unexpected
//   token"); inside a tag it ends a name like a space (`<p\u{1}>` is `<p>`).
// - libxml2 rejects every one of them.
//
// Which books get what (the charset KXmlParser reads them in):
// - UTF-8 and windows-1251 (decoded here, handed on as UTF-8): the substitute below where KXmlParser
//   keeps the char, a space where it acts as one, nothing where it is ignored.
// - Other single-byte ASCII-compatible charsets (`isSingleByteASCIICompatible`: ISO-8859-x, KOI8-R/U,
//   the other windows-125x, CP866, US-ASCII; bytes handed on as they are, libxml2 decodes): only the
//   space and the drop; a raw C0 char KXmlParser keeps still fails the parse.
// - UTF-16 / UTF-32 / multi-byte legacy charsets: bytes untouched; only the entity check follows them.
//
// The substitute: ESC = U+10FFFD (a private-use char, valid in XML text and attribute values but not
// in a name). A C0 char c becomes ESC followed by U+10FF00 + c; an ESC of the book becomes ESC ESC.
//
// Invariant: every ESC that reaches `KXmlEscape.unescape` went through the forward step exactly once,
// so it starts a pair and the mapping is reversible for any input. The ways a char can reach the
// delegate's texts and attribute values, and what makes each one hold:
// - raw bytes in text inside the root, an attribute value, CDATA, an `<!ATTLIST` default or other
//   quoted DOCTYPE string: ESC doubled, C0 substituted, here;
// - a character reference (`&#x10FFFD;`, `&#1114109;`, any case of hex digits, any leading zeros;
//   KXmlParser and libxml2 take only a lowercase `x`) in text, an attribute value or a quoted DOCTYPE
//   string: one to U+10FFFD is rewritten as ESC ESC here; any other one is left to libxml2 (a
//   reference to a C0 char fails there, an accepted difference) and never yields ESC;
// - entity replacement text: impossible, every entity declaration fails the parse (and the five
//   predefined entities are ASCII); an external DTD is never read;
// - attribute-value normalisation turns tab/LF/CR into spaces and may collapse spaces: never an ESC;
// - comments and PIs: their chars never reach the delegate.
// Unescaping applies only to what the delegate is given: text events and attribute values.

enum KXmlEscape {
    static let ESC: Unicode.Scalar = "\u{10FFFD}"
    static let C0_BASE: UInt32 = 0x10FF00

    /// UTF-8 of ESC and of ESC's partner for C0 char `c`.
    static let escUTF8: [UInt8] = [0xF4, 0x8F, 0xBF, 0xBD]
    static func c0UTF8(_ c: UInt8) -> [UInt8] { [0xF4, 0x8F, 0xBC, 0x80 + c] }

    /// A raw C0 char KXmlParser keeps and libxml2 rejects (tab, LF and CR are fine in XML).
    static func isForbiddenC0(_ b: UInt8) -> Bool { b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0D }

    /// Whether `s` has a byte 0xF4 (a char from U+100000 up), searched in its contiguous UTF-8 --
    /// a whole `<binary>` is megabytes, and the `utf8` view's iterator is far slower than memchr.
    static func mayHoldEscape(_ s: String) -> Bool {
        var s = s
        return s.withUTF8 { memchr($0.baseAddress, 0xF4, $0.count) != nil }
    }

    /// Whether `partner` is the second char of a C0 substitute.
    static func isC0Partner(_ partner: Unicode.Scalar) -> Bool { partner.value >= C0_BASE && partner.value < C0_BASE + 0x20 }

    /// Undoes the substitution in a text or attribute value from libxml2. A text without byte 0xF4
    /// holds no char from U+100000 up, so no ESC: it is returned as it is.
    static func unescape(_ s: String) -> String {
        guard mayHoldEscape(s) else { return s }
        var out = String.UnicodeScalarView()
        var it = s.unicodeScalars.makeIterator()
        while let scalar = it.next() {
            guard scalar == ESC, let partner = it.next() else { out.append(scalar); continue }
            if partner == ESC {
                out.append(ESC)
            } else if isC0Partner(partner) {
                out.append(Unicode.Scalar(UInt8(partner.value - C0_BASE)))
            } else {
                out.append(scalar) // unreachable by the invariant above; kept as it came
                out.append(partner)
            }
        }
        return String(out)
    }
}

/// Swift only (final review I3): the most attributes one tag may have. libxml2 (through
/// `XMLParser`) takes time quadratic in a tag's attribute count — 0.13 s for 20,000, 12.6 s for
/// 200,000 with no delegate at all — so a tag with more fails here, before libxml2 reads it,
/// with an `XmlPullParserException`. KXmlParser has no limit; no real FB2 tag has more than a few.
let KXML_MAX_ATTRIBUTES = 1_024

/// A single-byte charset whose bytes 0x00–0x7F are ASCII, by the names Java gives it (lowercase).
/// For these the raw bytes can be followed and C0 bytes dropped or made spaces in place.
func isSingleByteASCIICompatible(_ charset: String) -> Bool {
    // The name is the book's: compared scalar by scalar, lengths in UTF-16 units (ExactText, KotlinText).
    let name = charset.asciiLowercased()
    let scalars = Array(name.unicodeScalars)
    let prefixes = ["iso-8859-", "iso8859-", "iso8859_", "iso_8859-", "windows-125", "cp125", "koi8-", "koi8_"]
    let names = ["us-ascii", "ascii", "iso646-us", "latin1", "l1", "cp866", "ibm866", "866"]
    return names.contains { scalarsEqual(name, $0) }
        || prefixes.contains { scalars.starts(with: $0.unicodeScalars) && name.utf16Length > $0.utf16Length }
}

/// Follows the markup of the decoded book, char by char (UTF-8 bytes, single-byte charset bytes, or
/// code units of another charset), knowing only what the substitutions and the entity check need:
/// text, tag, attribute value, comment, PI, CDATA, DOCTYPE (with its internal subset and quoted
/// strings), the element depth, character references to ESC.
struct KXmlMarkupScan {
    private enum State: Equatable {
        case text, lt, bang, comment, pi, cdata, tag, attribute(UInt32), decl, declString(UInt32)
    }
    private var state = State.text
    private var bang: [UInt32] = []          // the chars after "<!", until they say what follows
    private var piTarget: [UInt32] = []      // the first chars after "<?"
    private var h1: UInt32 = 0, h2: UInt32 = 0 // the previous two chars (for "-->", "?>", "]]>")
    private var inSubset = false             // inside a DOCTYPE's [ … ]
    private var isEndTag = false
    private var lastInTag: UInt32 = 0        // the last non-space char of the tag so far
    private var attributesInTag = 0          // quoted values in the tag so far (KXML_MAX_ATTRIBUTES)
    private var depth = 0
    private var droppedBeforeRoot = false
    private(set) var sawRoot = false
    /// Text other than whitespace (chars up to U+0020) outside the markup before the root element.
    private(set) var prologText = false
    private(set) var failure: XmlPullParserException?

    // A character reference being read ("&", "&#", "&#x", digits), held back until it is known
    // whether it names ESC. Its leading zeros are counted, not held (there may be any number).
    private var ref: [UInt8]?
    private var refHex = false
    private var refValue: UInt32 = 0
    private var refDigits = 0
    private var refZeros = 0

    /// True when the input so far is only what KXmlParser takes as an empty document: no element,
    /// nothing but whitespace (KXmlParser: chars up to U+0020) and complete comments, PIs, DOCTYPE.
    var isEmptyDocument: Bool { !sawRoot && !prologText && state == .text && !inSubset && failure == nil }

    private static let DASHES: [UInt32] = [0x2D, 0x2D]
    private static let CDATA: [UInt32] = Array("[CDATA[".unicodeScalars.map(\.value))
    private static let ENTITY: [UInt32] = Array("ENTITY".unicodeScalars.map(\.value))

    private var insideRoot: Bool { sawRoot && depth > 0 }

    /// What a forbidden C0 char becomes where it is: kept (as a substitute), a space, or dropped.
    private enum C0Handling { case substitute, space, drop }
    private var c0Handling: C0Handling {
        switch state {
        case .text: return insideRoot ? .substitute : .drop
        case .attribute, .comment, .pi, .cdata, .declString: return .substitute
        case .lt, .bang, .tag, .decl: return .space
        }
    }

    /// Where libxml2 hands chars on as a text or attribute value (or ignores them): an ESC of the
    /// book is doubled here, and a reference to ESC is rewritten.
    private var escapesHere: Bool {
        switch state {
        case .text: return insideRoot
        case .attribute, .comment, .pi, .cdata, .declString: return true
        default: return false
        }
    }

    /// Where a character reference is a reference (not in a comment, PI or CDATA).
    private var refsHere: Bool {
        switch state {
        case .text: return insideRoot
        case .attribute, .declString: return true
        default: return false
        }
    }

    /// The UTF-8 bytes of the decoded book with the substitutions made. The bytes are whole chars
    /// (the decoders hand over complete chars only).
    mutating func transform(_ bytes: [UInt8]) -> [UInt8] { run(bytes, utf8: true) }

    /// The bytes of a single-byte ASCII-compatible charset with only the drop and the space made
    /// (a C0 char KXmlParser keeps stays as it is: libxml2 still rejects it).
    mutating func transformSingleByte(_ bytes: [UInt8]) -> [UInt8] { run(bytes, utf8: false) }

    /// What is still held back at the end of the input (a character reference cut off).
    mutating func finish() -> [UInt8] {
        var out: [UInt8] = []
        flushRef(&out)
        return out
    }

    private mutating func run(_ bytes: [UInt8], utf8: Bool) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(bytes.count + 16)
        var i = 0
        let n = bytes.count
        while i < n {
            if failure != nil { return out }
            // Fast path: inside the root, text up to the next '<', '&', C0 char or 0xF4 (a possible
            // ESC) changes no state but the history -- copied whole (a base64 binary is megabytes).
            if state == .text && sawRoot && ref == nil {
                let j = bytes.withUnsafeBufferPointer { p -> Int in
                    var j = i
                    while j < n && !Self.stopsText[Int(p[j])] { j += 1 }
                    return j
                }
                if j > i {
                    out += bytes[i..<j]
                    h2 = j - i >= 2 ? Self.unit(bytes[j - 2]) : h1
                    h1 = Self.unit(bytes[j - 1])
                    i = j
                    continue
                }
            }
            let b = bytes[i]
            if utf8 && ref != nil && b < 0x80 && !KXmlEscape.isForbiddenC0(b) && readRef(b, &out) {
                step(UInt32(b))
                i += 1
                continue
            }
            if b < 0x80 || !utf8 {
                if KXmlEscape.isForbiddenC0(b) {
                    flushRef(&out)
                    switch c0Handling {
                    case .substitute:
                        if utf8 { out += KXmlEscape.escUTF8; out += KXmlEscape.c0UTF8(b) } else { out.append(b) }
                        step(0x20)
                    case .space: out.append(0x20); step(0x20)
                    case .drop: if !sawRoot { droppedBeforeRoot = true }
                    }
                } else if utf8 && b == 0x26 && refsHere { // '&': maybe a reference to ESC
                    ref = [b]
                    refHex = false; refValue = 0; refDigits = 0; refZeros = 0
                    step(UInt32(b))
                } else {
                    out.append(b)
                    step(b < 0x80 ? UInt32(b) : 0x80)
                }
                i += 1
            } else {
                flushRef(&out)
                // A multi-byte char: only "is it ESC" matters, the scan sees any char above ASCII.
                let width = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : 2
                let end = min(i + width, n)
                if width == 4 && end - i == 4 && Array(bytes[i..<end]) == KXmlEscape.escUTF8 && escapesHere {
                    out += KXmlEscape.escUTF8
                }
                out += bytes[i..<end]
                step(0x80)
                i = end
            }
        }
        return out
    }

    /// One more ASCII byte of a held-back reference: true when it was taken (held, or the reference
    /// ended), false when it ends the reference without belonging to it (the held bytes are flushed
    /// and the byte must be handled as usual).
    private mutating func readRef(_ b: UInt8, _ out: inout [UInt8]) -> Bool {
        guard var held = ref else { return false }
        let hashSeen = held.count >= 2
        if !hashSeen {
            if b == 0x23 { held.append(b); ref = held; return true } // "&#"
            flushRef(&out)
            return false
        }
        if b == 0x78 && !refHex && refDigits == 0 && held.count == 2 { // "&#x" (lowercase only)
            refHex = true
            held.append(b); ref = held
            return true
        }
        let digit: UInt32?
        switch b {
        case 0x30...0x39: digit = UInt32(b - 0x30)
        case 0x41...0x46 where refHex: digit = UInt32(b - 0x41 + 10)
        case 0x61...0x66 where refHex: digit = UInt32(b - 0x61 + 10)
        default: digit = nil
        }
        if let digit {
            refDigits += 1
            if refValue == 0 && digit == 0 {
                refZeros += 1
            } else {
                held.append(b)
                ref = held
                refValue = refValue * (refHex ? 16 : 10) + digit
                // Past U+10FFFF it cannot name ESC: hand it on as it is (at most 3 + 7 bytes held).
                if refValue > 0x10FFFF { flushRef(&out) }
            }
            return true
        }
        if b == 0x3B && refDigits > 0 && refValue == 0x10FFFD { // ';' of a reference to ESC
            ref = nil
            out += KXmlEscape.escUTF8
            out += KXmlEscape.escUTF8
            return true
        }
        flushRef(&out)
        return false
    }

    private mutating func flushRef(_ out: inout [UInt8]) {
        guard let held = ref else { return }
        ref = nil
        let head = refHex ? 3 : min(held.count, 2)
        out += held[..<head]
        out += [UInt8](repeating: 0x30, count: refZeros)
        out += held[head...]
    }

    /// The bytes that end the fast path through text: '<', '&', a forbidden C0 char, 0xF4.
    private static let stopsText: [Bool] = (0..<256).map { (b: Int) -> Bool in
        let byte = UInt8(b)
        if byte == 0x3C || byte == 0x26 || byte == 0xF4 { return true }
        return KXmlEscape.isForbiddenC0(byte)
    }

    /// The char the slow path would have stepped for byte `b` (any byte of a multi-byte char is "above ASCII").
    private static func unit(_ b: UInt8) -> UInt32 { b < 0x80 ? UInt32(b) : 0x80 }

    /// One char of input that is passed on unchanged (another charset): only the entity check and
    /// the empty-document state are kept.
    mutating func observe(_ unit: UInt32) {
        if !observedAny {
            observedAny = true
            if unit == 0xFEFF { return } // the byte-order mark KXmlParser's charset detection consumed
        }
        step(unit)
    }
    private var observedAny = false

    private mutating func step(_ u: UInt32) {
        if failure != nil { return }
        let before = state
        advance(u)
        // A comment, PI or CDATA section starts with no history: "<!-->" and "<?>" do not end it.
        if state != before && (state == .comment || state == .pi || state == .cdata) {
            h1 = 0
            h2 = 0
        } else {
            h2 = h1
            h1 = u
        }
    }

    private mutating func advance(_ u: UInt32) {
        switch state {
        case .text:
            if u == 0x3C { state = .lt } else if !sawRoot && u > 0x20 && !inSubset { prologText = true }
        case .lt:
            switch u {
            case 0x21: state = .bang; bang = []                   // "<!"
            case 0x3F: state = .pi; piTarget = []                 // "<?"
            case 0x2F: state = .tag; isEndTag = true; lastInTag = 0; attributesInTag = 0
            default:
                state = .tag; isEndTag = false; lastInTag = u; attributesInTag = 0
                sawRoot = true
            }
        case .bang:
            bang.append(u)
            if bang == Self.DASHES { state = .comment; return }
            if bang == Self.CDATA { state = .cdata; return }
            if bang == Self.ENTITY {
                failure = XmlPullParserException(message: "unsupported entity declaration")
                return
            }
            if Self.DASHES.starts(with: bang) || Self.CDATA.starts(with: bang) || Self.ENTITY.starts(with: bang) { return }
            state = .decl
            stepDecl(u)
        case .comment:
            if u == 0x3E && h1 == 0x2D && h2 == 0x2D { state = afterMarkup }
        case .pi:
            if piTarget.count < 4 {
                piTarget.append(u)
                checkXmlDeclaration()
            }
            if u == 0x3E && h1 == 0x3F { state = afterMarkup }
        case .cdata:
            if u == 0x3E && h1 == 0x5D && h2 == 0x5D { state = .text }
        case .tag:
            if u == 0x22 || u == 0x27 {
                state = .attribute(u)
                attributesInTag += 1
                if attributesInTag > KXML_MAX_ATTRIBUTES {
                    failure = XmlPullParserException(message: "more than \(KXML_MAX_ATTRIBUTES) attributes in one tag")
                    return
                }
            } else if u == 0x3E {
                if isEndTag { depth -= 1 } else if lastInTag != 0x2F { depth += 1 }
                state = .text
            } else if u > 0x20 {
                lastInTag = u
            }
        case .attribute(let quote):
            if u == quote { state = .tag; lastInTag = u }
        case .decl:
            stepDecl(u)
        case .declString(let quote):
            if u == quote { state = .decl }
        }
    }

    /// KXmlParser reads an XML declaration only at the very start: after chars it ignored (the C0
    /// chars dropped here, which libxml2 never sees) it is "Unexpected token". (Elsewhere libxml2
    /// rejects a late declaration itself.)
    private mutating func checkXmlDeclaration() {
        guard droppedBeforeRoot, !sawRoot, piTarget.count == 4 else { return }
        let name = piTarget.prefix(3).map { $0 | 0x20 }   // ASCII case-insensitive
        let next = piTarget[3]
        if name == [0x78, 0x6D, 0x6C] && (next <= 0x20 || next == 0x3F) {
            failure = XmlPullParserException(message: "Unexpected token")
        }
    }

    /// Inside `<!DOCTYPE …>` or a declaration of its internal subset.
    private mutating func stepDecl(_ u: UInt32) {
        switch u {
        case 0x22, 0x27: state = .declString(u)
        case 0x5B: inSubset = true                          // "["
        case 0x5D: inSubset = false                         // "]"
        case 0x3C: state = .lt                              // a declaration, comment or PI in the subset
        case 0x3E: state = inSubset ? .decl : .text         // the end of an inner declaration / the DOCTYPE
        default: break
        }
    }

    /// Where a comment or PI returns to: the DOCTYPE's subset it was in, or text.
    private var afterMarkup: State { inSubset ? .decl : .text }
}
