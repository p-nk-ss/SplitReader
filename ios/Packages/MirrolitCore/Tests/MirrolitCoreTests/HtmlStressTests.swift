import Foundation
import Testing
@testable import MirrolitCore
import SwiftSoup

/// Swift-only: hostile or damaged HTML ends in a result or a thrown error — never a crash, a hang
/// or unbounded memory (final review C1–C3, I1, I2). Inputs are the reviewer's; recursion sites are
/// driven at a depth of 100,000 ("returns or throws"), quadratic sites by the time ratio of two
/// sizes (never an absolute time), as `MobiChapterSplitterTests.noQuadraticScan`.
@Suite struct HtmlStressTests {

    private static let DEPTH = 100_000

    private func r(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }

    private func parse(_ html: String) throws -> HtmlChapterExtractor.Result { try HtmlChapterExtractor.parse(html) }

    private let tooLarge = BookTooLargeException(message: "Book is too large to open safely.")

    // ── C1: no recursion over the DOM ──

    // One document per site that walked the tree by recursion — Jsoup's namespace of an element
    // (once per ancestor, from every text() and from the hr repair), preText, the first text node
    // of startsWithRawWhitespace, SwiftSoup's recursive parents() (from looksLikeEpigraph), a list
    // item's copy — each nesting 100,000 elements. Each crashed the test process before.

    @Test("a drop cap merges into a paragraph whose first text is 100,000 spans deep (text, first text node)")
    func deepDropCap() throws {
        let result = try parse("<div><img alt=\"A\" src=\"a.png\"/></div><p>" + r("<span>", Self.DEPTH) + "lice was")
        #expect(result.mainParagraphs == ["Alice was"])
        #expect(result.imageRefs.isEmpty)
    }

    @Test("a paragraph 100,000 divs below an epigraph class is an epigraph (parents)")
    func deepEpigraph() throws {
        let result = try parse("<h1>t</h1><div class=\"epigraph\">" + r("<div>", Self.DEPTH) + "<p>verse</p>")
        #expect(result.epigraphParagraphs == ["verse"])
    }

    @Test("a pre of 100,000 nested spans after a heading keeps its lines (preText)")
    func deepPre() throws {
        let result = try parse("<h1>t</h1><pre>" + r("<span>", Self.DEPTH) + "x\ny")
        #expect(result.mainParagraphs == ["x\ny"])
    }

    @Test("an hr in a paragraph 100,000 divs deep closes it (the hr repair's scan)")
    func deepHr() throws {
        let result = try parse(r("<div>", Self.DEPTH) + "<p>a<hr>b")
        #expect(result.mainParagraphs == ["a"])
    }

    @Test("a list item of 100,000 nested spans reads its own text (its copy)")
    func deepListItem() throws {
        let result = try parse("<h1>t</h1><ul><li>" + r("<span>", Self.DEPTH) + "item")
        #expect(result.mainParagraphs == ["item"])
    }

    // ── C2, I1: linear in nesting ──

    /// The fastest of 3 runs, so a busy machine slows a run down but cannot fake a ratio.
    private func fastest(_ html: String, _ check: (Result<HtmlChapterExtractor.Result, any Error>) -> Void) -> Duration {
        let clock = ContinuousClock()
        return (0..<3).map { _ in
            clock.measure { check(Result { try parse(html) }) }
        }.min()!
    }

    /// 4x the input: about 4x the time when linear, 16x when quadratic.
    private func expectLinear(_ name: String, _ make: (Int) -> String, small: Int, check: (Result<HtmlChapterExtractor.Result, any Error>) -> Void = { _ in }) {
        let a = fastest(make(small), check), b = fastest(make(small * 4), check)
        #expect(b < a * 8, "\(name): \(small): \(a), \(small * 4): \(b)")
    }

    @Test("nested spans in a paragraph are linear (C2: namespace per element)")
    func spansLinear() {
        expectLinear("<p> + <span>×n", { "<p>" + r("<span>", $0) + "x" }, small: 2_000) {
            #expect((try? $0.get().mainParagraphs) == ["x"])
        }
    }

    @Test("nested tables after a heading are linear (C2, I1: table select, contents tables)")
    func tablesLinear() {
        expectLinear("<h1>t</h1> + <table><tr><td>×n", { "<h1>t</h1>" + r("<table><tr><td>", $0) + "x" }, small: 500) {
            #expect((try? $0.get().headingTitle) == "t")
        }
    }

    @Test("nested divs are linear (I1: leaf-block selects)")
    func divsLinear() {
        expectLinear("<div>×n + <p>", { r("<div>", $0) + "<p>a</p>" }, small: 2_000) {
            #expect((try? $0.get().mainParagraphs) == ["a"])
        }
    }

    @Test("nested lists are linear (I1: list item clones)")
    func listsLinear() {
        expectLinear("<h1>t</h1> + <li>a<ul>×n", { "<h1>t</h1>" + r("<li>a<ul>", $0) }, small: 500) {
            #expect((try? $0.get().mainParagraphs.count) == 499 || (try? $0.get().mainParagraphs.count) == 1_999)
        }
    }

    // ── Found by the audit after C1–C3, I1 ──

    @Test("images in nested spans of one paragraph are linear (the glyph rule's p img)")
    func glyphImagesLinear() {
        expectLinear("<p> + <span><img alt=A>×n", { "<p>" + r("<span><img src=\"a\" alt=\"A\">", $0) }, small: 1_000) {
            #expect((try? $0.get().imageRefs.count) == 1_000 || (try? $0.get().imageRefs.count) == 4_000)
        }
    }

    @Test("nested tables whose rows hold text are linear (a row's blank check stops at its first letter)")
    func textRowTablesLinear() {
        expectLinear("<h1>t</h1> + <table><tr><td>a</td></tr><tr><td>×n", { "<h1>t</h1>" + r("<table><tr><td>a</td></tr><tr><td>", $0) }, small: 250) {
            #expect((try? $0.get().mainParagraphs.count) == 250 || (try? $0.get().mainParagraphs.count) == 1_000)
        }
    }

    // ── C3: the hr repair ──

    @Test("many hr in paragraphs are repaired in linear time (C3)")
    func hrRepairLinear() {
        // Each hr lands in a reopened <b> that the repair moves it out of (into one body).
        expectLinear("<p><b>x<hr>y</b></p>×n", { r("<p><b>x<hr>y</b></p>", $0) }, small: 1_000) {
            #expect((try? $0.get().mainParagraphs.count) == 1_000 || (try? $0.get().mainParagraphs.count) == 4_000)
        }
    }

    @Test("a re-parse that nests far deeper than the plain parse keeps the plain parse (R23)")
    func hrDeepeningKeepsPlain() throws {
        // SwiftSoup's .hr reopens the open <b>, and every later <p> lands inside it: the source with
        // `</p>` put in nests 1,000 deep where the plain parse (and Jsoup) is 4 deep.
        let html = r("<p><b>a<hr>", 1_000)
        let repaired = try JsoupCompat.parse(html)
        let plain = try SwiftSoup.parseHTML(html)
        #expect(scalarsEqual(try repaired.body()?.outerHtml() ?? "", try plain.body()?.outerHtml() ?? "-"))
        // A shallow one is still repaired.
        let shallow = try JsoupCompat.parse("<p><b>a<hr>b</b></p>")
        #expect(try shallow.select("p hr").isEmpty())
    }

    // ── I2: output budget ──

    @Test("nested blockquotes that re-read every paragraph below them hit the output budget")
    func nestedBlockquotesThrow() {
        // 2,000 levels: 2,001,000 paragraphs on Android.
        #expect(throws: tooLarge) { try parse("<h1>t</h1>" + r("<blockquote><p>a</p>", 2_000)) }
    }

    @Test("a few nested blockquotes are read as before")
    func fewNestedBlockquotes() throws {
        let result = try parse("<h1>t</h1>" + r("<blockquote><p>a</p>", 3))
        // Each blockquote reads every p below it: 3 + 2 + 1.
        #expect(result.epigraphParagraphs.count == 6)
    }
}
