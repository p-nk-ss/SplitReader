import Foundation
import SwiftSoup
import Testing
@testable import MirrolitCore

/// `JsoupCompat` and `javaDecodeUTF8` against Jsoup 1.17.2 / JDK 17. Every expected value is what
/// jshell printed (`Jsoup.parse(stream, "UTF-8", "").body().wholeText()` for whole documents, the
/// JDK's CharsetDecoder with REPLACE for byte sequences; see the task-3 report).
@Suite struct JsoupCompatTests {

    private func bytes(_ hex: String) -> Data {
        Data(hex.split(separator: " ").map { UInt8($0, radix: 16)! })
    }

    private func bodyText(_ hex: String) throws -> String {
        let doc = try JsoupCompat.parse(JsoupCompat.decode(bytes(hex)))
        return try #require(JsoupCompat.body(doc)).getChildNodes().compactMap { ($0 as? TextNode)?.getWholeText() }.joined()
    }

    // ── decode: byte-order marks ──

    @Test func aUTF8BOMIsDroppedWhenThereAreAtLeastFourBytes() throws {
        #expect(scalarsEqual(try bodyText("EF BB BF 61 62"), "ab"))
        #expect(scalarsEqual(try bodyText("EF BB BF 61"), "a"))
    }

    @Test func aUTF8BOMAloneIsKeptAsU_FEFF() throws {
        // detectCharsetFromBom reads 4 bytes or nothing.
        #expect(scalarsEqual(JsoupCompat.decode(bytes("EF BB BF")), "\u{FEFF}"))
    }

    @Test func aBrokenUTF8BOMIsOneReplacementCharacter() {
        #expect(scalarsEqual(JsoupCompat.decode(bytes("EF BB 61 62")), "\u{FFFD}ab"))
    }

    @Test func utf16BOMsPickTheByteOrder() {
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE 61 00 62 00")), "ab"))
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FE FF 00 61 00 62")), "ab"))
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE 3D D8 00 DE")), "😀"))
    }

    @Test func utf16MalformedUnitsFollowTheJDK() {
        // A high surrogate not followed by a low one takes the next unit with it; a lone low one is
        // replaced alone; a later U+FFFE is kept; a cut-off unit or pair at the end is one U+FFFD.
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE 3D D8 61 00")), "\u{FFFD}"))
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE 00 DC 61 00")), "\u{FFFD}a"))
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE FE FF 61 00")), "\u{FFFE}a"))
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE 61 00 62")), "a\u{FFFD}"))
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE 3D D8")), "\u{FFFD}"))
    }

    @Test func utf32BOMsPickTheByteOrder() {
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE 00 00 61 00 00 00")), "a"))
        #expect(scalarsEqual(JsoupCompat.decode(bytes("00 00 FE FF 00 00 00 61 00 01 F6 00")), "a😀"))
    }

    @Test func utf32MalformedValuesFollowTheJDK() {
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE 00 00 00 00 11 00 61 00 00 00")), "\u{FFFD}a"))
        #expect(scalarsEqual(JsoupCompat.decode(bytes("FF FE 00 00 61 00 00 00 62")), "a\u{FFFD}"))
    }

    // ── javaDecodeUTF8 ──

    @Test func utf8MalformedSequencesAreReplacedAsTheJDKDoes() {
        let vector = "ED A0 80 7C E0 80 80 7C F0 80 80 80 7C F4 90 80 80 7C C0 AF 7C F8 88 80 80 80 7C 80 7C F0 9F 98 7C E2 82 E2 82 AC 7C C3 7C 65 6E 64"
        let r = "\u{FFFD}"
        let expected = [r, r + r + r, r + r + r + r, r + r + r + r, r + r, r + r + r + r + r, r, r, r + "€", r, "end"].joined(separator: "|")
        #expect(scalarsEqual(javaDecodeUTF8(bytes(vector)), expected))
    }

    @Test func utf8SequencesCutShortOrInterruptedFollowTheJDK() {
        let cases: [(String, String)] = [
            ("E2 82", "\u{FFFD}"), ("F0 9F 98", "\u{FFFD}"), ("C3", "\u{FFFD}"),
            ("ED A0 41", "\u{FFFD}A"), ("E0 A0", "\u{FFFD}"), ("F0 90 41", "\u{FFFD}A"),
            ("E2 41", "\u{FFFD}A"), ("F0 41", "\u{FFFD}A"), ("F5 80 80 80", "\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}"),
            ("F4 8F BF BF", "\u{10FFFF}"), ("EF BF BF", "\u{FFFF}"), ("C2 80", "\u{0080}"),
        ]
        for (hex, expected) in cases {
            #expect(scalarsEqual(javaDecodeUTF8(bytes(hex)), expected), "\(hex)")
        }
    }

    // ── text(): Jsoup's tag table is per namespace ──

    private func firstText(_ html: String, _ query: String) throws -> String {
        let doc = try JsoupCompat.parse(html)
        return JsoupCompat.text(try #require(try doc.select(query).first()))
    }

    @Test func anHTMLTagNameInSVGIsAnUnknownTag() throws {
        // An SVG <title> does not preserve whitespace; an SVG <text> is inline, <title>/<desc> unknown.
        #expect(scalarsEqual(try firstText("<p>See <svg><title>\n  Figure 1\n</title><rect/></svg> here</p>", "p"), "See Figure 1 here"))
        #expect(scalarsEqual(try firstText("<p>a<svg><text>one</text><title>T</title><desc>D</desc></svg>b</p>", "p"), "a oneTD b"))
    }

    @Test func anSVGTagNameInHTMLIsAnUnknownTag() throws {
        #expect(scalarsEqual(try firstText("<div><div>blk</div><text>t</text></div>", "div"), "blkt"))
        #expect(scalarsEqual(try firstText("<div><div>blk</div><mi>t</mi></div>", "div"), "blkt"))
    }

    @Test func mathMLTagsKeepTheirOwnFlags() throws {
        #expect(scalarsEqual(try firstText("<p>a<math><mi>x</mi><mo>+</mo></math>b</p>", "p"), "a x+ b"))
        #expect(scalarsEqual(try firstText("<math><mtext><div>d</div>e</mtext></math>", "math"), "d e"))
    }

    // ── parse: <hr> inside an open <p> closes it, as in Jsoup ──

    /// The body's tree as `tag(children)` / `"text"`, for comparing shapes.
    private func shape(_ html: String) throws -> String {
        func render(_ n: Node) -> String {
            if let t = n as? TextNode { return "\"" + t.getWholeText() + "\"" }
            guard let e = n as? Element else { return "" }
            return e.tagName() + "(" + e.getChildNodes().map(render).filter { !$0.isEmpty }.joined(separator: ",") + ")"
        }
        return render(try #require(JsoupCompat.body(try JsoupCompat.parse(html))))
    }

    private func expectShape(_ html: String, _ expected: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let actual = try shape(html)
        #expect(scalarsEqual(actual, expected), "\(actual)", sourceLocation: sourceLocation)
    }

    @Test func anHrClosesTheOpenParagraph() throws {
        // Jsoup trees, printed by jshell for each shape.
        try expectShape("<p><hr/>Two words</p><p>x</p>", "body(p(),hr(),\"Two words\",p(),p(\"x\"))")
        try expectShape("<p>One <hr/> two</p>", "body(p(\"One \"),hr(),\" two\",p())")
        try expectShape("<p>a<hr>b<hr>c</p>", "body(p(\"a\"),hr(),\"b\",hr(),\"c\",p())")
        try expectShape("<p>a<hr>b", "body(p(\"a\"),hr(),\"b\")")
        try expectShape("<hr><p>x</p>", "body(hr(),p(\"x\"))")
    }

    @Test func anHrInsideInlineElementsReopensTheFormattingOnes() throws {
        try expectShape("<p>a<b>b<hr/>c</b>d</p>", "body(p(\"a\",b(\"b\")),hr(),b(\"c\"),\"d\",p())")
        try expectShape("<p>a<span><i>b<hr>c</i>d</span>e</p>", "body(p(\"a\",span(i(\"b\"))),hr(),i(\"c\"),\"d\",\"e\",p())")
        try expectShape("<li><p>a<hr>b</p>c</li>", "body(li(p(\"a\"),hr(),\"b\",p(),\"c\"))")
        // Nothing follows the hr inside the formatting element, so Jsoup never reopens it.
        try expectShape("<p>x<b>y<hr></b>z</p>", "body(p(\"x\",b(\"y\")),hr(),\"z\",p())")
    }

    @Test func anHrOutsideButtonScopeOfThePDoesNotCloseIt() throws {
        try expectShape("<p>c<button>d<hr>e</button>f</p>", "body(p(\"c\",button(\"d\",hr(),\"e\"),\"f\"))")
    }

    private func attribute(_ html: String, _ query: String, _ key: String) throws -> String {
        try #require(try JsoupCompat.parse(html).select(query).first()).attr(key)
    }

    @Test func aTextualHrInADoubleQuotedAttributeChangesNothing() throws {
        // Fix round 2: the old marker's quotes ended such a value. Jsoup trees from jshell.
        let one = "<p>One <img alt=\"<hr>\" src=\"a.png\"> two</p><p>Three</p>"
        try expectShape(one, "body(p(\"One \",img(),\" two\"),p(\"Three\"))")
        #expect(scalarsEqual(try attribute(one, "img", "alt"), "<hr>"))
        #expect(scalarsEqual(try attribute(one, "img", "src"), "a.png"))
        let title = "<p title=\"<hr/>\">x</p>"
        try expectShape(title, "body(p(\"x\"))")
        #expect(scalarsEqual(try attribute(title, "p", "title"), "<hr/>"))
        let href = "<p>a<a href=\"x?<hr>\">l</a>m</p>"
        try expectShape(href, "body(p(\"a\",a(\"l\"),\"m\"))")
        #expect(scalarsEqual(try attribute(href, "a", "href"), "x?<hr>"))
    }

    @Test func aTextualHrInARealHrsAttributeStillLetsItCloseTheParagraph() throws {
        let html = "<p>a<hr b=\"<hr>\">c</p>"
        try expectShape(html, "body(p(\"a\"),hr(),\"c\",p())")
        #expect(scalarsEqual(try attribute(html, "hr", "b"), "<hr>"))
    }

    /// Every context a textual `<hr` can sit in, next to a real `<hr>` in an open `<p>`: the real one
    /// closes the paragraph (as in Jsoup), the textual one is left exactly as the plain parse has it.
    @Test func everyTokeniserContextOfATextualHrIsLeftAlone() throws {
        let cases: [(html: String, query: String, key: String?, value: String)] = [
            ("<p>a<img alt=\"<hr>\" src=\"x.png\">b<hr>c</p>", "img", "alt", "<hr>"),          // double-quoted
            ("<p>a<img alt=\"1 > <hr> 2\" src=\"x.png\">b<hr>c</p>", "img", "alt", "1 > <hr> 2"), // `>` inside quotes
            ("<p>a<img alt='<hr/>' src='x.png'>b<hr>c</p>", "img", "alt", "<hr/>"),            // single-quoted
            ("<p>a<img alt=<hr/ src=x.png>b<hr>c</p>", "img", "alt", "<hr/"),                  // unquoted, then `/`
            ("<p>a<img alt=x<hr>b<hr>c</p>", "img", "alt", "x<hr"),                            // unquoted, then `>`
            ("<p>a</b x=\"<hr>\">b<hr>c</p>", "p", nil, "ab"),                                 // end-tag attribute
            ("<p>a<!-- <hr> -->b<hr>c</p>", "p", nil, "ab"),                                   // comment
            ("<p>a<!-- > <hr> -->b<hr>c</p>", "p", nil, "ab"),                                 // `>` in a comment
            ("<p>a<![CDATA[ > <hr> ]]>b<hr>c</p>", "p", nil, "a > <hr> b"),                    // `>` in CDATA
            ("<p>a<?x <hr> ?>b<hr>c</p>", "p", nil, "a ?>b"),                                  // bogus comment
            ("<p>a<![CDATA[<hr>]]>b<hr>c</p>", "p", nil, "a<hr>b"),                            // CDATA
            ("<p>a<script>\"<hr>\"</script>b<textarea><hr></textarea><hr>c</p>", "p", nil, "a b<hr>"), // raw text
            ("<p>a<style>x{}</style><title>t<hr></title>b<hr>c</p>", "p", nil, "a t<hr> b"),  // rawtext, RCDATA
            ("<p><script>\"</scriptx><hr>\"</script>b<hr>c</p>", "p", nil, "b"),             // not the end tag
        ]
        for c in cases {
            let doc = try JsoupCompat.parse(c.html)
            let p = try #require(try doc.select("p").first())
            if let key = c.key {
                #expect(scalarsEqual(try #require(try doc.select(c.query).first()).attr(key), c.value), "\(c.html)")
                #expect(scalarsEqual(JsoupCompat.text(p), "ab"), "\(c.html): \(JsoupCompat.text(p))")
            } else {
                #expect(scalarsEqual(JsoupCompat.text(p), c.value), "\(c.html): \(JsoupCompat.text(p))")
            }
            // The real <hr> left the paragraph, so "c" is not in it.
            #expect(!JsoupCompat.text(p).kotlinContains("c"), "\(c.html)")
        }
    }

    @Test func plainTextAfterAnUnclosedTagIsLeftAlone() throws {
        // The trailing `<img alt="<hr>` never ends, so it is no tag; the real <hr> still closes p.
        try expectShape("<p>a<hr>b<img alt=\"<hr>", "body(p(\"a\"),hr(),\"b\")")
        try expectShape("<p>a<hr>b<plaintext><hr>c", "body(p(\"a\"),hr(),\"b\",plaintext(\"<hr>c\"))")
    }

    @Test func whenTagsAndHrElementsCannotBePairedThePlainParseIsKept() throws {
        // A <hr> inside <select> is no element (in Jsoup and SwiftSoup), so the n-th tag is not the
        // n-th element: nothing is rewritten. (Jsoup would close the p here: the one shape left.)
        // And a script in the double-escaped state (`<!--<script>`), whose `</script>` the scan
        // takes for the end, so it counts the `<hr>` inside as a tag: the plain parse is kept.
        for html in ["<p>a<hr>b<select><hr></select>c</p>", "<p>a<script><!--<script></script><hr>--></script>b<hr>c</p>"] {
            let plain = try SwiftSoup.parseHTML(html)
            #expect(scalarsEqual(try JsoupCompat.parse(html).body()?.outerHtml() ?? "", try plain.body()?.outerHtml() ?? "-"), "\(html)")
        }
    }

    @Test func anHrThatIsNotATagLeavesNoMarker() throws {
        // A "<hr" inside a comment, a script, a textarea or an attribute is text, untouched.
        let doc = try JsoupCompat.parse("<p>a<!-- <hr> -->b<script>var s='<hr>';</script><textarea>q <hr> z</textarea><img alt='<hr x'><hr id='h'>c</p>")
        #expect(try !doc.outerHtml().kotlinContains("mirrolit"))
        try expectShape("<p>a<!-- <hr> -->b<script>var s='<hr>';</script><textarea>q <hr> z</textarea><img alt='<hr x'><hr id='h'>c</p>", "body(p(\"a\",\"b\",script(),textarea(\"q <hr> z\"),img()),hr(),\"c\",p())")
        #expect(try doc.select("hr").first().map { scalarsEqual(try $0.attr("id"), "h") } == true)
    }
}
