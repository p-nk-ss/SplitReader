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

    @Test func anHrThatIsNotATagLeavesNoMarker() throws {
        // A "<hr" inside a comment, a script, a textarea or an attribute is text, untouched.
        let doc = try JsoupCompat.parse("<p>a<!-- <hr> -->b<script>var s='<hr>';</script><textarea>q <hr> z</textarea><img alt='<hr x'><hr id='h'>c</p>")
        #expect(try !doc.outerHtml().kotlinContains("mirrolit"))
        try expectShape("<p>a<!-- <hr> -->b<script>var s='<hr>';</script><textarea>q <hr> z</textarea><img alt='<hr x'><hr id='h'>c</p>", "body(p(\"a\",\"b\",script(),textarea(\"q <hr> z\"),img()),hr(),\"c\",p())")
        #expect(try doc.select("hr").first().map { scalarsEqual(try $0.attr("id"), "h") } == true)
    }
}
