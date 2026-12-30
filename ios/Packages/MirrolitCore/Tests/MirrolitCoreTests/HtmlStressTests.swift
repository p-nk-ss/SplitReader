import Foundation
import Testing
@testable import MirrolitCore
import SwiftSoup

/// Swift-only: hostile or damaged HTML ends in a result or a thrown error — never a crash, a hang
/// or unbounded memory (final review C1–C3, I1, I2). Inputs are the reviewer's; recursion sites are
/// driven at a depth of 100,000 ("returns or throws"), quadratic sites by the time ratio of two
/// sizes (never an absolute time), as `MobiChapterSplitterTests.noQuadraticScan`. One test at a time:
/// these compute without a pause, and all together they would hold every thread other suites wait on.
@Suite(.serialized) struct HtmlStressTests {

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

    @Test("a paragraph inside 2,000 nested blockquotes is read once, in linear time")
    func nestedBlockquotesReadOnce() throws {
        // Version 32 read it once per blockquote around it: 2,001,000 paragraphs.
        #expect(try parse("<h1>t</h1>" + r("<blockquote><p>a</p>", 2_000)).epigraphParagraphs.count == 2_000)
        expectLinear("<h1>t</h1> + <blockquote><p>a</p>×n", { "<h1>t</h1>" + r("<blockquote><p>a</p>", $0) }, small: 1_000)
    }

    // ── Plan 1B Task 1: shapes that produce no output (followups §1.1, §1.2) ──

    /// Ends in a result or the work budget's `BookTooLargeException`, nothing else.
    private func endsInResultOrTooLarge(_ name: String) -> (Result<HtmlChapterExtractor.Result, any Error>) -> Void {
        { result in
            if case .failure(let error) = result {
                #expect((error as? BookTooLargeException) == tooLarge, "\(name): \(error)")
            }
        }
    }

    /// 2x the input: at most 3x the time (plus 0.2 s of noise) — 4x when quadratic.
    private func expectEndsLinear(_ name: String, _ make: (Int) -> String, n: Int) {
        let check = endsInResultOrTooLarge(name)
        let a = fastest(make(n), check), b = fastest(make(n * 2), check)
        #expect(b < a * 3 + .milliseconds(200), "\(name): \(n): \(a), \(n * 2): \(b)")
    }

    @Test("an hr undo under deep ancestors is skipped, the plain parse kept, and linear (§1.1)")
    func hrUndoUnderDeepAncestorsLinear() throws {
        let make = { (n: Int) in self.r("<div>", n) + self.r("<p><b>x<hr>y</b></p>", n) }
        // 1,000 hrs about 1,000 deep: far over 4 × nodes + 100,000. The tree is SwiftSoup's own,
        // each hr still inside its b (the undo would have moved it out), and the book opens.
        let html = make(1_000)
        let kept = try JsoupCompat.parse(html)
        #expect(try kept.select("p > b > hr").size() == 1_000)
        #expect(scalarsEqual(try kept.body()?.outerHtml() ?? "", try SwiftSoup.parseHTML(html).body()?.outerHtml() ?? "-"))
        #expect(try parse(html).mainParagraphs.count == 1_000)
        expectEndsLinear("<div>×n + <p><b>x<hr>y</b></p>×n", make, n: 400)
    }

    /// One §1.2 shape: at `n` it is over the work budget, and doubling it is linear.
    private func expectTooLargeAndLinear(_ name: String, _ make: (Int) -> String, n: Int) {
        #expect(throws: tooLarge, "\(name) at \(n)") { try parse(make(n)) }
        expectEndsLinear(name, make, n: n)
    }

    @Test("nested empty blockquotes open, in linear time")
    func emptyBlockquotesLinear() throws {
        #expect(try parse("<h1>t</h1>" + r("<blockquote>", 2_000)).epigraphParagraphs.isEmpty)
        expectEndsLinear("<h1>t</h1> + <blockquote>×n", { "<h1>t</h1>" + r("<blockquote>", $0) }, n: 2_000)
    }

    @Test("list items nested through tables end at the work budget, in linear time (§1.2: liOwnClone)")
    func itemsInTablesLinear() {
        expectTooLargeAndLinear("<h1>t</h1><ul> + <li><table><tr><td>×n", { "<h1>t</h1><ul>" + r("<li><table><tr><td>", $0) }, n: 400)
    }

    @Test("nested tables behind an empty first row open, in linear time (a row knows whether it is blank)")
    func blankRowTablesLinear() throws {
        let make = { (n: Int) in "<h1>t</h1>" + self.r("<table><tr><td></td></tr><tr><td>", n) }
        #expect(try parse(make(600)).mainParagraphs.isEmpty)
        expectEndsLinear("<h1>t</h1> + <table><tr><td></td></tr><tr><td>×n", make, n: 600)
    }

    @Test("paragraphs nested through buttons end at the work budget, in linear time (§1.2: text of every p)")
    func buttonParagraphsLinear() {
        expectTooLargeAndLinear("<p><button>×n", { r("<p><button>", $0) }, n: 1_000)
    }

    @Test("glyphs replaced under deep ancestors end at the work budget, in linear time (§1.2: glyph lookup)")
    func glyphsUnderDeepAncestorsLinear() {
        expectTooLargeAndLinear("<div>×n + <p>x<img alt=A>y</p>×n", { r("<div>", $0) + r("<p>x<img alt=\"A\" src=\"a\">y</p>", $0) }, n: 1_000)
    }

    @Test("nested tables with a link in every row end at the work budget, in linear time (§1.2: isLinkTargetCell)")
    func linkRowTablesLinear() {
        expectTooLargeAndLinear("<h1>t</h1> + <table><tr><td><a href>a</a></td></tr><tr><td>×n",
                                { "<h1>t</h1>" + r("<table><tr><td><a href=\"#a\">a</a></td></tr><tr><td>", $0) }, n: 300)
    }

    @Test("a running extraction stops within 1 s of its cancel")
    func aRunningExtractionStopsOnCancel() async {
        // The §1.1 shape no longer runs long (the hr undo is skipped, about 0.1 s in release at
        // 2,500): list items nested through tables, which run on to the work budget (1.7 s in
        // release, longer in debug) — a result other than CancellationError means it ended before
        // the cancel.
        let html = "<h1>t</h1><ul>" + r("<li><table><tr><td>", 5_000)
        let clock = ContinuousClock()
        let task = Task.detached { try HtmlChapterExtractor.parse(html) }
        // Not before a rule: time for the extraction to start (it reports nothing when it does).
        await settle(.milliseconds(50))
        task.cancel()
        let cancelled = clock.now
        let result = await task.result
        let stopped = clock.now - cancelled
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(stopped < .seconds(1), "stopped \(stopped) after the cancel")
    }

    @Test("the hr undo stops at its first hr once cancelled (§1.1)")
    func hrUndoChecksCancellation() async {
        // Nothing before the undo checks for cancellation: an already-cancelled parse of a
        // document without an hr to undo returns its tree, one with an hr to undo throws.
        // (Outcomes as text: a Document cannot leave the task.)
        func outcome(_ html: String) -> String {
            do { _ = try JsoupCompat.parse(html); return "parsed" } catch { return "\(type(of: error))" }
        }
        let outcomes = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return [outcome("<p>x</p>"), outcome("<p><b>x<hr>y</b></p>")]
        }.value
        #expect(outcomes == ["parsed", "CancellationError"])
    }

    @Test("150 nested blockquotes around 300-unit paragraphs open, each paragraph read once")
    func outputBudgetCountsOnce() throws {
        let html = "<h1>t</h1>" + r("<blockquote><p>" + String(repeating: "a", count: 300) + "</p>", 150)
        #expect(html.utf16.count == 47_860)
        #expect(try parse(html).epigraphParagraphs.count == 150)
    }

    @Test("a few nested blockquotes are read in the order of the text")
    func fewNestedBlockquotes() throws {
        let result = try parse("<h1>t</h1>" + (1...3).map { "<blockquote><p>a\($0)</p>" }.joined())
        #expect(scalarsEqual(result.epigraphParagraphs, ["a1", "a2", "a3"]))
    }

    // ── Bare text (the Kotlin timing tests' shapes) ──

    @Test("20,000 tags left open around lines of bare text are read, each line once (2,000 in Debug)", arguments: ["<font>", "<o:p>", "<span>", "<div>", "<blockquote>"])
    func bareTextInOpenTags(tag: String) throws {
        #if DEBUG
        let n = 2_000
        #else
        let n = 20_000
        #endif
        let result = try parse("<h1>T</h1>" + (0..<n).map { "\(tag)line \($0)<br><br>" }.joined())
        // Android's reading: a blockquote with only bare text is one paragraph.
        let texts = result.epigraphParagraphs + result.mainParagraphs
        #expect(texts.count == (tag == "<blockquote>" ? 1 : n))
        #expect(texts.last?.hasSuffix("line \(n - 1)") == true)
    }

    @Test("bare text in open tags is linear", arguments: ["<font>", "<o:p>", "<o:p><img src='a'>", "<o:p><i><img alt='A'></i>", "<div>", "<blockquote>"])
    func bareTextLinear(tag: String) {
        expectLinear("\(tag)line<br>×n", { n in "<h1>T</h1>" + (0..<n).map { "\(tag)line \($0)<br>" }.joined() }, small: 500)
    }
}
