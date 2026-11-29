import Foundation
import Testing
@testable import MirrolitCore

/// `readKXmlEvents` against KXmlParser. Every expected event list is what
/// `com.android.org.kxml2.io.KXmlParser` (Robolectric android-all 14 -- the parser Android's
/// `XmlPullParserFactory` returns, on a device and in the golden run) produced for the same bytes on
/// JDK 17, namespace processing off, read with `next()` as `Fb2Parser.kt` does (task-5 report,
/// "XMLParser vs KXmlParser"). Events print as `S name [attr=value …]`, `T text`, `E name`.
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

    @Test("an unknown encoding, a declaration over 8192 chars or an unquoted encoding fails")
    func badDeclarations() throws {
        #expect(throws: (any Error).self) { try events("<?xml version=\"1.0\" encoding=\"x-bogus\"?>\n<FictionBook><p>hi</p></FictionBook>") }
        #expect(throws: (any Error).self) { try events("<?xml version=\"1.0\"" + String(repeating: " ", count: 9000) + "?><FictionBook><p>x</p></FictionBook>") }
        #expect(throws: (any Error).self) { try events("<?xml version='1.0' encoding=windows-1251?><FictionBook/>") }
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

    @Test("a < among the last three chars is \"Dangling <\"; input that stops inside markup fails")
    func truncatedInsideMarkupFails() throws {
        for xml in [
            "<FictionBook><body><section><p>one</p></section><p>",  // "<p>" at the end
            "<FictionBook><a>",
            "<FictionBook><a></a><a>",
            "<FictionBook><body><section><p>one</p></section><",
            "<FictionBook><body><section><p>one</p></section></bo",
            "<FictionBook><body><section><p>one &am",
            "<FictionBook><p a=\"x",
            "<FictionBook><!-- c",
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<FictionBook xmlns=\"http://www.gribuser.ru/xml/fictionbook/2.0\">\n<description>\n<t\n",
        ] {
            #expect(throws: (any Error).self, "\(xml)") { try events(xml) }
        }
        #expect(throws: XmlPullParserException(message: "Dangling <")) { try events("<FictionBook><a>") }
    }

    @Test("malformed XML in the middle, or anything after the root element, fails")
    func malformedFails() throws {
        for xml in [
            "<FictionBook><p>one</p><p>two</q><p>three</p></FictionBook>",
            "<FictionBook><p>one</p></FictionBook>\ntrail<x/>",
            "<FictionBook><p a=\"x<y\">t</p></FictionBook>",
            "<FictionBook><p>a & b</p></FictionBook>",
            "<FictionBook><p>a > b ]]> c</p></FictionBook>",
            "\n<?xml version=\"1.0\"?><FictionBook/>",
            "hello world",
        ] {
            #expect(throws: (any Error).self, "\(xml)") { try events(xml) }
        }
    }

    // ── Entities and hostile input ──

    @Test("an undefined entity fails; a declared entity is refused before it is expanded")
    func entities() throws {
        #expect(throws: (any Error).self) { try events("<FictionBook><p>a&nbsp;b</p></FictionBook>") }
        #expect(throws: (any Error).self) { try events("<?xml version=\"1.0\"?>\n<!DOCTYPE FictionBook [<!ENTITY e \"EXP<b>in</b>\">]>\n<FictionBook><p>a&e;z</p></FictionBook>") }
        #expect(throws: (any Error).self) { try events("<?xml version=\"1.0\"?>\n<!DOCTYPE x [<!ENTITY ext SYSTEM \"file:///etc/hosts\">]>\n<FictionBook><p>a&ext;b</p></FictionBook>") }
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
        #expect(throws: XmlPullParserException(message: "unsupported entity declaration: lol")) {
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

    @Test("deep nesting is parsed")
    func deepNesting() throws {
        let depth = 20_000
        let xml = "<FictionBook>" + String(repeating: "<section>", count: depth) + "x" + String(repeating: "</section>", count: depth) + "</FictionBook>"
        let all = try events(xml)
        #expect(all.count == 2 * depth + 3)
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
