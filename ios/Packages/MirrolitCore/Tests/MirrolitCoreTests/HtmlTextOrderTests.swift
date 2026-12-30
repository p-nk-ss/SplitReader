import Foundation
import Testing
@testable import MirrolitCore

/// The cases `HtmlChapterExtractorTest.kt` got with quotes and verse read in their places and with bare
/// text read at all. What the Kotlin cases say of saved places (`earlier`, `moves`) has no counterpart
/// here: iOS has none from before.
@Suite struct HtmlTextOrderTests {
    private func parse(_ body: String) throws -> HtmlChapterExtractor.Result { try HtmlChapterExtractor.parse("<body>\(body)</body>") }
    private func x(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }
    private func images(_ r: HtmlChapterExtractor.Result) -> [String] { r.imageRefs.map { "\($0.src) \($0.anchorParagraph)" } }

    private func texts(_ html: String) throws -> [String] {
        let r = try parse(html)
        return r.epigraphParagraphs + r.mainParagraphs
    }

    private func expectTexts(_ html: String, _ expected: [String], _ comment: String = "", _ location: SourceLocation = #_sourceLocation) throws {
        let read = try texts(html)
        #expect(scalarsEqual(read, expected), "\(comment) \(html.prefix(200)): \(read.prefix(12))", sourceLocation: location)
    }

    // ── Bare text ──

    @Test("a caption beside a picture is text of a chapter, but makes none")
    func caption() throws {
        let plate = try parse(#"<div class="figright"><img src="a.png"/><span class="caption">Caption text here</span></div>"#)
        #expect(plate.isImageOnly, "a page of plates stays one: a chapter more would renumber the rest")
        try expectTexts(
            #"<p>Real paragraph one, long enough to be unambiguous prose.</p><div class="figright"><img src="a.png"/><span class="caption">Caption text here</span></div><p>Real paragraph two, also long enough to be unambiguous prose.</p>"#,
            ["Real paragraph one, long enough to be unambiguous prose.", "Caption text here", "Real paragraph two, also long enough to be unambiguous prose."]
        )
    }

    @Test("bare text is a paragraph up to the next block or two breaks")
    func bareText() throws {
        try expectTexts("<h1>T</h1>one <i>two</i><br/>three<br/> <br/>four<hr/>five<p>p</p>six<div><p> </p>seven</div>",
                        ["one two three", "four", "five", "p", "six", "seven"])
        try expectTexts("<h1>T</h1><font>a<br/><br/>b</font><br/><br/>c", ["a", "b", "c"], "two breaks inside markup")
        try expectTexts("<h1>T</h1><span>a<p>p</p>b</span>", ["a", "p", "b"], "a block inside markup")
        #expect(scalarsEqual(try parse("<h1>T</h1>nothing but<br/>bare text").mainParagraphs, ["nothing but bare text"]))
        for tag in ["section", "article", "aside", "main", "header", "footer", "center", "address", "figure", "figcaption"] {
            try expectTexts("<h1>T</h1><p>p</p><\(tag)>bare<p>q</p></\(tag)>", ["p", "bare", "q"])
        }
    }

    @Test("a comment and any blank between two breaks leave them a pair")
    func pairOfBreaks() throws {
        for between in [" ", "<!-- c -->", "&nbsp;", "\n<!-- c --> &nbsp;<!-- d -->\u{3000}", "\u{1C}"] {
            try expectTexts("<h1>T</h1>a<br/>\(between)<br/>b", ["a", "b"])
            try expectTexts("<p>p</p><figure><img src='a'/><span>a<br/>\(between)<br/>b</span></figure>", ["p", "a", "b"], "in a figure without a heading")
        }
        try expectTexts("<h1>T</h1>a<br/>-<br/>b", ["a - b"], "a text between them")
    }

    @Test("a long bare text is a paragraph per line, a short one stays whole")
    func longBareText() throws {
        // 142 lines of six letters, a space after each, and the last.
        func lines(_ n: Int, _ last: String) -> [String] { (0..<n).map { "line \($0 % 10)" } + [last] }
        func br(_ l: [String]) -> String { l.joined(separator: "<br/>") }
        let verse = lines(142, "abcdef"), whole = verse.joined(separator: " ")
        #expect(whole.utf16Length == 1000)
        try expectTexts("<h1>T</h1>" + br(verse), [whole], "1000 long")
        let prose = lines(142, "abcdefg")
        try expectTexts("<h1>T</h1>" + br(prose), prose, "1001 long")
        try expectTexts("<h1>T</h1>" + br(verse) + "<br/><br/>a<br/>b<br/><br/>" + br(prose), [whole, "a b"] + prose, "between two breaks in a row")
        try expectTexts("<h1>T</h1><font>" + br(prose) + "</font>", prose, "all in one element")
        let long = x("word ", 200) + "end"
        try expectTexts("<h1>T</h1>\(long) <i>one<br/>two</i> three<br/>* * *<br/> &nbsp;<b>4</b>", ["\(long) one", "two three", "* * *", "4"], "a break inside markup cuts nothing but the line")
        try expectTexts("<h1>T</h1>\(long)<br/><span class='pagenum'>7<br/>8</span><br/>a <span class='pagenum'>9<br/></span>b", [long, "a b"], "a number of a page is no line")
        #expect(scalarsEqual(try texts("<h1>T</h1><div>\(long) a<br/>b</div><p>\(long)<br/>c</p><blockquote>\(long)<br/>d</blockquote>").sorted(), ["\(long) a b", "\(long) c", "\(long) d"]), "text read whole is not bare")
        try expectTexts("<p>p</p><figure>\(long)<br/>a</figure>", ["p", long, "a"], "a caption without a heading")
    }

    /// Swift only: the length is counted in UTF-16 units, where `\r\n` is two and an emoji is two.
    @Test("the length of a long bare text is in UTF-16 units")
    func longInUTF16() throws {
        try expectTexts("<h1>T</h1>\(x("\u{1F600}", 499))a<br/>", [x("\u{1F600}", 499) + "a"])
        try expectTexts("<h1>T</h1>\(x("\u{1F600}", 499))<br/>a", [x("\u{1F600}", 499) + " a"], "1000 units")
        try expectTexts("<h1>T</h1>\(x("\u{1F600}", 499))a<br/>b", [x("\u{1F600}", 499) + "a", "b"], "1001 units")
    }

    @Test("pictures between the lines of a long bare text stay there")
    func picturesBetweenLines() throws {
        let long = x("word ", 200) + "end"
        let r = try parse("<h1>T</h1><font><img src='a'/>\(long)<br/><img src='b'/>x<br/>y<img src='c'/></font>")
        #expect(scalarsEqual(r.mainParagraphs, [long, "x", "y"]))
        #expect(images(r) == ["a 0", "b 1", "c 3"])
    }

    @Test("the spaces of a line are those of its text in the document")
    func spacesOfALine() throws {
        let long = x("word ", 200) + "end"
        func line(_ html: String, _ expected: [String], _ comment: String) throws { try expectTexts("<h1>T</h1>\(long)<br/>\(html)", [long] + expected, comment) }
        try line("a<o:p>b</o:p> <o:p>c</o:p>d<br/><o:p>e</o:p>", ["ab cd", "e"], "unknown tags")
        try line("a<video>b</video>c<br/>a<video><i>b</i></video><o:p>c</o:p> d", ["a b c", "a bc d"], "what is a block to jsoup only")
        try line("a<video>b</video><i class='pagenum'>9</i>c", ["a b c"], "a page mark after one")
        try line("<textarea>a  b</textarea>  c", ["a  b c"], "a text that keeps its blanks")
        try line(" a\n\t b&nbsp;&nbsp;c&#173;&#8203; <br/>&nbsp;d&nbsp;", ["a b c", "d"], "blanks")
    }

    @Test("what is read already is not read again as bare text")
    func notReadTwice() throws {
        try expectTexts("<h1>T</h1><div>line<br/><br/>line <aside>aside</aside><hr/>end</div>", ["line line aside end"])
        try expectTexts("<h1>T</h1><blockquote>a<br/><br/>b</blockquote>", ["a b"], "a quote without a paragraph is one")
        try expectTexts("<h1>T</h1><blockquote><pre>a</pre>b<br/>c<hr/>d<h4></h4><b>e</b></blockquote>", ["a b c d e"], "to the letter")
        for (after, now) in [("<st1:place>London</st1:place> is far", "HeadLondon is far"), ("<b>London</b> is far", "Head London is far"), ("<!-- c -->London", "HeadLondon")] {
            try expectTexts("<h1>T</h1><blockquote><h4>Head</h4>\(after)</blockquote>", [now], "the spaces of version 32")
        }
        try expectTexts("<h1>T</h1><ul> <li>item <div>text<hr/></div></li></ul>", ["item text"])
        try expectTexts("<h1>T</h1><p>p</p><table><caption>c</caption><tr><td>a<div>b</div></td></tr></table>", ["p", "b"], "cells stay as they were")
        try expectTexts("<p>p</p><div>x<br/><br/><figcaption>y</figcaption></div>", ["p", "x y"], "a file without a heading")
    }

    @Test("numbers, links and page marks are not bare text")
    func notBareText() throws {
        try expectTexts(##"<h1>T</h1><div>12<p>p</p>* * *</div><a href="#a">Back</a> | <i><a href="#b">Next</a></i><hr/><nav>Contents</nav><a href="#c"><hr/>c</a>"##, ["p"])
        try expectTexts(##"<h1>T</h1>See <a href="#1">chapter one</a>."##, ["See chapter one."], "a link in a text is text")
        try expectTexts(#"<h1>T</h1><a id="x">one</a><hr/>"#, ["one"], "an anchor is no link")
        for mark in ["epub:type='pagebreak'", "role='doc-pagebreak'", "class='x pagenum'", "class='PageNo'", "class='page-number'"] {
            try expectTexts("<h1>T</h1><span \(mark)>Page 1</span><hr/>one <span \(mark)>Page 2</span>two<hr/><div \(mark)>Page 3<hr/>x<img src='a'/></div>", ["one two"], mark)
        }
    }

    @Test("pictures at either end of a bare text stay there")
    func picturesAtTheEnds() throws {
        let r = try parse(#"<h1>T</h1><div><img src="a"/> <span>caption</span><br/><img src="b"/></div><figure>c<img src="c"/></figure>"#)
        #expect(scalarsEqual(r.mainParagraphs, ["caption", "c"]))
        #expect(images(r) == ["a 0", "b 1", "c 2"])
        let drawing = "<svg><text>drawn</text></svg>"
        try expectTexts("<h1>T</h1>\(drawing)one\(drawing)two\(drawing)<hr/>\(drawing)", ["one two"], "words in a drawing")
    }

    @Test("a file without a heading gets its captions, not its other bare text")
    func captionsOnly() throws {
        try expectTexts(
            #"<b>On every page</b><p>p</p><div><img src="a"/>cap</div><figure><img src="b"/><figcaption>fig</figcaption></figure><blockquote><img src="c"/>beside</blockquote><div>bare<p>q</p></div><img src="d"/>"#,
            ["p", "cap", "fig", "beside", "q"]
        )
        try expectTexts(#"<div><img src="a"/>bare<p>q</p></div>"#, ["q"], "beside a picture and a block")
        try expectTexts("bare text of a page<br/><br/>without a block", [], "bare text alone made no chapter")
    }

    @Test("bare text in a quote stands where the quote has it, and moves nothing")
    func bareTextInAQuote() throws {
        let r = try parse("<h1>T</h1><blockquote>a<p>b</p>c</blockquote>d<blockquote><p>e</p></blockquote><p>f</p>")
        #expect(scalarsEqual(r.epigraphParagraphs, ["a", "b", "c"]))
        #expect(scalarsEqual(r.mainParagraphs, ["d", "e", "f"]))
    }

    @Test("bare text before the heading is read where there was a lead-in, and moves it")
    func bareTextBeforeTheHeading() throws {
        #expect(scalarsEqual(try parse("bare<p>lead-in</p><h1>T</h1><p>p</p>").preHeadingParagraphs, ["bare", "lead-in"]))
        #expect(try parse("bare<h1>T</h1><p>p</p>").preHeadingParagraphs == [])
    }

    @Test("the tag of the mark in a book is no text")
    func keygen() throws {
        try expectTexts("<h1>T</h1><p>a <keygen/>b</p>", ["a b"])
        try expectTexts("<p>p</p><keygen/><div><img src='a'/></div>", ["p"])
    }

    @Test("an initial passes over bare text to the paragraph it was read with")
    func initialPastBareText() throws {
        try expectTexts(#"<h1>T</h1><div><img src="a" alt="A"/></div>by the author<p>LICE was</p>"#, ["by the author", "ALICE was"])
    }

    @Test("bare text counts against the memory of the tree")
    func bareTextCounts() throws {
        let html = "<body><h1>T</h1>" + x("a<hr>", 1000) + "</body>"
        let weight = MarkupBudget.markupWeight(html.utf8)
        func parse(_ limit: Int64) throws -> HtmlChapterExtractor.Result {
            let budget = MarkupBudget(limit: limit, held: 0)
            try budget.beforeTree(html)
            return try HtmlChapterExtractor.parse(html, budget: budget)
        }
        #expect(try parse(weight).mainParagraphs.count == 1000)
        #expect(throws: BookTooLargeException.self) { try parse(weight / 2 + 1000) }
    }

    // ── D1: quotes and verse stay where the book has them, each read once ──

    private func expect(_ body: String, epigraph: [String], main: [String], _ comment: String = "", _ location: SourceLocation = #_sourceLocation) throws {
        let r = try parse(body)
        #expect(scalarsEqual(r.epigraphParagraphs, epigraph) && scalarsEqual(r.mainParagraphs, main),
                "\(comment) \(body): \(r.epigraphParagraphs) \(r.mainParagraphs)", sourceLocation: location)
    }

    @Test("a quote right under the heading is the chapter's epigraph")
    func quoteUnderTheHeading() throws {
        try expect("<h2>T</h2><blockquote><p>letter</p></blockquote><p>one</p><p>two</p>", epigraph: ["letter"], main: ["one", "two"])
    }

    @Test("a quote, verse or an italic paragraph in the middle of a chapter stays there")
    func quoteInTheMiddle() throws {
        for quote in [
            "<blockquote><p>letter</p></blockquote>", "<blockquote>letter</blockquote>",
            "<p style=\"font-style: italic\">letter</p>", "<p class=\"cite\">letter</p>", "<div class=\"poem\"><p>letter</p></div>",
        ] {
            try expect("<h2>T</h2><p>one</p>\(quote)<p>two</p>", epigraph: [], main: ["one", "letter", "two"])
        }
    }

    @Test("only the quotes that open the chapter are its epigraph, the later ones stay in place")
    func openingQuotesOnly() throws {
        try expect(
            "<h2>T</h2><blockquote><p>q1</p><p>q2</p></blockquote><p class=\"verse\">v1</p><p>one</p><blockquote><p>q3</p></blockquote><p>two</p><p class=\"verse\">v2</p>",
            epigraph: ["q1", "q2", "v1"], main: ["one", "q3", "two", "v2"]
        )
    }

    @Test("whatever text comes first ends the epigraph, a picture does not")
    func textEndsTheEpigraph() throws {
        let quote = "<blockquote><p>q</p></blockquote>"
        let table = "<table><tr><td>A cell of quite some length</td><td>b</td></tr></table>"
        for (first, text) in [
            ("<ul><li>x</li></ul>", "x"), ("<h4>x</h4>", "x"), ("<h2>x</h2>", "x"), ("<div>x</div>", "x"), ("<div>x</div><div>y</div>", "x"),
            ("<pre>x</pre>", "x"), ("<dl><dt>x</dt></dl>", "x"), (table, "A cell of quite some length — b"),
            ("<div><img src=\"d.png\" alt=\"X\"/></div><p>yz</p>", "Xyz"), // a drop cap
        ] {
            let r = try parse("<h2>T</h2>\(first)\(quote)")
            #expect(r.epigraphParagraphs == [], "\(first)")
            #expect(r.mainParagraphs.first == text && r.mainParagraphs.last == "q", "\(first): \(r.mainParagraphs)")
        }
        try expect("<h2>T</h2><div><img src=\"p.png\" alt=\"a plate\"/></div>\(quote)<p>one</p>", epigraph: ["q"], main: ["one"])
    }

    @Test("a chapter of nothing but quotes is all epigraph")
    func nothingButQuotes() throws {
        try expect("<h2>T</h2><blockquote><p>a</p></blockquote><blockquote>b</blockquote><p class=\"poem\">c</p>", epigraph: ["a", "b", "c"], main: [])
    }

    @Test("a quote inside a quote is read once, in its place")
    func quoteInAQuote() throws {
        try expect("<h2>T</h2><blockquote><p>a</p><blockquote><p>b</p></blockquote><p>c</p></blockquote><p>one</p>", epigraph: ["a", "b", "c"], main: ["one"])
        try expect("<h2>T</h2><p>one</p><blockquote><p>a</p><blockquote><blockquote><p>b</p></blockquote></blockquote><p>c</p></blockquote><p>two</p>",
                   epigraph: [], main: ["one", "a", "b", "c", "two"])
    }

    @Test("a quote without paragraphs loses nothing, whatever is around it")
    func quoteWithoutParagraphs() throws {
        // Straight in one that has paragraphs, in one that has none, beside one that has, in a paragraph of one.
        try expect("<h2>T</h2><blockquote><p>a</p><blockquote>b</blockquote></blockquote><p>one</p>", epigraph: ["a", "b"], main: ["one"])
        try expect("<h2>T</h2><blockquote>a <blockquote>b</blockquote></blockquote><p>one</p>", epigraph: ["a b"], main: ["one"])
        try expect("<h2>T</h2><blockquote><blockquote>a</blockquote><blockquote><p>b</p></blockquote></blockquote><p>one</p>", epigraph: ["a", "b"], main: ["one"])
        try expect("<h2>T</h2><blockquote><p>a <object><blockquote>b</blockquote></object></p><p>c</p></blockquote><p>one</p>", epigraph: ["a b", "c"], main: ["one"])
        try expect("<h2>T</h2><blockquote><p> </p>a</blockquote><p>one</p>", epigraph: ["a"], main: ["one"])
    }

    @Test("a quote inside a block that is read whole is read with that block only")
    func quoteInAWholeBlock() throws {
        try expect("<h2>T</h2><ul><li>x <blockquote><p>a</p> <p>b</p></blockquote></li></ul><p>one</p>", epigraph: [], main: ["x a b", "one"])
        try expect("<h2>T</h2><dl><dt>t</dt><dd>x <blockquote>a</blockquote></dd></dl>", epigraph: [], main: ["t", "x a"])
        let row = "<table><tr><td>A speaker with a long line</td><td><blockquote>a line</blockquote></td></tr></table>"
        try expect("<h2>T</h2>\(row)", epigraph: [], main: ["A speaker with a long line — a line"])
    }

    @Test("a quote inside a block that leaves it out is still read")
    func quoteLeftOut() throws {
        // A contents list is skipped; a list's own quote is no item's; a number that ends a row is dropped.
        let toc = ##"<ul><li><a href="#1">One</a></li><li><a href="#2">Two</a></li><li><a href="#3">Three</a></li><li><a href="#4">Four</a></li><li>x <blockquote><p>q</p></blockquote></li></ul>"##
        try expect("<h2>T</h2>\(toc)<p>one</p>", epigraph: ["q"], main: ["one"])
        try expect("<h2>T</h2><ul><li>x<ul><blockquote>q</blockquote></ul></li></ul><p>one</p>", epigraph: [], main: ["x", "q", "one"])
        let row = "<table><tr><td>A speaker with a long line</td><td><blockquote>12</blockquote></td></tr></table>"
        try expect("<h2>T</h2>\(row)", epigraph: [], main: ["A speaker with a long line", "12"])
    }

    @Test("a quote around the heading does not hide the quotes after the heading")
    func quoteAroundTheHeading() throws {
        try expect("<blockquote><h2>T</h2><blockquote><p>q</p></blockquote></blockquote>", epigraph: ["q"], main: [])
    }

    @Test("pictures keep their place among quotes and text")
    func picturesAmongQuotes() throws {
        let r = try parse(
            "<img src=\"0\"/><h2>T</h2><img src=\"1\"/><blockquote><p>q1</p><img src=\"2\"/><p>q2</p></blockquote><img src=\"3\"/><p>one</p>" +
                "<img src=\"4\"/><blockquote>q3</blockquote><img src=\"5\"/><p>two</p><img src=\"6\"/>"
        )
        #expect(scalarsEqual(r.epigraphParagraphs + r.mainParagraphs, ["q1", "q2", "one", "q3", "two"]))
        #expect(images(r) == ["0 0", "1 0", "2 1", "3 2", "4 3", "5 4", "6 5"])
    }

    @Test("the paragraphs of a contents list under a heading without text keep their order too")
    func contentsListOrder() throws {
        // v26 skips the list, so the chapter stands by v25's paragraphs.
        func item(_ cls: String, _ t: String) -> String { ##"<li><p\##(cls)><a href="#\##(t)">\##(t)</a></p></li>"## }
        let quote = " class=\"quote\""
        let r = try parse("<h1><img src=\"t\"/></h1><ul>\(item(quote, "zero"))\(item("", "one"))<img src=\"p\"/>\(item(quote, "two"))\(item("", "three"))</ul>")
        #expect(scalarsEqual(r.epigraphParagraphs, ["zero"]))
        #expect(scalarsEqual(r.mainParagraphs, ["one", "two", "three"]))
        #expect(images(r) == ["t 0", "p 2"])
    }

    @Test("an initial in front of a quote stays a picture, as before")
    func initialBeforeAQuote() throws {
        for quote in ["<blockquote><p>lice was</p></blockquote>", "<blockquote>lice was</blockquote>"] {
            let r = try parse("<h2>T</h2><div><img src=\"a.png\" alt=\"A\"/></div>\(quote)<p>one</p>")
            #expect(scalarsEqual(r.epigraphParagraphs, ["lice was"]) && scalarsEqual(r.mainParagraphs, ["one"]), "\(quote)")
            #expect(images(r) == ["a.png 0"], "\(quote)")
        }
    }

    @Test("a quote with a list in an item is read by itself, the item leaves lists out")
    func quoteWithAListInAnItem() throws {
        try expect("<h2>T</h2><ul><li>a<blockquote><ul><li>b</li><li>c</li></ul></blockquote></li></ul><p>d</p>", epigraph: [], main: ["a", "b c", "d"])
        try expect("<h2>T</h2><dl><dt>a</dt><dd><blockquote><dl><dt>b</dt><dd>c</dd></dl></blockquote></dd></dl>", epigraph: [], main: ["a", "b c"])
    }

    @Test("a quote after the heading is not left to an item that began before it")
    func itemBeganBeforeTheHeading() throws {
        try expect("<p>lead-in</p><ul><li>a<h2>T</h2><blockquote>q</blockquote></li></ul><p>one</p>", epigraph: ["q"], main: ["one"])
    }

    @Test("lists, pre and the other blocks of a quote with paragraphs are read in their places")
    func blocksOfAQuote() throws {
        try expect(
            "<h2>T</h2><blockquote><p>p1</p><ul><li>a<ul><li>b</li></ul></li></ul><p>p2</p><pre>x\n y</pre><h4>Head</h4><div>div</div>" +
                "<dl><dt>t</dt><dd>d</dd></dl><p>p3</p></blockquote><p>one</p><blockquote><p>p4</p><ol><li>c <p>with p</p></li></ol></blockquote><p>two</p>",
            epigraph: ["p1", "a", "b", "p2", "x\n y", "Head", "div", "t", "d", "p3"], main: ["one", "p4", "c with p", "two"]
        )
        // A list of links is no more text in a quote than outside one.
        try expect(##"<h2>T</h2><blockquote><p>p1</p><ul><li><a href="#1">a</a></li><li><a href="#2">b</a></li></ul></blockquote><p>one</p>"##, epigraph: ["p1"], main: ["one"])
    }

    @Test("the rows of a quote with paragraphs are read where rows are")
    func rowsOfAQuote() throws {
        let rows = (1...6).map { "<tr><td>speaker \($0)</td><td>a long line of the play</td></tr>" }.joined()
        let main = try parse("<h2>T</h2><table>\(rows)</table><blockquote><p>p</p><table><tr><td>who</td><td>what</td></tr></table></blockquote>").mainParagraphs
        #expect(scalarsEqual(Array(main.dropFirst(6)), ["p", "who — what"]))
    }

    @Test("a quote around the heading is read, before it only where there is a lead-in")
    func quoteBeforeAndAfterTheHeading() throws {
        let quote = "<blockquote><p>before</p><h2>T</h2><p>after</p><ul><li>item</li></ul></blockquote><p>one</p>"
        let alone = try parse(quote)
        #expect(alone.preHeadingParagraphs == [])
        #expect(scalarsEqual(alone.epigraphParagraphs, ["after", "item"]) && scalarsEqual(alone.mainParagraphs, ["one"]))
        let led = try parse("<blockquote>whole</blockquote><p>lead-in</p>\(quote)")
        #expect(scalarsEqual(led.preHeadingParagraphs, ["whole", "lead-in", "before"]))
        #expect(scalarsEqual(led.epigraphParagraphs, ["after", "item"]) && scalarsEqual(led.mainParagraphs, ["one"]))
        let bare = try parse("<p>lead-in</p><blockquote>a<h2>T</h2>b</blockquote><p>one</p>")
        #expect(scalarsEqual(bare.preHeadingParagraphs, ["lead-in", "a"]), "the heading is not text of the lead-in")
        let item = try parse("<p>lead-in</p><ol><li>item<blockquote>quote<ul><li>in it</li></ul></blockquote></li></ol><h2>T</h2><p>one</p>")
        #expect(scalarsEqual(item.preHeadingParagraphs, ["lead-in", "item quote", "in it"]), "a quote in an item is read with it, its list apart")
    }

    @Test("new text in a quote does not make a chapter where there was none")
    func quoteMakesNoChapter() throws {
        #expect(try parse("<blockquote><h1><img src=\"t\"/></h1><p>text</p></blockquote>").isImageOnly)
        #expect(try parse("<blockquote><p>text</p></blockquote><h1>T</h1>").preHeadingParagraphs == [])
        // Nor does it take the place of the text a chapter or page stood by.
        let links = ##"<ul><li><p><a href="#1">one</a></p></li><li><p><a href="#2">two</a></p></li></ul>"##
        try expectTexts("<blockquote><h1><img src=\"t\"/></h1><p>new</p></blockquote>\(links)", ["one", "two"])
        try expectTexts("<div>text of a page without any block<blockquote>new</blockquote></div>", ["text of a page without any block"])
    }

    @Test("without a heading a quote without paragraphs is read too")
    func headlessQuotes() throws {
        let r = try parse("<p>one</p><blockquote>quote</blockquote><blockquote><div>div</div><ul><li>item</li></ul></blockquote><img src=\"i\"/><p>two</p>")
        #expect(scalarsEqual(r.mainParagraphs, ["one", "quote", "div", "item", "two"]))
        #expect(r.imageRefs.map(\.anchorParagraph) == [4])
        #expect(try parse("<img src=\"i\"/><blockquote>short</blockquote>").isImageOnly)
    }

    @Test("an initial goes to the same text as before, past a quote that was not read")
    func initialPastAQuote() throws {
        let initial = "<div><img src=\"a\" alt=\"A\"/></div>"
        #expect(scalarsEqual(try parse("\(initial)<blockquote><p>quote</p></blockquote><p>lice was</p><h2>T</h2><p>one</p>").preHeadingParagraphs, ["quote", "Alice was"]))
        #expect(scalarsEqual(try parse("\(initial)<blockquote>quote</blockquote><p>lice was</p>").mainParagraphs, ["quote", "Alice was"]))
    }

    // ── Time: the shapes that took the Kotlin parser minutes ──

    /// Read in time that grows with the size of the document, however deep it is. The size of the Kotlin
    /// tests in Release only: in Debug these would hold the threads other suites wait on.
    private func expectReadInAMoment(_ expected: [String], _ html: String, _ location: SourceLocation = #_sourceLocation) throws {
        let clock = ContinuousClock()
        var read: [String] = []
        let time = try clock.measure { read = try texts(html) }
        #expect(scalarsEqual(read, expected), "\(html.prefix(30)): \(read.count) texts", sourceLocation: location)
        #expect(time < .seconds(20), "\(html.prefix(30)): \(time)", sourceLocation: location)
    }

    #if DEBUG
    private static let count = 4_000
    #else
    private static let count = 20_000
    #endif
    private let manyLines = (0..<HtmlTextOrderTests.count).map { "line number \($0)" }

    @Test("thousands of lines are read in a moment")
    func manyFlatLines() throws { try expectReadInAMoment(manyLines, "<h1>T</h1>" + manyLines.joined(separator: "<br/>")) }

    @Test("lines that each open a tag nobody closes are read in a moment")
    func manyUnclosedTags() throws {
        let lines = Array(manyLines.prefix(4_000))
        try expectReadInAMoment(lines, "<h1>T</h1>" + lines.map { "<font>\($0)<br>" }.joined())
    }

    @Test("lines that each open an unknown tag are read in a moment")
    func manyUnknownTags() throws { try expectReadInAMoment(manyLines, "<h1>T</h1>" + manyLines.map { "<o:p>\($0)<br>" }.joined()) }

    @Test("lines in a deep nest are read in a moment")
    func linesInADeepNest() throws { try expectReadInAMoment(manyLines, "<h1>T</h1>" + x("<b>", 500) + manyLines.joined(separator: "<br>")) }

    @Test("pairs of breaks and pictures in a deep nest are read in a moment")
    func pairsAndPicturesInADeepNest() throws {
        try expectReadInAMoment(manyLines, "<h1>T</h1>" + manyLines.map { "<o:p>\($0)<br><br>" }.joined())
        try expectReadInAMoment(manyLines, "<h1>T</h1>" + manyLines.map { "<o:p><img src='a'>\($0)<br><img src='b'>" }.joined())
        try expectReadInAMoment(["p"] + manyLines, "<p>p</p><figure>" + manyLines.map { "<o:p>\($0)<br>" }.joined() + "</figure>")
    }
}
