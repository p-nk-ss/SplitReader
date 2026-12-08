import Foundation
import Testing
@testable import MirrolitCore

/// `readKXmlEvents` against KXmlParser. Every expected event list is what
/// `com.android.org.kxml2.io.KXmlParser` (Robolectric android-all 14 -- the parser Android's
/// `XmlPullParserFactory` returns, on a device and in the golden run) produced for the same bytes on
/// JDK 17, namespace processing off, read with `next()` as `Fb2Parser.kt` does (PARITY.md §5).
/// Events print as `S name [attr=value …]`, `T text`, `E name`.
@Suite struct KXmlCompatTests {

    private func events(_ bytes: [UInt8], maxTextBytes: Int64 = 1 << 40) throws -> [String] {
        var out: [String] = []
        try readKXmlEvents(InputStream(data: Data(bytes)), maxTextBytes: maxTextBytes) { event in
            switch event {
            case let .startTag(name, attributes):
                out.append((["S \(name)"] + attributes.map { "\($0.name)=\($0.value)" }).joined(separator: " "))
            case let .text(t): out.append("T \(t)")
            case let .endTag(name): out.append("E \(name)")
            }
        }
        return out
    }

    private func events(_ text: String, maxTextBytes: Int64 = 1 << 40) throws -> [String] {
        try events(Array(text.utf8), maxTextBytes: maxTextBytes)
    }

    private func expectEvents(_ actual: [String], _ expected: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(scalarsEqual(actual, expected), "\(actual)", sourceLocation: sourceLocation)
    }

    // ── Text ──

    @Test("one text event per run of character data: references, CDATA, comments and PIs merged")
    func textIsCoalesced() throws {
        let xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<!DOCTYPE x>\n<FictionBook>\n<!-- c -->\n" +
            "<P id=\" q \">t&amp;u&#x41;&#66;v<![CDATA[c<d]]>w<?pi x?>z</P>\n <c/><e>&lt;&gt;&quot;&apos;</e><f>a&#x1F600;b</f>\n</FictionBook>\n"
        expectEvents(try events(xml), [
            "S FictionBook", "T \n\n", "S P id= q ", "T t&uABvc<dwz", "E P", "T \n ", "S c", "E c",
            "S e", "T <>\"'", "E e", "S f", "T a😀b", "E f", "T \n", "E FictionBook",
        ])
    }

    @Test("line ends are normalized to LF")
    func lineEnds() throws {
        expectEvents(try events("<FictionBook>\r\n<p>a\r\nb\rc</p>\r\n</FictionBook>"),
                     ["S FictionBook", "T \n", "S p", "T a\nb\nc", "E p", "T \n", "E FictionBook"])
    }

    @Test("NFD text is kept as written")
    func nfdKept() throws {
        expectEvents(try events("<FictionBook><p>cafe\u{301}</p></FictionBook>"), ["S FictionBook", "S p", "T cafe\u{301}", "E p", "E FictionBook"])
    }

    // ── Names and attributes (namespace processing off) ──

    @Test("an undeclared prefix is accepted and names keep it")
    func undeclaredPrefix() throws {
        expectEvents(try events("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<FictionBook><image l:href=\"#cover.jpg\"/><x:p a=\"1\">t</x:p></FictionBook>\n"),
                     ["S FictionBook", "S image l:href=#cover.jpg", "E image", "S x:p a=1", "T t", "E x:p", "E FictionBook"])
    }

    @Test("names keep their case; attribute references are resolved")
    func namesAndAttributeReferences() throws {
        expectEvents(try events("<FICTIONBOOK><Image xlink:href=\"#a&amp;b&#x41;\"/></FICTIONBOOK>"),
                     ["S FICTIONBOOK", "S Image xlink:href=#a&bA", "E Image", "E FICTIONBOOK"])
    }

    // ── Encodings ──

    @Test("a windows-1251 declaration is decoded")
    func windows1251() throws {
        let bytes: [UInt8] = Array("<?xml version=\"1.0\" encoding=\"windows-1251\"?>\n<FictionBook><p>".utf8) +
            [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, 0x20, 0xB8, 0xA8, 0x20, 0xB9] + Array("</p></FictionBook>".utf8)
        expectEvents(try events(bytes), ["S FictionBook", "S p", "T Привет ёЁ №", "E p", "E FictionBook"])
    }

    @Test("koi8-r and a UTF-16LE file with a BOM are decoded")
    func otherCharsets() throws {
        let koi8: [UInt8] = Array("<?xml version=\"1.0\" encoding=\"koi8-r\"?>\n<FictionBook><p>".utf8) +
            [0xF0, 0xD2, 0xC9, 0xD7, 0xC5, 0xD4] + Array("</p></FictionBook>".utf8)
        expectEvents(try events(koi8), ["S FictionBook", "S p", "T Привет", "E p", "E FictionBook"])
        var utf16: [UInt8] = [0xFF, 0xFE]
        for unit in "<?xml version=\"1.0\" encoding=\"utf-16\"?><FictionBook><p>u16 Привет</p></FictionBook>".utf16 {
            utf16 += [UInt8(unit & 0xFF), UInt8(unit >> 8)]
        }
        expectEvents(try events(utf16), ["S FictionBook", "S p", "T u16 Привет", "E p", "E FictionBook"])
    }

    @Test("a UTF-8 BOM wins over a declaration naming another charset")
    func bomWinsOverDeclaration() throws {
        let bytes: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("<?xml version=\"1.0\" encoding=\"windows-1251\"?><FictionBook><p>".utf8) +
            [0xD0, 0x9F] + Array("</p></FictionBook>".utf8)
        expectEvents(try events(bytes), ["S FictionBook", "S p", "T П", "E p", "E FictionBook"])
    }

    @Test("invalid UTF-8 becomes U+FFFD as Java decodes it, in text and in attributes")
    func invalidUTF8IsReplaced() throws {
        let text: [UInt8] = Array("<?xml version=\"1.0\" encoding=\"utf-8\"?><FictionBook><p>".utf8) +
            [0xED, 0xA0, 0x80, 0x7C, 0xF4, 0x90, 0x80, 0x80, 0x7C, 0xC0, 0xAF, 0x7C, 0xE2, 0x82] + Array("</p></FictionBook>".utf8)
        expectEvents(try events(text), ["S FictionBook", "S p", "T \u{FFFD}|\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}|\u{FFFD}\u{FFFD}|\u{FFFD}", "E p", "E FictionBook"])
        let attribute: [UInt8] = Array("<?xml version=\"1.0\" encoding=\"utf-8\"?><FictionBook><image l:href=\"#a".utf8) + [0xFF] + Array("b\"/></FictionBook>".utf8)
        expectEvents(try events(attribute), ["S FictionBook", "S image l:href=#a\u{FFFD}b", "E image", "E FictionBook"])
        // No declaration: UTF-8, so windows-1251 bytes are each a U+FFFD.
        let undeclared: [UInt8] = Array("<FictionBook><p>".utf8) + [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2] + Array("</p></FictionBook>".utf8)
        expectEvents(try events(undeclared), ["S FictionBook", "S p", "T \u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}", "E p", "E FictionBook"])
    }

    @Test("without a declaration the first four bytes are one char each")
    func firstFourBytesAreLatin1() throws {
        // "<p>" + "Пр": byte 4 (0xD0) is the char U+00D0, byte 5 (0x9F) a lone continuation byte.
        expectEvents(try events([0x3C, 0x70, 0x3E, 0xD0, 0x9F, 0xD1, 0x80] + Array("</p>".utf8)), ["S p", "T \u{D0}\u{FFFD}р", "E p"])
    }

    // ── Errors: which side produced them ──

    /// An error `KXmlInput` / the scan produce themselves (KXmlParser's own words, no line).
    private func expectOwnError(_ xml: String, _ message: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: XmlPullParserException(message: message), "\(xml)", sourceLocation: sourceLocation) { try events(xml) }
    }

    /// An error libxml2 reported: its message (captured in `parseErrorOccurred`) and its line.
    private func expectLibxml2Error(_ xml: String, _ prefix: String, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try events(xml)
            Issue.record("expected libxml2's \"\(prefix)…\" for \(xml)", sourceLocation: sourceLocation)
        } catch let error as XmlPullParserException {
            #expect(error.message.hasPrefix(prefix) && error.message.kotlinContains(" (line "), "\(error.message)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("expected an XmlPullParserException, got \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test("an unknown encoding, a declaration over 8192 chars or an unquoted encoding fails")
    func badDeclarations() throws {
        expectLibxml2Error("<?xml version=\"1.0\" encoding=\"x-bogus\"?>\n<FictionBook><p>hi</p></FictionBook>", "Unsupported encoding x-bogus")
        expectOwnError("<?xml version=\"1.0\"" + String(repeating: " ", count: 9000) + "?><FictionBook><p>x</p></FictionBook>",
                       "Invalid stream or encoding: java.lang.ArrayIndexOutOfBoundsException")
        expectOwnError("<?xml version='1.0' encoding=windows-1251?><FictionBook/>", "Invalid stream or encoding: java.lang.StringIndexOutOfBoundsException")
        // Up to 8192 chars is fine.
        expectEvents(try events("<?xml version=\"1.0\"" + String(repeating: " ", count: 8000) + "encoding=\"windows-1251\"?><FictionBook><p>x</p></FictionBook>"),
                     ["S FictionBook", "S p", "T x", "E p", "E FictionBook"])
    }

    // ── The end of the input ──

    @Test("input that stops inside text or after a complete tag ends the document without an error")
    func truncatedInputEnds() throws {
        expectEvents(try events("<FictionBook><p>one</p><p>tw"), ["S FictionBook", "S p", "T one", "E p", "S p", "T tw"])
        expectEvents(try events("<FictionBook><body><section><p>one</p></section>"),
                     ["S FictionBook", "S body", "S section", "S p", "T one", "E p", "E section"])
        expectEvents(try events("<FictionBook><body><section><p>one</p></section>\n  "),
                     ["S FictionBook", "S body", "S section", "S p", "T one", "E p", "E section", "T \n  "])
        expectEvents(try events("<FictionBook><binary id=\"a\">QUJD"), ["S FictionBook", "S binary id=a", "T QUJD"])
        expectEvents(try events("<FictionBook><body>"), ["S FictionBook", "S body"])
        expectEvents(try events("<FictionBook><a></a><bb>"), ["S FictionBook", "S a", "E a", "S bb"])
        expectEvents(try events("<FictionBook><p>x</p><!-- c -->"), ["S FictionBook", "S p", "T x", "E p"])
        expectEvents(try events("<FictionBook><p>x</p><![CDATA[y]]>"), ["S FictionBook", "S p", "T x", "E p", "T y"])
        expectEvents(try events("<FictionBook><p>x</p>&amp;"), ["S FictionBook", "S p", "T x", "E p", "T &"])
    }

    @Test("a truncated book longer than one read ends the document without an error")
    func truncatedLongBook() throws {
        let long = String(repeating: "Длинный абзац. ", count: 20_000) // ~ 540 KB, many 64 KB reads
        let xml = "<FictionBook><body><section><p>" + long + "</p></section><section><p>tw"
        expectEvents(try events(xml), ["S FictionBook", "S body", "S section", "S p", "T " + long, "E p", "E section", "S section", "S p", "T tw"])
    }

    @Test("a < among the last three chars is \"Dangling <\"; input that stops inside markup fails")
    func truncatedInsideMarkupFails() throws {
        expectOwnError("<FictionBook><body><section><p>one</p></section><p>", "Dangling <") // "<p>" at the end
        expectOwnError("<FictionBook><a>", "Dangling <")
        expectOwnError("<FictionBook><a></a><a>", "Dangling <")
        expectOwnError("<FictionBook><body><section><p>one</p></section><", "Dangling <")
        // corrupt.fb2: KXmlParser says "Dangling <" too.
        expectOwnError("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<FictionBook xmlns=\"http://www.gribuser.ru/xml/fictionbook/2.0\">\n<description>\n<t\n", "Dangling <")
        expectLibxml2Error("<FictionBook><body><section><p>one</p></section></bo", "expected '>'")
        expectLibxml2Error("<FictionBook><body><section><p>one &am", "EntityRef: expecting ';'")
        expectLibxml2Error("<FictionBook><p a=\"x", "Unescaped '<' not allowed in attributes values")
        expectLibxml2Error("<FictionBook><!-- c", "Comment not terminated")
    }

    @Test("malformed XML in the middle, or anything after the root element, fails with libxml2's message")
    func malformedFails() throws {
        expectLibxml2Error("<FictionBook><p>one</p><p>two</q><p>three</p></FictionBook>", "Opening and ending tag mismatch: p line 1 and q")
        expectLibxml2Error("<FictionBook><p>one</p></FictionBook>\ntrail<x/>", "Extra content at the end of the document")
        expectLibxml2Error("<FictionBook><p a=\"x<y\">t</p></FictionBook>", "Unescaped '<' not allowed in attributes values")
        expectLibxml2Error("<FictionBook><p>a & b</p></FictionBook>", "xmlParseEntityRef: no name")
        expectLibxml2Error("<FictionBook><p>a > b ]]> c</p></FictionBook>", "Sequence ']]>' not allowed in content")
        expectLibxml2Error("\n<?xml version=\"1.0\"?><FictionBook/>", "XML declaration allowed only at the start of the document")
        expectLibxml2Error("hello world", "Document is empty")
        // Character references to control chars still fail (KXmlParser keeps them; accepted).
        expectLibxml2Error("<FictionBook><p>a&#1;b</p></FictionBook>", "xmlParseCharRef: invalid xmlChar value 1")
    }

    @Test("an input with no element at all ends without an error, as KXmlParser's END_DOCUMENT")
    func emptyDocuments() throws {
        // KXmlParser: END_DOCUMENT for each of these (PARITY.md §5).
        for input: [UInt8] in [
            [], Array("  \n\t\r\n ".utf8), Array("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n".utf8), Array("<!-- c -->\n".utf8),
            Array("<!DOCTYPE FictionBook>\n".utf8), Array("<?pi x?>".utf8), [0, 0, 0], [0xEF, 0xBB, 0xBF] + Array("\n  \n".utf8),
        ] {
            #expect(try events(input).isEmpty, "\(input)")
        }
        // ...but not text, nor a lone BOM (three bytes: KXmlParser reads them as the chars "ï»¿"), nor an open comment.
        expectLibxml2Error("hello", "Document is empty")
        #expect(throws: XmlPullParserException.self) { try events([0xEF, 0xBB, 0xBF]) }
        expectLibxml2Error("<!-- c", "Comment not terminated")
    }

    // ── Entities and hostile input ──

    @Test("an undefined entity fails; a declared entity is refused before it is expanded")
    func entities() throws {
        expectLibxml2Error("<FictionBook><p>a&nbsp;b</p></FictionBook>", "Entity 'nbsp' not defined")
        expectLibxml2Error("<?xml version=\"1.0\"?>\n<!DOCTYPE FictionBook [ ]>\n<FictionBook><p>a&nbsp;b</p></FictionBook>", "Entity 'nbsp' not defined")
        expectOwnError("<?xml version=\"1.0\"?>\n<!DOCTYPE FictionBook [<!ENTITY e \"EXP<b>in</b>\">]>\n<FictionBook><p>a&e;z</p></FictionBook>",
                       "unsupported entity declaration")
        expectOwnError("<?xml version=\"1.0\"?>\n<!DOCTYPE x [<!ENTITY ext SYSTEM \"file:///etc/hosts\">]>\n<FictionBook><p>a&ext;b</p></FictionBook>",
                       "unsupported entity declaration")
        expectOwnError("<?xml version=\"1.0\"?>\n<!DOCTYPE x [ <!ENTITY % pe SYSTEM \"file:///etc/hosts\"> %pe; ]>\n<FictionBook><p>a</p></FictionBook>",
                       "unsupported entity declaration")
    }

    @Test("a declaration is found past a comment, a PI or a quoted string holding <x, and inside the subset")
    func entityDeclarationAfterMarkup() throws {
        // KXmlParser: "unresolved: &ext;" for each; XMLParser alone opens them with "a&ext;b" read as "a".
        let ext = "<!ENTITY ext SYSTEM \"file:///etc/hosts\">"
        for prolog in [
            "<!-- <x -->\n<!DOCTYPE x [\(ext)]>",
            "<?pi <x ?>\n<!DOCTYPE x [\(ext)]>",
            "<!DOCTYPE x [ <!-- <y --> \(ext) ]>",
            "<!DOCTYPE x [ <?pi <y ?> \(ext) ]>",
        ] {
            expectOwnError("<?xml version=\"1.0\"?>\n\(prolog)\n<FictionBook><p>a&ext;b</p></FictionBook>", "unsupported entity declaration")
        }
        // In UTF-16 (bytes passed on to libxml2) the scan follows code units.
        var utf16: [UInt8] = [0xFF, 0xFE]
        for unit in "<?xml version=\"1.0\" encoding=\"utf-16\"?><!-- <x --><!DOCTYPE x [\(ext)]><FictionBook><p>a&ext;b</p></FictionBook>".utf16 {
            utf16 += [UInt8(unit & 0xFF), UInt8(unit >> 8)]
        }
        #expect(throws: XmlPullParserException(message: "unsupported entity declaration")) { try events(utf16) }
        // A comment, PI or literal that only mentions it is not a declaration: KXmlParser opens these.
        expectEvents(try events("<?xml version=\"1.0\"?>\n<!-- see <!ENTITY x \"y\"> -->\n<FictionBook><p>a</p></FictionBook>"),
                     ["S FictionBook", "S p", "T a", "E p", "E FictionBook"])
        expectEvents(try events("<?xml version=\"1.0\"?>\n<?pi <!ENTITY x \"y\"> ?>\n<FictionBook><p>a</p></FictionBook>"),
                     ["S FictionBook", "S p", "T a", "E p", "E FictionBook"])
        expectEvents(try events("<!DOCTYPE FictionBook SYSTEM \"<!ENTITY\">\n<FictionBook><p>a</p></FictionBook>"),
                     ["S FictionBook", "S p", "T a", "E p", "E FictionBook"])
    }

    @Test("a DOCTYPE naming an external DTD turns an undeclared entity into nothing, as on Android")
    func externalDtdUndeclaredEntity() throws {
        // KXmlParser: "abc" and href "#ab" (follow-up probe); the DTD is read on neither side.
        expectEvents(try events("<?xml version=\"1.0\"?>\n<!DOCTYPE FictionBook SYSTEM \"fb2.dtd\">\n<FictionBook><p>a&nbsp;b&mdash;c</p></FictionBook>"),
                     ["S FictionBook", "S p", "T abc", "E p", "E FictionBook"])
        expectEvents(try events("<?xml version=\"1.0\"?>\n<!DOCTYPE FictionBook PUBLIC \"-//x//y\" \"fb2.dtd\">\n<FictionBook><image l:href=\"#a&nbsp;b\"/></FictionBook>"),
                     ["S FictionBook", "S image l:href=#ab", "E image", "E FictionBook"])
    }

    // ── Raw C0 control chars ──

    @Test("raw C0 chars are kept in text, attribute values, CDATA and a binary, as KXmlParser keeps them")
    func rawControlCharsKept() throws {
        let h = Array("<?xml version=\"1.0\" encoding=\"utf-8\"?>".utf8)
        // KXmlParser (follow-up probe) for each input.
        expectEvents(try events(h + Array("<FictionBook><p>a\u{0C}b\u{01}c\u{1F}d\u{0B}e</p></FictionBook>".utf8)),
                     ["S FictionBook", "S p", "T a\u{0C}b\u{01}c\u{1F}d\u{0B}e", "E p", "E FictionBook"])
        expectEvents(try events(h + Array("<FictionBook><p>a".utf8) + [0] + Array("b</p></FictionBook>".utf8)),
                     ["S FictionBook", "S p", "T a\u{0}b", "E p", "E FictionBook"])
        expectEvents(try events(h + Array("<FictionBook><image l:href=\"#a\u{01}b\" id=\"x".utf8) + [0] + Array("y\"/></FictionBook>".utf8)),
                     ["S FictionBook", "S image id=x\u{0}y l:href=#a\u{01}b", "E image", "E FictionBook"])
        expectEvents(try events(h + Array("<FictionBook><p><![CDATA[a\u{02}b]]></p></FictionBook>".utf8)),
                     ["S FictionBook", "S p", "T a\u{02}b", "E p", "E FictionBook"])
        expectEvents(try events(h + Array("<FictionBook><binary id=\"a\">QU\u{01}JD</binary></FictionBook>".utf8)),
                     ["S FictionBook", "S binary id=a", "T QU\u{01}JD", "E binary", "E FictionBook"])
        // In a comment it goes with the comment; inside a tag it is a space (`<p\u{1}>` is `<p>`).
        expectEvents(try events(h + Array("<FictionBook><p>a<!-- x\u{01}y -->b</p></FictionBook>".utf8)),
                     ["S FictionBook", "S p", "T ab", "E p", "E FictionBook"])
        expectEvents(try events(h + Array("<FictionBook><p\u{01}>a</p\u{01}><p a=\"1\"\u{01}b=\"2\">c</p></FictionBook>".utf8)),
                     ["S FictionBook", "S p", "T a", "E p", "S p a=1 b=2", "T c", "E p", "E FictionBook"])
        // A truncated book padded with NULs inside the root: they are text.
        expectEvents(try events(h + Array("<FictionBook><p>a".utf8) + [0, 0, 0, 0, 0]),
                     ["S FictionBook", "S p", "T a\u{0}\u{0}\u{0}\u{0}\u{0}"])
    }

    @Test("C0 chars outside the root element are ignored: NUL padding after the book, junk before it")
    func rawControlCharsOutsideTheRootIgnored() throws {
        let h = Array("<?xml version=\"1.0\" encoding=\"utf-8\"?>".utf8)
        let book = Array("<FictionBook><p>a</p></FictionBook>".utf8)
        let expected = ["S FictionBook", "S p", "T a", "E p", "E FictionBook"]
        expectEvents(try events(h + book + [UInt8](repeating: 0, count: 100_000)), expected)
        expectEvents(try events(h + book + Array("\n".utf8) + [0] + Array("\n".utf8) + [0, 0]), expected)
        expectEvents(try events(h + book + [1, 2]), expected)
        expectEvents(try events([0, 0] + book), expected)
        expectEvents(try events(h + Array("\n".utf8) + [1] + book), expected)
        // A self-closing element does not open a level: the padding after the root is still outside it.
        expectEvents(try events(Array("<FictionBook><p>a</p><empty-line/></FictionBook>".utf8) + [0, 0, 0]),
                     ["S FictionBook", "S p", "T a", "E p", "S empty-line", "E empty-line", "E FictionBook"])
    }

    @Test("the C0 substitute is reversible: a book holding U+10FFFD and U+10FF01 gets them back exactly")
    func substituteIsReversible() throws {
        let h = Array("<?xml version=\"1.0\" encoding=\"utf-8\"?>".utf8)
        // KXmlParser: "a\u{10FFFD}b\u{10FF01}c\u{1}d" (follow-up probe).
        let tricky = "a\u{10FFFD}b\u{10FF01}c\u{01}d\u{10FFFD}\u{10FFFD}\u{10FF00}\u{10FFFD}"
        expectEvents(try events(h + Array("<FictionBook><p>\(tricky)</p><image l:href=\"#\(tricky)\"/><p><![CDATA[\(tricky)]]></p></FictionBook>".utf8)),
                     ["S FictionBook", "S p", "T \(tricky)", "E p", "S image l:href=#\(tricky)", "E image", "S p", "T \(tricky)", "E p", "E FictionBook"])
    }

    @Test("the text bound counts the unescaped text: a node of C0 chars at the bound is one event")
    func boundCountsUnescapedText() throws {
        // 50 000 NULs = 50 000 units = 100 000 bytes: at the bound, though libxml2 saw 200 000 units.
        let atBound = try events(Array("<FictionBook><p>".utf8) + [UInt8](repeating: 0, count: 50_000) + Array("</p></FictionBook>".utf8),
                                 maxTextBytes: 100_000)
        #expect(atBound.count == 5)
        #expect(throws: BookTooLargeException(message: "Book is too large to open safely.")) {
            try events(Array("<FictionBook><p>".utf8) + [UInt8](repeating: 0, count: 50_001) + Array("</p></FictionBook>".utf8), maxTextBytes: 100_000)
        }
    }

    // ── Reading in chunks ──

    /// The first read boundary is at byte 4 + 65 536 = 65 540: the sniff reads 4 bytes, then 64 KB
    /// chunks. The sample (17 bytes: П 2, р 2, 😀 4, 𠀋 4, e 1, U+0301 2, ж 2) starts at byte
    /// 16 + filler; with filler = 65 530 - shift the boundary falls `shift - 6` bytes into it, so
    /// shifts 0..<30 put it before, at every one of its 17 byte positions, and after it.
    @Test("multi-byte text crossing the first read boundary arrives whole, the boundary at every byte of it")
    func multiByteAcrossReads() throws {
        let special = "Пр😀𠀋e\u{301}ж"
        #expect(special.utf8.count == 17)
        for shift in 0..<30 {
            let filler = String(repeating: "x", count: 65_530 - shift)
            let text = filler + special + filler
            let all = try events("<FictionBook><p>" + text + "</p></FictionBook>")
            expectEvents(all, ["S FictionBook", "S p", "T " + text, "E p", "E FictionBook"])
        }
    }

    // ── Character references and DOCTYPE defaults against the substitute (round 2) ──

    @Test("a character reference to U+10FFFD is the char, never the start of a substitute")
    func referenceToEscIsTheChar() throws {
        let esc = "\u{10FFFD}"
        // KXmlParser (round-2 probe): every reference resolved to its own char.
        expectEvents(try events("<FictionBook><p>a&#x10FFFD;&#x10FF01;b&#1114109;&#x10fffd;&#x00010FFFD;&#0001114109;c</p>" +
                                "<image l:href=\"#&#x10FFFD;&#x10FF0C;\" id=\"&#x10FFFD;\"/></FictionBook>"),
                     ["S FictionBook", "S p", "T a\(esc)\u{10FF01}b\(esc)\(esc)\(esc)\(esc)c", "E p",
                      "S image id=\(esc) l:href=#\(esc)\u{10FF0C}", "E image", "E FictionBook"])
        expectEvents(try events("<FictionBook><p>a&#x10FFFD;&#x10FFFD;b</p></FictionBook>"),
                     ["S FictionBook", "S p", "T a\(esc)\(esc)b", "E p", "E FictionBook"])
        expectEvents(try events("<FictionBook><p>a&#x10FFFD;\u{10FF0C}b</p></FictionBook>"),
                     ["S FictionBook", "S p", "T a\(esc)\u{10FF0C}b", "E p", "E FictionBook"])
        // Other references are handed on as written (leading zeros too) and resolved by libxml2.
        expectEvents(try events("<FictionBook><p>&#x0041;&#00066;&#x10FFFC;&amp;&#x1F600;</p></FictionBook>"),
                     ["S FictionBook", "S p", "T AB\u{10FFFC}&😀", "E p", "E FictionBook"])
        // A reference cut off by the end of the input is handed on, so libxml2 rejects it as KXmlParser does.
        expectLibxml2Error("<FictionBook><p>a&#x41", "CharRef: invalid hexadecimal value")
    }

    @Test("a reference to U+10FFFD split by a read boundary is recognised, at every split")
    func referenceToEscAcrossReads() throws {
        let ref = "&#x10FFFD;" // 10 bytes, starting at byte 16 + filler
        for shift in 0..<14 {
            let filler = String(repeating: "x", count: 65_530 - shift)
            let all = try events("<FictionBook><p>" + filler + ref + "\u{10FF01}" + filler + "</p></FictionBook>")
            expectEvents(all, ["S FictionBook", "S p", "T " + filler + "\u{10FFFD}\u{10FF01}" + filler, "E p", "E FictionBook"])
        }
    }

    @Test("an ATTLIST default keeps ESC, U+10FF01, a raw C0 char and references exactly")
    func attlistDefaults() throws {
        let esc = "\u{10FFFD}"
        // KXmlParser applies the defaults (round-2 probe) with their chars as written.
        expectEvents(try events("<?xml version=\"1.0\"?>\n<!DOCTYPE x [<!ATTLIST image l:href CDATA \"x\(esc)\(esc)y\(esc)\u{10FF01}z\">]>\n<x><image/></x>"),
                     ["S x", "S image l:href=x\(esc)\(esc)y\(esc)\u{10FF01}z", "E image", "E x"])
        expectEvents(try events(Array("<?xml version=\"1.0\"?>\n<!DOCTYPE x [<!ATTLIST image l:href CDATA \"#a".utf8) + [1] + Array("b\">]>\n<x><image/></x>".utf8)),
                     ["S x", "S image l:href=#a\u{01}b", "E image", "E x"])
        expectEvents(try events("<?xml version=\"1.0\"?>\n<!DOCTYPE x [<!ATTLIST image l:href CDATA \"x&#x10FFFD;&#x10FF01;y\">]>\n<x><image/></x>"),
                     ["S x", "S image l:href=x\(esc)\u{10FF01}y", "E image", "E x"])
    }

    // ── C0 chars before the XML declaration (round 2) ──

    @Test("an XML declaration after ignored C0 chars is \"Unexpected token\", as KXmlParser says")
    func declarationAfterIgnoredChars() throws {
        let decl = Array("<?xml version=\"1.0\" encoding=\"utf-8\"?><FictionBook><p>a</p></FictionBook>".utf8)
        #expect(throws: XmlPullParserException(message: "Unexpected token")) { try events([0, 0] + decl) }
        #expect(throws: XmlPullParserException(message: "Unexpected token")) { try events([1] + decl) }
        // Another PI there is fine (KXmlParser opens it), and so is the root right after the C0 chars.
        expectEvents(try events([0] + Array("<?xml-stylesheet href=\"a\"?><FictionBook><p>a</p></FictionBook>".utf8)),
                     ["S FictionBook", "S p", "T a", "E p", "E FictionBook"])
        expectEvents(try events([0, 0] + Array("<FictionBook><p>a</p></FictionBook>".utf8)), ["S FictionBook", "S p", "T a", "E p", "E FictionBook"])
    }

    // ── windows-1251 and the other single-byte charsets (round 2) ──

    private func cp1251(_ prefix: String, _ body: [UInt8], _ suffix: String = "</p></FictionBook>", encoding: String = "windows-1251") -> [UInt8] {
        Array("<?xml version=\"1.0\" encoding=\"\(encoding)\"?><FictionBook><p>\(prefix)".utf8) + body + Array(suffix.utf8)
    }

    @Test("windows-1251 is decoded with Java's table: 0x98 is U+FFFD, a raw form feed is kept, NUL padding ignored")
    func windows1251AsJava() throws {
        // KXmlParser: T "П�\u000C!" and END_DOCUMENT despite the 4 NULs (round-2 probe).
        expectEvents(try events(cp1251("", [0xCF, 0x98, 0x0C, 0x21]) + [0, 0, 0, 0]),
                     ["S FictionBook", "S p", "T \u{41F}\u{FFFD}\u{0C}!", "E p", "E FictionBook"])
        // Java's spellings of the name, any case (round-2 probe and jshell), but cp5347, which a
        // device refuses (charset probes of 2026-12-08): the device's rule, not the JDK's.
        for name in ["windows-1251", "Windows-1251", "WINDOWS-1251", "cp1251", "CP1251", "Cp1251", "ansi-1251"] {
            expectEvents(try events(cp1251("", [0xCF], encoding: name)), ["S FictionBook", "S p", "T \u{41F}", "E p", "E FictionBook"])
        }
        #expect(throws: XmlPullParserException(message: "Invalid stream or encoding: java.io.UnsupportedEncodingException: cp5347")) {
            try events(cp1251("", [0xCF], encoding: "cp5347"))
        }
    }

    /// "Привет", 0x98 (U+FFFD in Java's table, U+0098 in iconv's) and a raw form feed, in windows-1251.
    private let privet: [UInt8] = [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, 0x98, 0x0C]

    /// What an Android device reads as windows-1251: the four charset probes of 2026-12-08
    /// (`Charset.forName` and a KXmlParser parse on Android emulators -- the first on API 26, 30, 33,
    /// 35 and 37, the others on API 26 and 37 -- identical on every level). The rule: the name's ASCII
    /// letters and digits, lower-cased, leading zeros of a digit run dropped, is an alias of
    /// windows-1251; or it is one after at most two literal lower-case "x-" prefixes are taken off.
    @Test("every name the probes saw a device read as windows-1251 is decoded with Java's table")
    func androidWindows1251Spellings() throws {
        let expected = ["S FictionBook", "S p", "T \u{41F}\u{440}\u{438}\u{432}\u{435}\u{442}\u{FFFD}\u{0C}", "E p", "E FictionBook"]
        expectEvents(try events(cp1251("", privet)), expected)
        let firstProbe = [
            "windows-1251", "WINDOWS-1251", "cp1251", "windows1251", "cp-1251", "CP_1251", "x-cp1251",
            "x-windows-1251", "ansi-1251", "x-ansi-1251", "ibm-5347", "ibm-5347_P100-1998",
        ]
        // Second and third probes: no Java name check (a space, a leading dash, a non-ASCII letter),
        // leading zeros dropped, the "x-" prefix repeated.
        let laterProbes = [
            "cp01251", "cp001251", "windows-01251", "ibm-05347", "cp.1251", "cp:1251", "cp+1251", "cp 1251",
            "-cp1251", "windows-1251 ", "windows-1251_", "cp1251.", "cp1251\u{E9}", "c-p-1-2-5-1", "cp12-51",
            "ansi1251", "IBM5347", "Windows_1251", "ibm5347p1001998", "IBM-5347_p100-1998", "x-CP1251",
            "x-ibm-5347", "x-cp01251", "x--cp1251", "x-windows1251", "x-ANSI_1251", "x-x-cp1251",
        ]
        // Fourth probe: two "x-" prefixes.
        let fourthProbe = ["x-x-cp1251", "x-x-windows-1251", "x-x-CP_1251", "x-x-ibm-05347"]
        for name in firstProbe + laterProbes + fourthProbe {
            expectEvents(try events(cp1251("", privet, encoding: name)), expected)
        }
    }

    /// What a device refuses (same probes): KXmlParser's InputStreamReader throws and the book does
    /// not open, though libxml2 alone may read some of these. `cp5347` is among them, though the JDK
    /// (and so the Robolectric golden run) reads it.
    @Test("every name the probes saw a device refuse fails as on the device, cp5347 included")
    func refusedWindows1251Spellings() throws {
        let firstProbe = ["ms-cp1251", "mscyrl", "cp5347", "win-1251", "win1251", "1251"]
        let laterProbes = [
            "X-cp1251", "X-CP1251", "X-CP_1251", "X-WINDOWS-1251", "x_cp1251", "xcp1251", "x.cp:1251",
            "CP5347", "cp-5347", "x-cp5347", "cp1251_P100", "0cp1251", "cp1251-0", "cp12510", "cp0", "x-",
        ]
        // Fourth probe: a third "x-" prefix, an upper-case one, nothing after the prefixes.
        let fourthProbe = ["x-x-x-cp1251", "x-x-x-x-x-x-cp1251", "x-x-cp5347", "x-X-cp1251", "x-x-", "x-win1251"]
        // Other spellings of refused names, and one on the refused list before the probes.
        let others = ["MS-CYRL", "MS_CP1251", "WIN_1251", "CP-5347", "X-ANSI-1251"]
        for name in firstProbe + laterProbes + fourthProbe + others {
            #expect(throws: XmlPullParserException(message: "Invalid stream or encoding: java.io.UnsupportedEncodingException: \(name)")) {
                try events(cp1251("", privet, encoding: name))
            }
        }
    }

    /// Not probed: a hostile chain of "x-" prefixes fails at once with the device's message (a device
    /// takes off at most two -- fourth probe), and past the declaration's 8,192 chars as KXmlParser does.
    @Test("a declaration of thousands of x- prefixes fails quickly with a thrown error")
    func longChainOfXPrefixes() throws {
        let inCap = String(repeating: "x-", count: 4_000) + "cp1251"
        #expect(throws: XmlPullParserException(message: "Invalid stream or encoding: java.io.UnsupportedEncodingException: \(inCap)")) {
            try events(cp1251("", privet, encoding: inCap))
        }
        let pastCap = String(repeating: "x-", count: 4_100) + "cp1251"
        #expect(throws: XmlPullParserException(message: "Invalid stream or encoding: java.lang.ArrayIndexOutOfBoundsException")) {
            try events(cp1251("", privet, encoding: pastCap))
        }
    }

    /// Real charsets whose names start with "x-" are not spellings of windows-1251: they go to
    /// libxml2, whatever it then makes of them -- never the device's refusal made here.
    @Test("x-mac-cyrillic and x-sjis are left to libxml2, not refused as spellings of windows-1251")
    func otherXCharsetsGoToLibxml2() {
        for name in ["x-mac-cyrillic", "x-sjis", "x-x-mac-cyrillic"] {
            do {
                _ = try events(cp1251("", [0x41], encoding: name))
            } catch let error as XmlPullParserException {
                #expect(!error.message.hasPrefix("Invalid stream or encoding:"), "\(name): \(error.message)")
            } catch {
                Issue.record("\(name): \(error)")
            }
        }
    }

    @Test("a windows-1251 book longer than one read arrives whole, compared by scalars")
    func windows1251LongBook() throws {
        let bytes = (0..<300_000).map { i -> UInt8 in [0xC0, 0xFF, 0xA8, 0xB8, 0xB9, 0x20, 0x96, 0x97][i % 8] }
        let expected = String(String.UnicodeScalarView(bytes.map { javaWindows1251[Int($0)] }))
        expectEvents(try events(cp1251("", bytes)), ["S FictionBook", "S p", "T " + expected, "E p", "E FictionBook"])
    }

    @Test("koi8-r and iso-8859-5: NUL padding after the root is ignored; a raw C0 char inside still fails")
    func otherSingleByteCharsets() throws {
        // KXmlParser: T "П" and END_DOCUMENT (round-2 probe, koi8-r).
        expectEvents(try events(cp1251("", [0xF0], encoding: "koi8-r") + [0, 0]), ["S FictionBook", "S p", "T \u{41F}", "E p", "E FictionBook"])
        expectEvents(try events(cp1251("", [0xBF], encoding: "iso-8859-5") + [0, 0, 0]), ["S FictionBook", "S p", "T \u{41F}", "E p", "E FictionBook"])
        // Kept by KXmlParser, rejected by libxml2: the accepted difference for these charsets.
        expectLibxml2Error(String(decoding: cp1251("a", [0x0C], encoding: "koi8-r"), as: UTF8.self), "PCDATA invalid Char value 12")
    }

    @Test("an entity expansion bomb fails before anything is expanded")
    func billionLaughs() throws {
        var xml = "<?xml version=\"1.0\"?>\n<!DOCTYPE lolz [\n<!ENTITY lol \"lol\">\n"
        var prev = "lol"
        for i in 1...9 {
            xml += "<!ENTITY lol\(i) \"\(String(repeating: "&\(prev);", count: 10))\">\n"
            prev = "lol\(i)"
        }
        xml += "]>\n<FictionBook><p>&lol9;</p></FictionBook>"
        var seen: [String] = []
        #expect(throws: XmlPullParserException(message: "unsupported entity declaration")) {
            seen = try events(xml)
        }
        #expect(seen.isEmpty)
    }

    @Test("a text node over the bound throws BookTooLargeException before it is complete")
    func hugeTextNode() throws {
        #expect(throws: BookTooLargeException(message: "Book is too large to open safely.")) {
            try events("<FictionBook><p>" + String(repeating: "x", count: 200_000) + "</p></FictionBook>", maxTextBytes: 100_000)
        }
        // At the bound (50 000 units = 100 000 bytes) it is one event.
        let atBound = try events("<FictionBook><p>" + String(repeating: "x", count: 50_000) + "</p></FictionBook>", maxTextBytes: 100_000)
        #expect(atBound.count == 5)
    }

    @Test("deep nesting is parsed up to the depth cap, one more is an error")
    func deepNesting() throws {
        // FictionBook + 4 095 sections: 4 096 open elements, KXML_MAX_DEPTH.
        let depth = KXML_MAX_DEPTH - 1
        func xml(_ depth: Int) -> String {
            "<FictionBook>" + String(repeating: "<section>", count: depth) + "x" + String(repeating: "</section>", count: depth) + "</FictionBook>"
        }
        let all = try events(xml(depth))
        #expect(all.count == 2 * depth + 3)
        #expect(throws: IllegalStateException(message: "FB2 elements are nested more than 4096 deep.")) { try events(xml(depth + 1)) }
    }

    @Test("a tag with more than 1 024 attributes is an error before libxml2 reads it (its time is quadratic in them)")
    func attributeCap() throws {
        func xml(_ n: Int) -> String {
            "<FictionBook><p " + (0..<n).map { "a\($0)=\"v\"" }.joined(separator: " ") + ">x</p></FictionBook>"
        }
        let all = try events(xml(KXML_MAX_ATTRIBUTES))
        // "S p a0=v a1=v …": the name and every attribute.
        #expect(all[1].split(separator: " ").count == 2 + KXML_MAX_ATTRIBUTES)
        #expect(throws: XmlPullParserException(message: "more than 1024 attributes in one tag")) { try events(xml(KXML_MAX_ATTRIBUTES + 1)) }
        // The reviewer's 200 000 (13.4 s before) fail at once.
        #expect(throws: XmlPullParserException(message: "more than 1024 attributes in one tag")) { try events(xml(200_000)) }
    }

    @Test("what onEvent throws stops the parse and is rethrown")
    func onEventErrorIsRethrown() throws {
        struct Stop: Error {}
        var count = 0
        #expect(throws: Stop.self) {
            try readKXmlEvents(InputStream(data: Data("<a><b/><c/><d/></a>".utf8)), maxTextBytes: 1 << 40) { _ in
                count += 1
                if count == 2 { throw Stop() }
            }
        }
        #expect(count == 2)
    }
}
