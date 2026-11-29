import Foundation

// The part of KXmlCompat that has to know where in the markup a char is (task-5 follow-up): which
// raw C0 control chars KXmlParser keeps, ignores or treats as a space, and where an entity is declared.
//
// KXmlParser (observed with the KXmlParser harness, task-5 report "Follow-up round"):
// - keeps a raw C0 char (U+0000–U+001F but tab, LF, CR) in text, in attribute values, in CDATA and so
//   in a `<binary>`'s text; skips it with a comment or PI; outside the root element it is ignorable
//   whitespace (`c <= ' '`), so NUL padding after `</FictionBook>` or before the root is ignored;
//   inside a tag it ends a name like a space (`<p\u{1}>` is `<p>`).
// - libxml2 rejects every one of them. So in UTF-8 input `KXmlMarkupScan` hands libxml2 a
//   reversible substitute where KXmlParser keeps the char, a space where it acts as one, and nothing
//   where it is ignored; `KXmlEscape.unescape` turns the text and attribute values back.
//
// The substitute: ESC = U+10FFFD (a private-use char, valid in XML text and attribute values but not
// in a name). A C0 char c is ESC followed by U+10FF00 + c; an ESC already in the book is ESC ESC.
// Every ESC therefore starts a pair, so the mapping is reversible for any input, a book that already
// contains ESC or U+10FF00–U+10FF1F included; any other char is untouched.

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
            } else if partner.value >= C0_BASE && partner.value < C0_BASE + 0x20 {
                out.append(Unicode.Scalar(UInt8(partner.value - C0_BASE)))
            } else {
                out.append(scalar) // never produced by KXmlMarkupScan
                out.append(partner)
            }
        }
        return String(out)
    }
}

/// Follows the markup of the decoded book, char by char (UTF-8 bytes, or code units of another
/// charset), knowing only what the substitutions and the entity check need: text, tag, attribute
/// value, comment, PI, CDATA, DOCTYPE (with its internal subset and quoted strings), the element depth.
struct KXmlMarkupScan {
    private enum State: Equatable {
        case text, lt, bang, comment, pi, cdata, tag, attribute(UInt32), decl, declString(UInt32)
    }
    private var state = State.text
    private var bang: [UInt32] = []          // the chars after "<!", until they say what follows
    private var h1: UInt32 = 0, h2: UInt32 = 0 // the previous two chars (for "-->", "?>", "]]>")
    private var inSubset = false             // inside a DOCTYPE's [ … ]
    private var isEndTag = false
    private var lastInTag: UInt32 = 0        // the last non-space char of the tag so far
    private var depth = 0
    private(set) var sawRoot = false
    /// Text other than whitespace (chars up to U+0020) outside the markup before the root element.
    private(set) var prologText = false
    private(set) var failure: XmlPullParserException?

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
        case .attribute, .comment, .pi, .cdata: return .substitute
        case .lt, .bang, .tag, .decl, .declString: return .space
        }
    }

    /// Whether an ESC already in the book is doubled here: wherever libxml2 hands the chars on
    /// (text, attribute values) or ignores them -- the places a substitute can be.
    private var escapesHere: Bool {
        switch state {
        case .text: return insideRoot
        case .attribute, .comment, .pi, .cdata: return true
        default: return false
        }
    }

    /// The UTF-8 bytes of the decoded book with the C0 substitutions made (for UTF-8 input). The
    /// bytes are whole chars (the decoder hands over complete sequences only).
    mutating func transform(_ bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(bytes.count + 16)
        var i = 0
        let n = bytes.count
        while i < n {
            // Fast path: inside the root, text up to the next '<', C0 char or 0xF4 (a possible ESC)
            // changes no state but the history -- copied whole (a base64 binary is megabytes of it).
            if state == .text && sawRoot {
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
            if b < 0x80 {
                if KXmlEscape.isForbiddenC0(b) {
                    switch c0Handling {
                    case .substitute: out += KXmlEscape.escUTF8; out += KXmlEscape.c0UTF8(b); step(0x20)
                    case .space: out.append(0x20); step(0x20)
                    case .drop: break
                    }
                } else {
                    out.append(b)
                    step(UInt32(b))
                }
                i += 1
            } else {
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

    /// The bytes that end the fast path through text: '<', a forbidden C0 char, 0xF4.
    private static let stopsText: [Bool] = (0..<256).map { b in b == 0x3C || b == 0xF4 || KXmlEscape.isForbiddenC0(UInt8(b)) }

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
            case 0x3F: state = .pi                                // "<?"
            case 0x2F: state = .tag; isEndTag = true; lastInTag = 0
            default:
                state = .tag; isEndTag = false; lastInTag = u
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
            if u == 0x3E && h1 == 0x3F { state = afterMarkup }
        case .cdata:
            if u == 0x3E && h1 == 0x5D && h2 == 0x5D { state = .text }
        case .tag:
            if u == 0x22 || u == 0x27 {
                state = .attribute(u)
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
