import Foundation

// KXmlParser (what Android's `XmlPullParserFactory` returns: `com.android.org.kxml2.io.KXmlParser`,
// on a device and in the Robolectric run that produces the golden) on top of Foundation's
// `XMLParser`, as far as `Fb2Parser` can tell the two apart. Every behaviour below was observed by
// running the KXmlParser class of Robolectric's android-all 14 on JDK 17 against the same inputs as
// `XMLParser` (PARITY.md §5):
//
// - Text: KXmlParser's `next()` hands over ONE text event per run of character data between two
//   tags -- entity and character references, CDATA sections, and the text on both sides of a
//   comment or processing instruction all merged. `XMLParser` delivers many pieces; they are joined
//   here and handed over when the next tag (or the end) comes.
// - Encoding: KXmlParser picks the charset from the first four bytes (BOM / UTF-16 / UTF-32 shapes)
//   or the XML declaration's `encoding`, else UTF-8, and decodes with Java's replacing decoder: an
//   invalid UTF-8 byte becomes U+FFFD where libxml2 stops with an error, and a UTF-8 BOM wins over a
//   declaration naming another charset. The bytes it reads before it knows the charset (up to the
//   declaration's `>`, or the first four) are taken one byte per char. `KXmlInput` reproduces this
//   for every input KXmlParser reads as UTF-8 or windows-1251 (Java's own table, `javaWindows1251`,
//   under every name an Android device reads as windows-1251, by the rule the charset probes of
//   2026-12-08 on Android emulators of API 26-37 showed (`cp 1251`, `x-CP1251`, `cp01251`, at most
//   two `x-` prefixes; not the JDK's rule: the JDK name `cp5347` is refused, as on a device); the
//   names near windows-1251 a device refuses (`win-1251`, `X-CP1251`, `cp5347`, `x-x-x-cp1251`) fail
//   with its message; both decided by a fixed list of alias keys, not by the platform's charset table)
//   and hands `XMLParser` UTF-8 with the declaration's encoding rewritten to "UTF-8"; any other
//   charset is left to libxml2 (see KXmlCompat+Markup.swift for what each charset gets).
// - End of input: KXmlParser ends the document without an error when the input stops inside text or
//   right after a complete tag, however many elements are still open (a truncated download opens with
//   what was read), but throws "Dangling <" when a `<` is among the last three chars. `KXmlInput`
//   ends the input with the end tags of the still open elements, whose end events are not passed on.
// - Entity declarations: KXmlParser does not read the DTD, so any entity but the five predefined
//   ones is "unresolved" and the parse fails. libxml2 would expand declared internal ones (an "XML
//   bomb" among them) and silently drop an external one (nothing is read: no external entity is
//   ever resolved); a document that declares an entity is refused here before anything is expanded
//   (`KXmlMarkupScan` finds the declaration, skipping comments, PIs and quoted strings). With a
//   DOCTYPE naming an external DTD (never read on either side) both turn an undeclared entity into
//   nothing (`a&nbsp;b` is "ab"). (Default attribute values from an `<!ATTLIST` are applied by both.)
// - Raw C0 control chars: see KXmlCompat+Markup.swift (kept, a space, or ignored, as KXmlParser does).
// - An input with no element at all (empty, whitespace, a declaration, comments) ends without an
//   error, as KXmlParser's END_DOCUMENT; libxml2's own errors carry its message.
//
// Known differences that remain (KXmlParser is lenient where libxml2 is not): a character reference
// to a control char, NUL, U+FFFE/U+FFFF or a lone surrogate; a raw C0 char inside the document of a
// book in another charset than UTF-8 / windows-1251; a duplicated attribute, a second root element,
// or a declared but unused entity make the parse fail here and not on Android; attribute values keep
// tabs and newlines on Android and get them as spaces here; with several attributes ending in "href"
// Android takes the first in document order, which `XMLParser` does not expose (they are sorted by
// name here); a charset other than UTF-8 / windows-1251 is decoded by libxml2 (iconv), which differs
// from Java for bytes the charset leaves undefined and in which charset names it knows. A UTF-16
// byte-order mark with a declaration naming windows-1251: KXmlParser lets the BOM win, here the
// bytes go to libxml2, which fails on larger books. A lone quote inside a comment or PI within a
// DOCTYPE's internal subset: libxml2's push parser depends on where the chunks are cut. And two
// limits KXmlParser does not have (final review I3, PARITY.md §9): more than KXML_MAX_DEPTH (4,096)
// open elements is an `IllegalStateException`, more than KXML_MAX_ATTRIBUTES (1,024) attributes in
// one tag an `XmlPullParserException` (libxml2's time is quadratic in them); no real FB2 comes near.

/// The deepest element nesting read (ruling R25): one more open element fails the parse with an
/// `IllegalStateException`. No real FB2 nests anywhere near it.
let KXML_MAX_DEPTH = 4_096

/// Kotlin's `XmlPullParserException`: what KXmlParser throws for input it cannot parse.
struct XmlPullParserException: Error, LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// A KXmlParser event as `Fb2Parser`'s loop sees it (namespace processing off: names as written).
enum KXmlEvent {
    /// `attributes` in no document order (see above): sorted by name, scalar by scalar.
    case startTag(name: String, attributes: [(name: String, value: String)])
    case text(String)
    case endTag(name: String)
}

/// Reads `input` (opened and closed here) and hands every event to `onEvent`, as `Fb2Parser`'s
/// `while (eventType != END_DOCUMENT)` loop over KXmlParser sees them. Whatever `onEvent` throws
/// stops the parse and is rethrown (a `CancellationError` included); input it cannot parse throws
/// `XmlPullParserException`, a failed read the stream's error.
///
/// `maxTextBytes` bounds one text event while it is joined: KXmlParser holds a whole text node too,
/// but here a node over the bound (counted as the builder counts, two bytes per UTF-16 unit) throws
/// `BookTooLargeException` before it is complete. Give the larger of the builder's two budgets: any
/// event over it would make the builder throw the same.
func readKXmlEvents(_ input: InputStream, maxTextBytes: Int64, onEvent: @escaping (KXmlEvent) throws -> Void) throws {
    let source = KXmlInput(input)
    let delegate = KXmlDelegate(maxTextBytes: maxTextBytes, onEvent: onEvent)
    source.openElements = { [unowned delegate] in
        delegate.closing = true
        return delegate.openElements
    }
    let parser = XMLParser(stream: source)
    parser.shouldProcessNamespaces = false
    parser.shouldReportNamespacePrefixes = false
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    parser.delegate = delegate
    delegate.parser = parser
    delegate.unescapes = { source.substitutes }
    let ok = parser.parse()
    source.close()
    if let failure = delegate.failure { throw failure }
    if let failure = source.failure { throw failure }
    if !ok {
        // KXmlParser ends an input holding no element (empty, whitespace, a declaration, comments)
        // with END_DOCUMENT; libxml2 calls it an error. Fb2Parser then says "No chapters found".
        if !delegate.sawElement && source.isEmptyDocument { return }
        throw XmlPullParserException(message: delegate.firstError
            ?? "XML parse error \((parser.parserError as NSError?)?.code ?? -1) (line \(parser.lineNumber))")
    }
    delegate.flushText()
    if let failure = delegate.failure { throw failure }
}

private final class KXmlDelegate: NSObject, XMLParserDelegate {
    weak var parser: XMLParser?
    private let maxTextBytes: Int64
    private let onEvent: (KXmlEvent) throws -> Void

    /// The elements started and not yet ended, outermost first (names as written).
    var openElements: [String] = []
    /// Set once `KXmlInput` has appended the end tags of `openElements`: those end events are not real.
    var closing = false
    private(set) var failure: (any Error)?

    private var pending: String?
    private var pendingUnits: Int64 = 0
    /// The last char counted was an ESC: the next one is its partner (`KXmlEscape`).
    private var afterEscape = false

    /// Whether texts and attribute values carry `KXmlEscape` substitutes (asked once parsing has begun).
    var unescapes: () -> Bool = { false }
    private(set) var sawElement = false
    /// libxml2's message for the first error it reported, with its line.
    private(set) var firstError: String?

    init(maxTextBytes: Int64, onEvent: @escaping (KXmlEvent) throws -> Void) {
        self.maxTextBytes = maxTextBytes
        self.onEvent = onEvent
    }

    private func fail(_ error: any Error) {
        if failure == nil { failure = error }
        parser?.abortParsing()
    }

    private func emit(_ event: KXmlEvent) {
        guard failure == nil else { return }
        do { try onEvent(event) } catch { fail(error) }
    }

    func flushText() {
        guard let text = pending else { return }
        pending = nil
        pendingUnits = 0
        afterEscape = false
        emit(.text(unescapes() ? KXmlEscape.unescape(text) : text))
    }

    /// The UTF-16 length `s` will have once unescaped (`afterEscape` carries a pair split between pieces).
    private func originalUnits(_ s: String) -> Int64 {
        guard unescapes(), afterEscape || KXmlEscape.mayHoldEscape(s) else { return Int64(s.utf16Length) }
        var units: Int64 = 0
        for scalar in s.unicodeScalars {
            if afterEscape {
                afterEscape = false
                // ESC ESC is ESC; ESC + partner is one C0 char; anything else (unreachable by the
                // invariant in KXmlCompat+Markup.swift) stays both chars, as `unescape` keeps it.
                units += scalar == KXmlEscape.ESC ? 2 : KXmlEscape.isC0Partner(scalar) ? 1 : 2 + Int64(UTF16.width(scalar))
            } else if scalar == KXmlEscape.ESC {
                afterEscape = true
            } else {
                units += Int64(UTF16.width(scalar))
            }
        }
        return units
    }

    private func appendText(_ s: String) {
        guard failure == nil else { return }
        pendingUnits += originalUnits(s)
        if pendingUnits * 2 > maxTextBytes {
            fail(BookTooLargeException(message: "Book is too large to open safely."))
            return
        }
        if pending == nil { pending = s } else { pending!.append(s) } // in place: a binary is megabytes
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        flushText()
        sawElement = true
        // Swift only (ruling R25): KXmlParser has no limit; here every open element is held (and
        // by the builder too), so 2,000,000 unclosed <section> took 548 MB.
        if openElements.count >= KXML_MAX_DEPTH {
            fail(IllegalStateException(message: "FB2 elements are nested more than \(KXML_MAX_DEPTH) deep."))
            return
        }
        openElements.append(elementName)
        let unescape = unescapes()
        let attributes = attributeDict
            .map { (name: $0.key, value: unescape ? KXmlEscape.unescape($0.value) : $0.value) }
            .sorted { Array($0.name.unicodeScalars).lexicographicallyPrecedes(Array($1.name.unicodeScalars)) }
        emit(.startTag(name: elementName, attributes: attributes))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        flushText()
        if !openElements.isEmpty { openElements.removeLast() }
        if !closing { emit(.endTag(name: elementName)) }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { appendText(string) }

    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) { appendText(whitespaceString) }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { appendText(String(decoding: CDATABlock, as: UTF8.self)) }

    // KXmlParser resolves only the predefined entities: refuse any declared one before libxml2 expands it.
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        fail(XmlPullParserException(message: "unsupported entity declaration: \(name)"))
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        fail(XmlPullParserException(message: "unsupported entity declaration: \(name)"))
    }

    func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?, systemID: String?, notationName: String?) {
        fail(XmlPullParserException(message: "unsupported entity declaration: \(name)"))
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { nil }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        guard firstError == nil else { return }
        let info = (parseError as NSError).userInfo
        let message = (info["NSXMLParserErrorMessage"] as? String).map { $0.kotlinTrim() } ?? "XML parse error \((parseError as NSError).code)"
        let line = (info["NSXMLParserErrorLineNumber"] as? Int) ?? parser.lineNumber
        firstError = "\(message) (line \(line))"
    }
}

/// The bytes `XMLParser` reads: the book file as KXmlParser would decode it (see the top of this
/// file), then the end tags of the elements still open. One instance per parse;
/// `XMLParser` reads it synchronously on the parsing thread.
final class KXmlInput: InputStream {
    private let source: InputStream
    /// Called once, at the end of the book's bytes: the elements still open, outermost first.
    var openElements: () -> [String] = { [] }
    private(set) var failure: (any Error)?

    private enum Phase { case sniff, body, end, closers, done }
    private var phase = Phase.sniff
    private var status = Stream.Status.notOpen

    private var out: [UInt8] = []
    private var outPos = 0

    /// true: KXmlParser reads the book as UTF-8 or windows-1251 -- decoded here, handed on as UTF-8.
    /// false: another charset, named by `charset` -- the bytes are handed on as they are.
    private var utf8 = true
    /// Set for windows-1251: the book is decoded with Java's table instead of the UTF-8 decoder.
    private var windows1251 = false
    private var charset: String?
    private var decoder = JavaUTF8StreamDecoder()
    /// UTF-8 output held until the first `>` so the XML declaration's encoding can be rewritten.
    private var declHold: [UInt8]? = []
    /// The last three chars KXmlParser read (UTF-16 units; raw bytes for another charset).
    private var tail: [UInt16] = []
    /// Where in the markup the book's chars are (KXmlCompat+Markup.swift).
    private var scan = KXmlMarkupScan()
    /// Another charset's bytes not yet a whole code unit (UTF-16 / UTF-32).
    private var unitBytes: [UInt8] = []

    /// The book's input was only what KXmlParser reads as an empty document (no element at all).
    var isEmptyDocument: Bool { scan.isEmptyDocument }
    /// The book is UTF-8 here, so raw C0 chars were substituted (`KXmlEscape`): undo it in what libxml2 hands on.
    var substitutes: Bool { utf8 }

    private static let CHUNK = 64 * 1024
    /// KXmlParser's char buffer: the XML declaration must end within it.
    private static let BUFFER_CHARS = 8192

    init(_ source: InputStream) {
        self.source = source
        super.init(data: Data())
    }

    override func open() {
        source.open()
        status = .open
    }

    override func close() {
        source.close()
        status = .closed
    }

    override var streamStatus: Stream.Status { status }
    override var streamError: (any Error)? { failure }
    override var hasBytesAvailable: Bool { phase != .done || outPos < out.count }
    override func getBuffer(_ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, length len: UnsafeMutablePointer<Int>) -> Bool { false }
    override func property(forKey key: Stream.PropertyKey) -> Any? { nil }
    override func setProperty(_ property: Any?, forKey key: Stream.PropertyKey) -> Bool { false }
    override func schedule(in aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}
    override func remove(from aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        while outPos >= out.count {
            if failure != nil { status = .error; return -1 }
            if phase == .done { status = .atEnd; return 0 }
            out.removeAll(keepingCapacity: true)
            outPos = 0
            step()
        }
        let n = min(len, out.count - outPos)
        out.withUnsafeBufferPointer { buffer.update(from: $0.baseAddress! + outPos, count: n) }
        outPos += n
        return n
    }

    private func fail(_ error: any Error) {
        if failure == nil { failure = error }
    }

    private func readSource(_ max: Int) -> [UInt8]? {
        var chunk = [UInt8](repeating: 0, count: max)
        let n = chunk.withUnsafeMutableBufferPointer { source.read($0.baseAddress!, maxLength: max) }
        if n < 0 {
            fail(source.streamError ?? CocoaError(.fileReadUnknown))
            return nil
        }
        chunk.removeSubrange(n...)
        return chunk
    }

    private func step() {
        switch phase {
        case .sniff: sniff()
        case .body: body()
        case .end: end()
        case .closers: closers()
        case .done: break
        }
    }

    /// KXmlParser's `setInput(InputStream, null)`: the charset from the first four bytes or the XML
    /// declaration; the bytes read meanwhile are chars of one byte each (bytecode of
    /// `KXmlParser.setInput`, PARITY.md §5).
    private func sniff() {
        phase = .body
        var head: [UInt8] = []
        while head.count < 4 {
            guard let b = readSource(1) else { return }
            if b.isEmpty { break }
            head.append(b[0])
        }
        var prefix = head   // the chars KXmlParser holds, one per byte
        var name: String?
        if head.count == 4 {
            let first4 = head.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            switch first4 {
            case 0x0000_FEFF: name = "UTF-32BE"
            case 0xFFFE_0000: name = "UTF-32LE"
            case 0x0000_003C: name = "UTF-32BE"
            case 0x3C00_0000: name = "UTF-32LE"
            case 0x003C_003F: name = "UTF-16BE"
            case 0x3C00_3F00: name = "UTF-16LE"
            case 0x3C3F_786D: // "<?xm": read up to the declaration's '>'
                while true {
                    guard let b = readSource(1) else { return }
                    if b.isEmpty { break }
                    if prefix.count == Self.BUFFER_CHARS {
                        fail(XmlPullParserException(message: "Invalid stream or encoding: java.lang.ArrayIndexOutOfBoundsException"))
                        return
                    }
                    prefix.append(b[0])
                    if b[0] == UInt8(ascii: ">") {
                        switch Self.declaredEncoding(prefix) {
                        case .none: break
                        case .some(.success(let found)): name = found
                        case .some(.failure(let error)): fail(error); return
                        }
                        break
                    }
                }
            default:
                if first4 & 0xFFFF_0000 == 0xFEFF_0000 {
                    name = "UTF-16BE"
                } else if first4 & 0xFFFF_0000 == 0xFFFE_0000 {
                    name = "UTF-16LE"
                } else if first4 & 0xFFFF_FF00 == 0xEFBB_BF00 {
                    name = "UTF-8"
                    prefix = [head[3]]
                }
            }
        }
        if let name, Self.isAndroidWindows1251(name) {
            // windows-1251, the common legacy FB2 charset: decoded here with Java's own table, so it
            // gets everything a UTF-8 book gets (the declaration's encoding is rewritten to UTF-8).
            windows1251 = true
        } else if let name, !Self.isJavaUTF8(name), Self.isRefusedWindows1251Spelling(name) {
            // A name near windows-1251 a device refuses (win-1251, X-CP1251, cp5347, cp12510, …):
            // KXmlParser's InputStreamReader throws, where libxml2 might read the book.
            fail(XmlPullParserException(message: "Invalid stream or encoding: java.io.UnsupportedEncodingException: \(name)"))
            return
        } else if let name, !Self.isJavaUTF8(name) {
            // Another charset: libxml2 reads the same BOM / declaration and decodes the bytes itself.
            utf8 = false
            charset = name
            emitRaw(prefix)
            return
        }
        // UTF-8 / windows-1251: the held bytes are chars of one byte each (Latin-1), the rest is decoded.
        emitText(latin1String(Data(prefix)))
    }

    /// The `encoding` value of a declaration KXmlParser reads: `indexOf("encoding")`, then the next
    /// `"` or `'`, up to the same quote again. nil when there is none; a failure where KXmlParser
    /// throws (no quote, or no closing quote: an index out of range).
    private static func declaredEncoding(_ decl: [UInt8]) -> Result<String, XmlPullParserException>? {
        let key = Array("encoding".utf8)
        guard let at = decl.indices.first(where: { i in i + key.count <= decl.count && Array(decl[i..<(i + key.count)]) == key }) else { return nil }
        var i0 = at
        while i0 < decl.count && decl[i0] != UInt8(ascii: "\"") && decl[i0] != UInt8(ascii: "'") { i0 += 1 }
        let invalid = XmlPullParserException(message: "Invalid stream or encoding: java.lang.StringIndexOutOfBoundsException")
        guard i0 < decl.count else { return .failure(invalid) }
        let deli = decl[i0]
        i0 += 1
        guard let i1 = decl[i0...].firstIndex(of: deli) else { return .failure(invalid) }
        return .success(latin1String(Data(decl[i0..<i1])))
    }

    /// A charset name as ICU compares aliases (`ucnv_io_stripASCIIForCompare`): every character that
    /// is not an ASCII letter or digit dropped (punctuation, spaces, any non-ASCII char), letters
    /// lower-cased, and a `0` dropped when it starts a run of digits and the very next char is a digit
    /// (`cp01251` is `cp1251`; `cp12510`, `cp1251-0`, `0cp1251` and `cp0` keep theirs).
    private static func charsetKey(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        var key = String.UnicodeScalarView()
        var afterDigit = false
        for (i, scalar) in scalars.enumerated() {
            if ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) {
                key.append(scalar)
                afterDigit = false
            } else if scalar == "0" {
                if !afterDigit, i + 1 < scalars.count, ("0"..."9").contains(scalars[i + 1]) { continue }
                key.append(scalar)
            } else if ("1"..."9").contains(scalar) {
                key.append(scalar)
                afterDigit = true
            } else {
                afterDigit = false
            }
        }
        return String(key).asciiLowercased()
    }

    /// The keys of ICU's aliases of windows-1251 on an Android device.
    private static let androidWindows1251Keys = ["windows1251", "cp1251", "ansi1251", "ibm5347", "ibm5347p1001998"]

    /// The names an Android device reads as windows-1251. The charset probes of 2026-12-08
    /// (`Charset.forName` and a KXmlParser parse on Android emulators; API 26, 30, 33, 35 and 37 for
    /// the first, API 26 and 37 for the other three; identical on every level) show the rule, with no
    /// Java name check: the name's key (`charsetKey`) is an alias's key, or it is one after the
    /// literal, lower-case `x-` is taken off the front once or twice -- at most twice (fourth probe:
    /// `x-x-cp1251` read, `x-x-x-cp1251` refused; `X-CP1251`, `x-X-cp1251` and `xcp1251` refused).
    /// The JDK's names are all among them but `cp5347`, which a device refuses and so is refused here.
    private static func isAndroidWindows1251(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        for prefixes in 0...2 {
            let start = 2 * prefixes
            if prefixes > 0 {
                guard scalars.count >= start, scalars[start - 2] == "x", scalars[start - 1] == "-" else { return false }
            }
            let key = charsetKey(String(String.UnicodeScalarView(scalars[start...])))
            if androidWindows1251Keys.contains(where: { scalarsEqual(key, $0) }) { return true }
        }
        return false
    }

    /// The keys of names near windows-1251 that a device refuses (probes of 2026-12-08: `ms-cp1251`,
    /// `mscyrl`, `cp5347`, `win-1251`, `1251`, `cp1251_P100`, `0cp1251`, `cp12510`, `cp0`).
    private static let refusedWindows1251Keys = ["cp5347", "mscp1251", "mscyrl", "win1251", "1251", "cp1251p100", "0cp1251", "cp12510", "cp0"]

    /// A name near windows-1251 that fails here with a device's message, whatever libxml2 would make of
    /// it (checked after the names a device reads): its key, with any number of leading `x`s taken
    /// off, is an alias's key or a refused key, or is empty after at least one `x`. This covers what
    /// the probes refused with an `x` in front (`X-CP1251`, `x_cp1251`, `x-cp5347`, `x-`, `x-x-`,
    /// `x-x-x-cp1251`, `x-X-cp1251`, `x-win1251`); that any longer chain is refused, as a device
    /// takes off at most two `x-`, is inferred, not probed. A fixed list, so iOS and macOS refuse the
    /// same names whatever each platform's charset tables say; any other name (`koi8-r`,
    /// `x-mac-cyrillic`, …) is left to libxml2. A loop over the key, so a declaration of thousands
    /// of `x-` costs one pass.
    private static func isRefusedWindows1251Spelling(_ name: String) -> Bool {
        let key = Array(charsetKey(name).unicodeScalars)
        var start = 0
        while start < key.count && key[start] == "x" { start += 1 }
        let rest = String(String.UnicodeScalarView(key[start...]))
        if rest.isEmpty { return start > 0 }
        return (androidWindows1251Keys + refusedWindows1251Keys).contains { scalarsEqual(rest, $0) }
    }

    /// Java's names for UTF-8 (`Charset.forName`, case-insensitive): "UTF-8", "UTF8", "unicode-1-1-utf-8".
    private static func isJavaUTF8(_ name: String) -> Bool {
        ["utf-8", "utf8", "unicode-1-1-utf-8"].contains { scalarsEqual(name.asciiLowercased(), $0) }
    }

    private func body() {
        guard let chunk = readSource(Self.CHUNK) else { return }
        if chunk.isEmpty {
            if utf8 {
                if !windows1251 { emitText(decoder.finish()) }
                emitUTF8(scan.finish())
                releaseDecl()
            } else {
                out += scan.finish()
            }
            phase = .end
            return
        }
        if windows1251 {
            var text = String.UnicodeScalarView()
            for b in chunk { text.append(javaWindows1251[Int(b)]) }
            emitText(String(text))
        } else if utf8 {
            emitText(decoder.feed(chunk))
        } else {
            emitRaw(chunk)
        }
    }

    /// KXmlParser's `peekType`: a `<` with fewer than four chars left in the input is "Dangling <".
    private func end() {
        phase = .closers
        if tail.contains(0x3C) { fail(XmlPullParserException(message: "Dangling <")) }
    }

    /// Asked for only in a read after the one that handed over the book's last bytes: `XMLParser`
    /// feeds libxml2 each chunk before it reads the next, and libxml2 reports every complete token of
    /// a chunk then (observed, PARITY.md §5), so `openElements` is up to date. Were it not, an end
    /// tag here would not match and the parse would fail -- never pass silently.
    private func closers() {
        phase = .done
        emitInjected(openElements().reversed().map { "</\($0)>" }.joined())
    }

    private func emitText(_ text: String) {
        guard !text.isEmpty else { return }
        for unit in text.utf16.suffix(3) { remember(unit) }
        let bytes = scan.transform(Array(text.utf8))
        if let failure = scan.failure { fail(failure); return } // nothing of it reaches libxml2
        emitUTF8(bytes)
    }

    /// Another charset's bytes go on as they are, but for a single-byte ASCII-compatible one a C0 byte
    /// outside the root is dropped and one inside a tag made a space (`transformSingleByte`). The scan
    /// follows the rest only (for the entity check and the empty document), in code units for
    /// UTF-16 / UTF-32 and per byte otherwise -- exact for the multi-byte charsets whose second bytes
    /// are never ASCII markup.
    private func emitRaw(_ bytes: [UInt8]) {
        for b in bytes.suffix(3) { remember(UInt16(b)) }
        if let charset, isSingleByteASCIICompatible(charset) {
            let changed = scan.transformSingleByte(bytes)
            if let failure = scan.failure { fail(failure); return } // nothing of it reaches libxml2
            out.append(contentsOf: changed)
            return
        }
        let width: Int, bigEndian: Bool
        switch charset {
        case "UTF-16BE": (width, bigEndian) = (2, true)
        case "UTF-16LE": (width, bigEndian) = (2, false)
        case "UTF-32BE": (width, bigEndian) = (4, true)
        case "UTF-32LE": (width, bigEndian) = (4, false)
        default: (width, bigEndian) = (1, true)
        }
        if width == 1 {
            for b in bytes { scan.observe(UInt32(b)) }
        } else {
            unitBytes += bytes
            var i = 0
            while i + width <= unitBytes.count {
                let unit = unitBytes[i..<(i + width)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                scan.observe(bigEndian ? unit : unitBytes[i..<(i + width)].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
                i += width
            }
            unitBytes.removeFirst(i)
        }
        if let failure = scan.failure { fail(failure); return } // nothing of it reaches libxml2
        out.append(contentsOf: bytes)
    }

    private func remember(_ unit: UInt16) {
        tail.append(unit)
        if tail.count > 3 { tail.removeFirst(tail.count - 3) }
    }

    /// Text that is not the book's: in the book's charset, without touching `tail`.
    private func emitInjected(_ text: String) {
        guard !text.isEmpty else { return }
        if utf8 { emitUTF8(Array(text.utf8)); releaseDecl(); return }
        let cf = CFStringConvertIANACharSetNameToEncoding((charset ?? "") as CFString)
        guard cf != kCFStringEncodingInvalidId,
              let data = text.data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) else { return }
        out.append(contentsOf: data)
    }

    private func emitUTF8(_ bytes: [UInt8]) {
        guard var hold = declHold else { out.append(contentsOf: bytes); return }
        hold.append(contentsOf: bytes)
        declHold = hold
        if hold.contains(UInt8(ascii: ">")) || hold.count >= Self.BUFFER_CHARS { releaseDecl() }
    }

    /// Hands on the held start of the UTF-8 output; an XML declaration at its very start gets
    /// "UTF-8" as its encoding (the bytes are UTF-8 now, whatever it named -- KXmlParser ignored it).
    private func releaseDecl() {
        guard var hold = declHold else { return }
        declHold = nil
        if hold.starts(with: Array("<?xml".utf8)), let gt = hold.firstIndex(of: UInt8(ascii: ">")) {
            let decl = Array(hold[...gt])
            if case .some(.success(let value)) = Self.declaredEncoding(decl),
               let at = Self.valueRange(decl, value) {
                hold.replaceSubrange(at, with: Array("UTF-8".utf8))
            }
        }
        out.append(contentsOf: hold)
    }

    /// Where `declaredEncoding` found its value in `decl`.
    private static func valueRange(_ decl: [UInt8], _ value: String) -> Range<Int>? {
        let key = Array("encoding".utf8)
        guard let at = decl.indices.first(where: { i in i + key.count <= decl.count && Array(decl[i..<(i + key.count)]) == key }) else { return nil }
        guard let quote = decl[at...].firstIndex(where: { $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "'") }) else { return nil }
        let start = quote + 1
        let end = start + Array(value.unicodeScalars).count
        return end <= decl.count ? start..<end : nil
    }
}
