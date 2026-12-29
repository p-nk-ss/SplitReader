import Foundation
import Testing
@testable import MirrolitCore

/// Port of `HtmlChapterExtractorTest.kt` (every case, same inputs, same expected lists), then
/// Swift-only cases: Review Focus 2 and 5, and one case per SwiftSoup/Jsoup difference the
/// extractor adapts to. Expected values of the Swift-only cases come from a run of the Android
/// `HtmlChapterExtractor` (its compiled classes on JDK 17 with Jsoup 1.17.2; PARITY.md §8).
@Suite struct HtmlChapterExtractorTests {

    private func allParagraphs(_ r: HtmlChapterExtractor.Result) -> [String] {
        r.preHeadingParagraphs + r.epigraphParagraphs + r.mainParagraphs
    }

    private func parse(_ html: String) throws -> HtmlChapterExtractor.Result {
        try HtmlChapterExtractor.parse(html)
    }

    private func count(_ paragraphs: [String], containing text: String) -> Int {
        paragraphs.filter { $0.kotlinContains(text) }.count
    }

    // ── Concern #1/#2: Gutenberg boilerplate removed, real opening kept ────────

    @Test("strips Project Gutenberg boilerplate but keeps the first real paragraph")
    func stripsGutenbergBoilerplate() throws {
        let html = """
            <body>
              <section id="pg-header">
                <p>The Project Gutenberg eBook of A Test Book</p>
                <p>This ebook is for the use of anyone anywhere in the United States...</p>
                <div id="pg-machine-header">Title: A Test Book</div>
              </section>
              <div class="pg-boilerplate pgheader">More licensing notes here.</div>
              <h1>Chapter I</h1>
              <p>It was the best of times, it was the worst of times.</p>
              <p>The second real paragraph of the story.</p>
              <section id="pg-footer">
                <p>END OF THE PROJECT GUTENBERG EBOOK</p>
                <div id="project-gutenberg-license">Full license text...</div>
              </section>
            </body>
            """

        let r = try parse(html)

        #expect(r.headingTitle.map { scalarsEqual($0, "Chapter I") } == true)
        #expect(scalarsEqual(r.mainParagraphs, [
            "It was the best of times, it was the worst of times.",
            "The second real paragraph of the story.",
        ]), "\(r.mainParagraphs)")
        // The opening of the book is the FIRST main paragraph — not lost, not shifted.
        #expect(r.mainParagraphs.first.map { scalarsEqual($0, "It was the best of times, it was the worst of times.") } == true)
        // No boilerplate leaked into any bucket.
        let joined = allParagraphs(r).joined(separator: "\n")
        #expect(!joined.kotlinContains("Project Gutenberg"))
        #expect(!joined.kotlinContains("for the use of anyone"))
        #expect(!joined.kotlinLowercased().kotlinContains("license"))
    }

    // ── No-op on non-Gutenberg content ────────────────────────────────────────

    @Test("leaves non-Gutenberg html untouched")
    func leavesNonGutenbergHtmlUntouched() throws {
        let html = """
            <body>
              <h2>Глава 1</h2>
              <p>Первый абзац книги.</p>
              <p>Второй абзац книги.</p>
            </body>
            """

        let r = try parse(html)

        #expect(r.headingTitle.map { scalarsEqual($0, "Глава 1") } == true)
        #expect(scalarsEqual(r.mainParagraphs, ["Первый абзац книги.", "Второй абзац книги."]), "\(r.mainParagraphs)")
        #expect(r.mainParagraphs.first.map { scalarsEqual($0, "Первый абзац книги.") } == true)
    }

    // ── Anti-over-trim: trimming is structural (by container), not by text ─────

    @Test("keeps real content that merely mentions Project Gutenberg in its text")
    func keepsContentMentioningGutenberg() throws {
        // A paragraph that *names* Project Gutenberg but is NOT inside a pg-* container must survive:
        // over-eager text-based stripping would wrongly delete the book's opening.
        let html = """
            <body>
              <h1>Preface</h1>
              <p>This edition was produced from Project Gutenberg sources, yet it is real prose.</p>
              <p>The story proper begins right here.</p>
            </body>
            """

        let r = try parse(html)

        #expect(r.mainParagraphs.count == 2)
        #expect(r.mainParagraphs.first?.kotlinContains("Project Gutenberg sources") == true)
    }

    @Test("keeps content in pg-like classes that are not the known boilerplate containers")
    func keepsPgLikeClasses() throws {
        // div.pgwide / id="pgepubid00001" are real-content wrappers in some PG epubs; the selectors
        // only target the specific boilerplate ids/classes, so this content must remain.
        let html = """
            <body>
              <h1>Chapter One</h1>
              <div class="pgwide"><p>A wide table caption that is genuine content.</p></div>
              <p id="pgepubid00001">An anchored opening paragraph.</p>
            </body>
            """

        let r = try parse(html)

        let joined = allParagraphs(r).joined(separator: "\n")
        #expect(joined.kotlinContains("genuine content"))
        #expect(joined.kotlinContains("An anchored opening paragraph."))
    }

    // ── Headless lead-in (content before the first heading) is preserved ──────

    @Test("preserves content that appears before the first heading after stripping boilerplate")
    func preservesLeadInBeforeFirstHeading() throws {
        let html = """
            <body>
              <section id="pg-header"><p>Boilerplate to remove.</p></section>
              <p>A headless lead-in paragraph that opens the book before any heading.</p>
              <h1>Chapter One</h1>
              <p>Body text follows.</p>
            </body>
            """

        let r = try parse(html)

        #expect(r.preHeadingParagraphs.contains { $0.kotlinContains("headless lead-in") }, "pre-heading opening must be retained")
        #expect(!allParagraphs(r).joined(separator: "\n").kotlinContains("Boilerplate"))
    }

    // ── Edge: empty boilerplate containers are a clean no-op ──────────────────

    @Test("empty Gutenberg containers do not affect real content")
    func emptyGutenbergContainers() throws {
        let html = """
            <body>
              <div id="pg-header"></div>
              <div id="pg-start-separator">   </div>
              <h1>T</h1>
              <p>The only real paragraph.</p>
            </body>
            """

        let r = try parse(html)

        #expect(r.headingTitle.map { scalarsEqual($0, "T") } == true)
        #expect(scalarsEqual(r.mainParagraphs, ["The only real paragraph."]), "\(r.mainParagraphs)")
    }

    // ── Text set in tables (2026-11-04: Czech R.U.R. opened empty, the Greek Iliad showed only notes) ──

    @Test("a play set in a table reads as one paragraph per line, speaker first")
    func playInTable() throws {
        let html = """
            <body><h2>PŘEDEHRA</h2><p>Ústřední kancelář továrny.</p>
            <table>
              <tr><td>Domin</td><td>(slavnostně) A tehdy, slečno, starý Rossum napsal mezi své chemické vzorce tohleto.</td></tr>
              <tr><td>Helena</td><td>Tak dál.</td></tr>
              <tr><td></td><td></td></tr>
              <tr><td>Domin</td><td>Dál? Teď šlo o to, dostat život ze zkumavky ven a zrychlit vývoj.</td></tr>
            </table></body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(allParagraphs(r), [
            "Ústřední kancelář továrny.",
            "Domin — (slavnostně) A tehdy, slečno, starý Rossum napsal mezi své chemické vzorce tohleto.",
            "Helena — Tak dál.",
            "Domin — Dál? Teď šlo o to, dostat život ze zkumavky ven a zrychlit vývoj.",
        ]), "\(allParagraphs(r))")
    }

    @Test("verse set in a table drops its line numbers and stanza dots")
    func verseInTable() throws {
        let html = """
            <body><h2>Α</h2>
            <table>
              <tr><td>Μούσα, τραγούδα το θυμό του ξακουστού Αχιλέα,</td><td></td></tr>
              <tr><td>κι' όλα τα όρνια (του Διός έτσι είχε η γνώμη ορίσει),</td><td>5</td></tr>
              <tr><td>.</td><td></td></tr>
              <tr><td>Πιος τάχα λες τους έβαλε θεός να λογοφέρουν;</td><td></td></tr>
            </table></body>
            """

        let all = allParagraphs(try parse(html))
        #expect(scalarsEqual(all, [
            "Μούσα, τραγούδα το θυμό του ξακουστού Αχιλέα,",
            "κι' όλα τα όρνια (του Διός έτσι είχε η γνώμη ορίσει),",
            "Πιος τάχα λες τους έβαλε θεός να λογοφέρουν;",
        ]), "\(all)")
    }

    @Test("a small table in a book of paragraphs adds nothing, so saved positions keep their paragraphs")
    func smallTableAddsNothing() throws {
        let html = """
            <body><h1>Chapter I</h1>
            <p>A long first paragraph of the story, written in the ordinary way, with plenty of words in it.</p>
            <table><tr><td>Table 1</td><td>12</td></tr></table>
            <p>A second paragraph of the story, also long enough to outweigh the little table above it.</p>
            </body>
            """

        #expect(try parse(html).mainParagraphs.count == 2)
    }

    @Test("a table without a heading, or before it, adds nothing, so no chapter appears or moves")
    func tableWithoutHeadingOrBeforeIt() throws {
        // A headless table file (a contents page) was dropped as empty; read, it would become a new
        // chapter and renumber every chapter after it. Rows before a heading would open one.
        let headless = """
            <body><table><tr><td>Domin</td><td>Slečno Gloryová, to byl ohromný okamžik.</td></tr></table></body>
            """
        #expect(try parse(headless).isEmpty)
        let before = "<body><table><tr><td>Domin</td><td>Slečno Gloryová, to byl ohromný okamžik.</td></tr></table>\n"
            + "            <h2>PŘEDEHRA</h2><table><tr><td>Helena</td><td>Tak dál.</td></tr></table></body>"
        let r = try parse(before)
        #expect(r.preHeadingParagraphs.isEmpty, "\(r.preHeadingParagraphs)")
        #expect(scalarsEqual(r.mainParagraphs, ["Helena — Tak dál."]), "\(r.mainParagraphs)")
    }

    // ── Review (v22): only books whose text really is in tables change ──

    @Test("a contents table bigger than the prose around it adds nothing")
    func contentsTableBiggerThanProse() throws {
        let rows = (1...30).map { "<tr><td><a href=\"#ch\($0)\">Chapter \($0). The adventure of the number \($0)</a></td><td><a href=\"#ch\($0)\">\($0)</a></td></tr>" }.joined()
        let html = "<body><h1>The Book</h1><p>Contents</p><table>\(rows)</table>\n"
            + "            <p>Transcriber's note: spelling has been kept as in the original.</p></body>"
        #expect(try parse(html).mainParagraphs.count == 2)
    }

    @Test("a table that only outweighs the prose a little adds nothing")
    func tableOutweighsProseALittle() throws {
        let rows = (1...6).map { "<tr><td>Year \($0) of the reign</td><td>The harvest failed again and the granaries stood empty</td></tr>" }.joined()
        let prose = "<p>" + String(repeating: "A long paragraph of ordinary prose about the reign and its troubles. ", count: 3) + "</p>"
        let html = "<body><h1>Appendix</h1>\(prose)<table>\(rows)</table>\(prose)</body>"
        #expect(try parse(html).mainParagraphs.count == 2)
    }

    @Test("a table inside a blockquote is not read twice")
    func tableInBlockquoteReadOnce() throws {
        let html = "<body><h2>I</h2><blockquote><table>\n"
            + "            <tr><td>Arma virumque cano, Troiae qui primus ab oris</td></tr>\n"
            + "            <tr><td>Italiam fato profugus Laviniaque venit litora</td></tr></table></blockquote></body>"
        let all = allParagraphs(try parse(html))
        #expect(count(all, containing: "Arma virumque") == 1, "\(all)")
    }

    @Test("a year in the first column is kept, a line number in the last is dropped, a header row is skipped")
    func yearKeptLineNumberDroppedHeaderSkipped() throws {
        let html = "<body><h2>Chronology</h2><table>\n"
            + "            <tr><th>Year</th><th>Event</th></tr>\n"
            + "            <tr><td>1066</td><td>Battle of Hastings, and the end of Anglo-Saxon rule in England</td></tr>\n"
            + "            <tr><td>Domesday Book compiled for the whole of the conquered kingdom</td><td>5</td></tr>\n"
            + "            </table></body>"
        let all = allParagraphs(try parse(html))
        #expect(scalarsEqual(all, [
            "1066 — Battle of Hastings, and the end of Anglo-Saxon rule in England",
            "Domesday Book compiled for the whole of the conquered kingdom",
        ]), "\(all)")
    }

    // ── Tables of contents / lists of plates are not read as text (v25: Gutenberg's illustrated
    // "Alice", ebook 28885 — "PAGE", "To face page" and every contents/plates line were translated) ──

    private static let contentsRows = (1...12).map {
        "<tr><td>\($0).</td><td>Chapter \($0) of the story</td><td><a href=\"#p\($0)\">\($0)</a></td></tr>"
    }.joined()
    private static let platesRows = (1...13).map {
        "<tr><td>Plate caption number \($0) describing a picture</td><td><a href=\"#pl\($0)\">\($0)</a></td></tr>"
    }.joined()

    @Test("a contents table nested inside an outer layout table, and a list-of-plates table, are not read as paragraphs, prose survives")
    func nestedContentsTableAndPlates() throws {
        // Mirrors Alice's real front matter exactly: the contents table is nested inside an outer
        // layout table (one row: a spine image in one cell, the real contents table in the other) —
        // judging the OUTER table's rows would see only 1 own row; the INNER table must be judged on
        // its own 13 rows. (See the Kotlin test for the full history.)
        let html = """
            <body>
              <h1>The Book</h1>
              <p>A short preface paragraph with a little real prose in it, which must survive untouched.</p>
              <h2>CONTENTS</h2>
              <table><tbody><tr><td><img src="spine.jpg"/></td><td>
                <table><tbody>
                  <tr><td> </td><td> </td><td><small>PAGE</small></td></tr>
                  \(Self.contentsRows)
                </tbody></table>
              </td></tr></tbody></table>
              <h2>LIST OF THE PLATES</h2>
              <table><tbody>
                <tr><td> </td><td><i>To face page</i></td></tr>
                \(Self.platesRows)
              </tbody></table>
            </body>
            """

        let all = allParagraphs(try parse(html))

        #expect(!all.contains { $0.kotlinContains("PAGE") }, "\(all)")
        #expect(!all.contains { $0.kotlinContains("To face page") }, "\(all)")
        #expect(!all.contains { $0.kotlinContains("Chapter") && $0.kotlinContains("of the story") }, "\(all)")
        #expect(!all.contains { $0.kotlinContains("Plate caption") }, "\(all)")
        #expect(all.contains { $0.kotlinContains("preface paragraph") }, "\(all)")
    }

    @Test("the same contents and plates tables with no surrounding prose still read nothing from them")
    func contentsAndPlatesWithoutProse() throws {
        let html = """
            <body>
              <h1>The Book</h1>
              <h2>CONTENTS</h2>
              <table><tbody>
                <tr><td> </td><td> </td><td><small>PAGE</small></td></tr>
                \(Self.contentsRows)
              </tbody></table>
              <h2>LIST OF THE PLATES</h2>
              <table><tbody>
                <tr><td> </td><td><i>To face page</i></td></tr>
                \(Self.platesRows)
              </tbody></table>
            </body>
            """

        let all = allParagraphs(try parse(html))

        #expect(!all.contains { $0.kotlinContains("PAGE") }, "\(all)")
        #expect(!all.contains { $0.kotlinContains("To face page") }, "\(all)")
        #expect(!all.contains { $0.kotlinContains("Chapter") && $0.kotlinContains("of the story") }, "\(all)")
        #expect(!all.contains { $0.kotlinContains("Plate caption") }, "\(all)")
    }

    @Test("a play table with one footnote link in ten rows still reads every row")
    func playTableWithOneFootnote() throws {
        // A minority link (a footnote reference) must not make an ordinary dialogue table look like
        // a contents list.
        let rows = (1...10).map { i in
            let footnote = i == 5 ? "<sup><a href=\"#fn1\">1</a></sup>" : ""
            return "<tr><td>Speaker \(i)</td><td>Line of dialogue number \(i) spoken on stage\(footnote)</td></tr>"
        }.joined()
        let html = "<body><h2>Act I</h2><table>\(rows)</table></body>"

        let all = allParagraphs(try parse(html))

        #expect(all.count == 10, "\(all)")
    }

    @Test("uppercase text is never treated as a table header or contents row, nor is an all-caps paragraph dropped")
    func uppercaseTextIsKept() throws {
        let html = """
            <body><h2>PŘEDEHRA</h2>
            <p>THE END.</p>
            <table>
              <tr><td>Domin</td><td>(slavnostně) A tehdy, slečno, starý Rossum napsal mezi své chemické vzorce tohleto.</td></tr>
              <tr><td>HELENA</td><td>WHAT DOES THIS MEAN? I DEMAND AN ANSWER AT ONCE.</td></tr>
            </table></body>
            """

        let all = allParagraphs(try parse(html))

        #expect(all.contains { scalarsEqual($0, "THE END.") }, "\(all)")
        #expect(all.contains { scalarsEqual($0, "HELENA — WHAT DOES THIS MEAN? I DEMAND AN ANSWER AT ONCE.") }, "\(all)")
    }

    // ── Review round 2 (v25): decide contents tables once per document, not once per row/cell ──

    @Test("a play table where every row's line number is an anchor without href still reads every row")
    func anchorsWithoutHrefAreNotLinks() throws {
        // isContentsTable must use isLinkTargetCell (a[href] only), not isLinkCell (any <a>).
        let rows = (1...10).map {
            "<tr><td>Speaker \($0)</td><td>Line of dialogue number \($0) spoken on stage</td><td><a id=\"line\($0)\">\($0)</a></td></tr>"
        }.joined()
        let html = "<body><h2>Act I</h2><table>\(rows)</table></body>"

        let all = allParagraphs(try parse(html))

        #expect(all.count == 10, "\(all)")
    }

    @Test("a table of several thousand rows parses well within a time budget")
    func severalThousandRowsWithinBudget() {
        // Contents tables must be decided ONCE per document (findContentsTables) so this stays
        // linear. Swift: a size ratio instead of Kotlin's absolute 3 s (final review M7) — 4x the
        // rows take about 4x the time when linear, 16x when quadratic; the fastest of 3 runs.
        func html(_ n: Int) -> String {
            let rows = (1...n).map {
                "<tr><td>Speaker \($0)</td><td>Line of dialogue number \($0) spoken on stage during the performance</td></tr>"
            }.joined()
            return "<body><h2>Act I</h2><table>\(rows)</table></body>"
        }
        func fastest(_ n: Int) -> Duration {
            let input = html(n)
            return (0..<3).map { _ in
                ContinuousClock().measure { #expect((try? parse(input).mainParagraphs.count) == n) }
            }.min()!
        }
        let small = fastest(500), large = fastest(2_000)
        #expect(large < small * 8, "500 rows: \(small), 2000 rows: \(large)")
    }

    // ── v26: heading-less chapters that set text in divs, not <p> (Gutenberg's illustrated "Alice",
    // ebook 28885, file …-h-1.htm.xhtml) ──

    @Test("a heading-less chapter files its text divs as paragraphs, and merges a standalone drop cap into the next block")
    func headinglessDivsAndDropCap() throws {
        let html = """
            <body><div class="chapter">CHAPTER I</div>
            <div class="sidenote"><i>Down the Rabbit-Hole</i></div>
            <div class="figleft" style="width: 71px;"><img alt="A" src="images/a.png"/></div><div class="unindent">LICE was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do: once or twice she had peeped into the book her sister was reading, but it had no pictures or conversations in it, "and what is the use of a book," thought Alice, "without pictures or conversations?"</div>
            <p>So she was considering in her own mind (as well as she could, for the hot day made her feel very sleepy and stupid), whether the pleasure of making a daisy-chain would be worth the trouble of getting up and picking the daisies, when suddenly a White Rabbit with pink eyes ran close by her.</p>
            </body>
            """

        let r = try parse(html)

        let alice: String = "ALICE was beginning to get very tired of sitting by her sister on the bank, and of having "
            + "nothing to do: once or twice she had peeped into the book her sister was reading, but it "
            + "had no pictures or conversations in it, \"and what is the use of a book,\" thought Alice, "
            + "\"without pictures or conversations?\""
        let considering: String = "So she was considering in her own mind (as well as she could, for the hot day made her feel "
            + "very sleepy and stupid), whether the pleasure of making a daisy-chain would be worth the "
            + "trouble of getting up and picking the daisies, when suddenly a White Rabbit with pink eyes "
            + "ran close by her."
        let expected = ["CHAPTER I", "Down the Rabbit-Hole", alice, considering]
        #expect(scalarsEqual(r.mainParagraphs, expected), "\(r.mainParagraphs)")
        // The drop cap was merged into the text, not emitted as a picture.
        #expect(r.imageRefs.isEmpty, "\(r.imageRefs)")
    }

    @Test("a caption beside an image in a div is a paragraph of its own")
    func imageDivWithCaptionIsNotAParagraph() throws {
        let html = """
            <body><p>Real paragraph one, long enough to be unambiguous prose.</p>
            <div class="figright"><img src="a.png"/><span class="caption">Caption text here</span></div>
            <p>Real paragraph two, also long enough to be unambiguous prose.</p>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.mainParagraphs, [
            "Real paragraph one, long enough to be unambiguous prose.",
            "Caption text here",
            "Real paragraph two, also long enough to be unambiguous prose.",
        ]), "\(r.mainParagraphs)")
        #expect(r.imageRefs.map(\.anchorParagraph) == [1])
    }

    @Test("an image-only heading-less file is still image-only, not a new chapter")
    func imageOnlyHeadinglessFile() throws {
        let html = """
            <body><div class="figright"><img src="a.png"/><span class="caption">Caption</span></div></body>
            """

        let r = try parse(html)

        #expect(r.isImageOnly, "\(r)")
    }

    @Test("a heading-less chapter of only paragraphs is unchanged")
    func headinglessParagraphsUnchanged() throws {
        let html = """
            <body><p>First paragraph of a heading-less chapter.</p>
            <p>Second paragraph continues the text.</p>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.mainParagraphs, [
            "First paragraph of a heading-less chapter.",
            "Second paragraph continues the text.",
        ]), "\(r.mainParagraphs)")
    }

    @Test("a drop cap that is itself a whole word keeps the space before the next word")
    func wholeWordDropCapKeepsSpace() throws {
        // Alice's real Chapter VIII: the source has three literal spaces before "LARGE".
        let html = """
            <body><div class="chapter">CHAPTER VIII</div>
            <div class="figleft" style="width: 71px;"><img alt="A" src="images/a.png"/></div><div class="unindent">   LARGE rose-tree stood near the entrance of the garden.</div>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.mainParagraphs, ["CHAPTER VIII", "A LARGE rose-tree stood near the entrance of the garden."]), "\(r.mainParagraphs)")
        #expect(r.imageRefs.isEmpty, "\(r)")
    }

    // ── v26: every visible text block is read — later headings, lists, pre, divs with a heading ──

    @Test("every h1 to h6 after the first heading becomes an ordinary paragraph, in order")
    func laterHeadingsAreParagraphs() throws {
        let html = """
            <body><h1>Don Quixote</h1>
            <p>An introductory paragraph.</p>
            <h2>Capítulo I</h2>
            <p>En un lugar de la Mancha.</p>
            <h4>A deep aeolus headline</h4>
            <p>Text after the headline.</p>
            </body>
            """

        let r = try parse(html)

        #expect(r.headingTitle.map { scalarsEqual($0, "Don Quixote") } == true)
        #expect(scalarsEqual(r.mainParagraphs, [
            "An introductory paragraph.",
            "Capítulo I",
            "En un lugar de la Mancha.",
            "A deep aeolus headline",
            "Text after the headline.",
        ]), "\(r.mainParagraphs)")
    }

    @Test("an h4 to h6 anywhere in a heading-less file is read as a paragraph too")
    func h4ToH6InHeadinglessFile() throws {
        let html = """
            <body><h5>A subheading</h5>
            <p>Body text.</p>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.mainParagraphs, ["A subheading", "Body text."]), "\(r.mainParagraphs)")
    }

    @Test("an h4 to h6 before the chapter heading is NOT read when the lead-in has no p at all")
    func h4BeforeHeadingWithoutLeadInP() throws {
        // A lead-in without any <p> was never a chapter, so the new block types must not make one.
        let html = """
            <body><h5>Not a real chapter heading, must not create one</h5>
            <h1>Chapter I</h1>
            <p>Body text.</p>
            </body>
            """

        let r = try parse(html)

        #expect(r.preHeadingParagraphs.isEmpty, "\(r.preHeadingParagraphs)")
        #expect(r.headingTitle.map { scalarsEqual($0, "Chapter I") } == true)
        #expect(scalarsEqual(r.mainParagraphs, ["Body text."]), "\(r.mainParagraphs)")
    }

    @Test("an h4 to h6 before the chapter heading IS read once the lead-in already has a p")
    func h4BeforeHeadingWithLeadInP() throws {
        let html = """
            <body><h5>A real subheading in the lead-in</h5>
            <p>Lead-in text.</p>
            <h1>Chapter I</h1>
            <p>Body text.</p>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.preHeadingParagraphs, ["A real subheading in the lead-in", "Lead-in text."]), "\(r.preHeadingParagraphs)")
        #expect(r.headingTitle.map { scalarsEqual($0, "Chapter I") } == true)
        #expect(scalarsEqual(r.mainParagraphs, ["Body text."]), "\(r.mainParagraphs)")
    }

    @Test("ordinary list items are read as paragraphs, in document order")
    func listItemsAreParagraphs() throws {
        let html = """
            <body><h1>Ulysses</h1>
            <ul>
              <li>First plain list item with real prose in it.</li>
              <li>Second plain list item, also real prose.</li>
            </ul>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.mainParagraphs, [
            "First plain list item with real prose in it.",
            "Second plain list item, also real prose.",
        ]), "\(r.mainParagraphs)")
    }

    @Test("a list where nearly every item is a link to elsewhere is a table of contents and is skipped whole")
    func tocListIsSkipped() throws {
        let rows = (1...12).map { "<li><a href=\"#ch\($0)\">Chapter \($0)</a></li>" }.joined()
        let html = "<body><h1>The Book</h1><p>Preface prose that must survive.</p><ol class=\"toc\">\(rows)</ol></body>"

        let r = try parse(html)

        #expect(scalarsEqual(r.mainParagraphs, ["Preface prose that must survive."]), "\(r.mainParagraphs)")
    }

    @Test("a nested list reads the parent item's own text once, and its nested items separately")
    func nestedList() throws {
        let html = """
            <body><h1>Chapter</h1>
            <ul>
              <li>Outer item own text.
                <ul><li>Inner item one.</li><li>Inner item two.</li></ul>
              </li>
            </ul>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.mainParagraphs, ["Outer item own text.", "Inner item one.", "Inner item two."]), "\(r.mainParagraphs)")
    }

    @Test("a div or section after the chapter heading is read as a paragraph too")
    func divAfterHeading() throws {
        let html = """
            <body><h1>Alice</h1>
            <div class="unindent">A paragraph set in a div after the heading, not a p tag.</div>
            <p>An ordinary paragraph that follows it.</p>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.mainParagraphs, [
            "A paragraph set in a div after the heading, not a p tag.",
            "An ordinary paragraph that follows it.",
        ]), "\(r.mainParagraphs)")
    }

    @Test("a pre block is read as one paragraph, keeping its line breaks")
    func preKeepsLineBreaks() throws {
        let html = "<body><h1>Moby-Dick</h1><pre>   Call me Ishmael.\n   Some years ago--never mind how long precisely--</pre></body>"

        let r = try parse(html)

        #expect(r.mainParagraphs.count == 1)
        #expect(r.mainParagraphs.first?.kotlinContains("\n") == true)
        #expect(r.mainParagraphs.first.map { scalarsEqual($0, "   Call me Ishmael.\n   Some years ago--never mind how long precisely--") } == true, "\(r.mainParagraphs)")
    }

    @Test("a standalone drop cap is merged into the next block even in a file that has a heading")
    func dropCapMergedWithHeading() throws {
        let html = """
            <body><h1>Chapter VIII</h1>
            <div class="figleft" style="width: 71px;"><img alt="A" src="images/a.png"/></div><p>LICE wondered what would happen next.</p>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.mainParagraphs, ["ALICE wondered what would happen next."]), "\(r.mainParagraphs)")
        #expect(r.imageRefs.isEmpty, "\(r.imageRefs)")
    }

    @Test("a list item, pre, or div before the chapter heading is not read either, same as h4-h6")
    func blocksBeforeHeadingNotRead() throws {
        let html = """
            <body><ul><li>A list item before any heading, must not become a chapter.</li></ul>
            <pre>A pre block before any heading, must not become a chapter.</pre>
            <div>A leaf div before any heading, must not become a chapter.</div>
            <h1>Chapter I</h1>
            <p>Body text.</p>
            </body>
            """

        let r = try parse(html)

        #expect(r.preHeadingParagraphs.isEmpty, "\(r.preHeadingParagraphs)")
        #expect(r.headingTitle.map { scalarsEqual($0, "Chapter I") } == true)
        #expect(scalarsEqual(r.mainParagraphs, ["Body text."]), "\(r.mainParagraphs)")
    }

    @Test("nothing is read twice -- a paragraph inside a list item, and a div inside a list item")
    func nothingReadTwiceInListItems() throws {
        let html = """
            <body><h1>Chapter</h1>
            <ul>
              <li><p>A paragraph living inside a list item.</p></li>
              <li><div>A div living inside a list item.</div></li>
            </ul>
            </body>
            """

        let r = try parse(html)

        #expect(count(r.mainParagraphs, containing: "A paragraph living inside a list item.") == 1, "\(r.mainParagraphs)")
        #expect(count(r.mainParagraphs, containing: "A div living inside a list item.") == 1, "\(r.mainParagraphs)")
    }

    // ── v26 fix round: the chapter structure is exactly v25's (12e9c6f) for every file. ──

    private func expectNoChapter(_ html: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let r = try parse(html)
        #expect(r.isEmpty, "v25 read nothing here, so no chapter may appear: \(r)", sourceLocation: sourceLocation)
    }

    private func expectImageOnly(_ html: String, _ images: [String], sourceLocation: SourceLocation = #_sourceLocation) throws {
        let r = try parse(html)
        #expect(r.isImageOnly, "v25 saw an image page here, not a chapter: \(r)", sourceLocation: sourceLocation)
        #expect(scalarsEqual(r.imageRefs.map(\.src), images), "\(r.imageRefs)", sourceLocation: sourceLocation)
    }

    @Test("a heading-less file whose only text is a short div, h4, list, pre or span-wrapped div gains no chapter")
    func headinglessShortBlocksGainNoChapter() throws {
        try expectNoChapter("<body><div class='part'>Part One</div></body>")
        try expectNoChapter("<body><h4>Part One</h4></body>")
        try expectNoChapter("<body><ul><li>To my mother</li><li>To my father</li></ul></body>")
        try expectNoChapter("<body><pre>  *  *  *</pre></body>")
        try expectNoChapter("<body><div><span>This is a long dedication set inside a span in a div</span></div></body>")
    }

    @Test("a MOBI title-page fragment set in font tags inside a div gains no chapter")
    func mobiTitlePageGainsNoChapter() throws {
        try expectNoChapter("<body><div align='center'><font size='+2'>The Title Of The Book</font></div></body>")
    }

    @Test("a heading-less picture page with a caption div stays an image page")
    func pictureWithCaptionStaysImagePage() throws {
        try expectImageOnly("<body><div><img src='a.jpg' alt='Frontispiece'/></div><div class='caption'>She went on.</div></body>", ["a.jpg"])
        try expectImageOnly("<body><img src='a.jpg'/><div><span>This is a long caption of a picture page here</span></div></body>", ["a.jpg"])
    }

    @Test("a drop cap followed by a short div in a heading-less file stays an image page with its image")
    func dropCapAndShortDivStaysImagePage() throws {
        try expectImageOnly("<body><div class='figleft'><img src='a.png' alt='A'/></div><div>LICE was beginning</div></body>", ["a.png"])
    }

    @Test("a file whose heading has no text, followed by only a short div, stays an image page")
    func textlessHeadingStaysImagePage() throws {
        try expectImageOnly("<body><h1><img src='t.png'/></h1><div>Part One</div></body>", ["t.png"])
    }

    @Test("a heading-less contents list of paragraphs in list items still yields its chapter")
    func headinglessContentsListOfParagraphs() throws {
        let r = try parse(
            "<body><ol><li><p><a href='c1.html'>Chapter 1</a></p></li><li><p><a href='c2.html'>Chapter 2</a></p></li></ol></body>"
        )
        #expect(scalarsEqual(r.mainParagraphs, ["Chapter 1", "Chapter 2"]), "\(r.mainParagraphs)")
    }

    @Test("a contents list of paragraphs before the heading still yields the lead-in chapter")
    func contentsListBeforeHeading() throws {
        let r = try parse(
            "<body><ol><li><p><a href='c1.html'>One</a></p></li><li><p><a href='c2.html'>Two</a></p></li></ol><h2>Chapter</h2><p>Text.</p></body>"
        )
        #expect(scalarsEqual(r.preHeadingParagraphs, ["One", "Two"]), "\(r.preHeadingParagraphs)")
        #expect(r.headingTitle.map { scalarsEqual($0, "Chapter") } == true)
        #expect(scalarsEqual(r.mainParagraphs, ["Text."]), "\(r.mainParagraphs)")
    }

    // ── Verse in divs stays where it is (Dracula's "Denn die Todten reiten schnell") ──

    @Test("verse set in poem and stanza divs stays in document order, not moved to the chapter start")
    func verseDivsStayInOrder() throws {
        let html = """
            <body><h2>CHAPTER I</h2>
            <p class="epigraph">An epigraph paragraph keeps going first.</p>
            <p>First paragraph of the chapter.</p>
            <div class="poem"><div class="stanza"><span class="i0">Denn die Todten reiten schnell.<br/></span></div></div>
            <p>The paragraph after the verse.</p>
            </body>
            """

        let r = try parse(html)

        #expect(scalarsEqual(r.epigraphParagraphs, ["An epigraph paragraph keeps going first."]), "\(r.epigraphParagraphs)")
        #expect(scalarsEqual(r.mainParagraphs, [
            "First paragraph of the chapter.",
            "Denn die Todten reiten schnell.",
            "The paragraph after the verse.",
        ]), "\(r.mainParagraphs)")
    }

    // ── Each text is read once ──

    private func expectReadOnce(_ html: String, _ texts: String..., sourceLocation: SourceLocation = #_sourceLocation) throws {
        let all = allParagraphs(try parse(html))
        for t in texts {
            #expect(count(all, containing: t) == 1, "'\(t)' in \(all)", sourceLocation: sourceLocation)
        }
    }

    @Test("a paragraph inside a dd is read once")
    func paragraphInDdReadOnce() throws {
        try expectReadOnce("<body><h2>H</h2><dl><dt>Term</dt><dd><p>Definition text that is long enough</p></dd></dl></body>", "Term", "Definition text")
    }

    @Test("nested dl verse reads each line once")
    func nestedDlReadOnce() throws {
        try expectReadOnce(
            "<body><h2>H</h2><dl><dd>Outer line of verse here<dl><dd>Inner indented line of verse</dd></dl></dd></dl></body>",
            "Outer line of verse here", "Inner indented line of verse"
        )
    }

    @Test("a div inside a table cell of a play read as rows is read once")
    func divInPlayCellReadOnce() throws {
        try expectReadOnce(
            "<body><h2>H</h2><table><tr><td><div>Speaker</div></td><td>A long line spoken by the speaker in the play</td></tr></table></body>",
            "Speaker", "A long line spoken"
        )
    }

    @Test("a table inside a list item is read once")
    func tableInListItemReadOnce() throws {
        try expectReadOnce(
            "<body><h2>H</h2><ul><li><table><tr><td>Alpha cell text long enough</td><td>Beta</td></tr></table></li></ul></body>",
            "Alpha cell text"
        )
    }

    @Test("a paragraph inside a pre is read once")
    func paragraphInPreReadOnce() throws {
        try expectReadOnce("<body><h2>H</h2><pre><p>Para inside pre</p></pre></body>", "Para inside pre")
    }

    // ── A drop cap merges only into text that is actually read ──

    @Test("an ornament initial before the chapter heading keeps its image and is not merged across the heading")
    func ornamentInitialBeforeHeading() throws {
        let r = try parse("<body><div><img src='orn.png' alt='I'/></div><h2>Chapter I</h2><p>Text.</p></body>")

        #expect(r.headingTitle.map { scalarsEqual($0, "Chapter I") } == true)
        #expect(r.preHeadingParagraphs.isEmpty, "\(r.preHeadingParagraphs)")
        #expect(scalarsEqual(r.mainParagraphs, ["Text."]), "\(r.mainParagraphs)")
        #expect(scalarsEqual(r.imageRefs.map(\.src), ["orn.png"]), "\(r.imageRefs)")
    }

    // ── Swift-only: rules no Kotlin test pins (found by mutating the port). Expected: the Android run. ──

    @Test func aPgBoilerplateDivIsRemoved() throws {
        let r = try parse("<body><h1>T</h1><div class='pg-boilerplate'>Boilerplate words</div><p>Body.</p></body>")
        #expect(scalarsEqual(r.mainParagraphs, ["Body."]), "\(r.mainParagraphs)")
    }

    @Test func aParagraphInsideABlockquoteIsReadOnlyAsTheEpigraph() throws {
        let r = try parse("<body><h2>H</h2><blockquote><p>Quote text here</p></blockquote><p>Body.</p></body>")
        #expect(scalarsEqual(r.epigraphParagraphs, ["Quote text here"]), "\(r.epigraphParagraphs)")
        #expect(scalarsEqual(r.mainParagraphs, ["Body."]), "\(r.mainParagraphs)")
    }

    @Test func aDropCapInsideAListItemStaysAPicture() throws {
        let r = try parse("<body><h1>T</h1><ul><li><span><img alt='A' src='a.png'/></span></li></ul><p>LICE was here</p></body>")
        #expect(scalarsEqual(r.mainParagraphs, ["LICE was here"]), "\(r.mainParagraphs)")
        #expect(r.imageRefs == [HtmlChapterExtractor.ImageRef(src: "a.png", anchorParagraph: 0, isAfterHeading: true)])
    }

    @Test func aDropCapAloneInAParagraphStaysAPicture() throws {
        let r = try parse("<body><h1>T</h1><p><img alt='A' src='a.png'/></p><p>LICE was here</p></body>")
        #expect(scalarsEqual(r.mainParagraphs, ["LICE was here"]), "\(r.mainParagraphs)")
        #expect(r.imageRefs == [HtmlChapterExtractor.ImageRef(src: "a.png", anchorParagraph: 0, isAfterHeading: true)])
    }

    @Test func aContentsTableBesideAPlayReadAsRowsAddsNothing() throws {
        let toc = (1...5).map { "<tr><td>Scene \($0) of the act</td><td><a href='#c\($0)'>\($0)</a></td></tr>" }.joined()
        let rows = (1...3).map { "<tr><td>Speaker \($0)</td><td>A long spoken line of the play number \($0), with many words</td></tr>" }.joined()
        let r = try parse("<body><h2>Act</h2><table>\(toc)</table><table>\(rows)</table></body>")
        #expect(scalarsEqual(r.mainParagraphs, (1...3).map { "Speaker \($0) — A long spoken line of the play number \($0), with many words" }), "\(r.mainParagraphs)")
    }

    @Test func aRowHoldingANestedTableIsReadThroughTheNestedRows() throws {
        let rows = (1...6).map { "<tr><td>Speaker \($0)</td><td>A long spoken line of the play number \($0), with many words</td></tr>" }.joined()
        let r = try parse("<body><h2>Act</h2><table>\(rows)<tr><td>Nested</td><td><table><tr><td>Inner cell words</td></tr></table></td></tr></table></body>")
        let expected = (1...6).map { "Speaker \($0) — A long spoken line of the play number \($0), with many words" } + ["Inner cell words"]
        #expect(scalarsEqual(r.mainParagraphs, expected), "\(r.mainParagraphs)")
    }

    @Test func aGlyphAltIsUpToThreeUTF16Units() throws {
        // Review Focus 1: "𠀋𠀋" is 2 Characters but 4 units, so it is an illustration, not a glyph.
        #expect(scalarsEqual(try parse("<body><h1>T</h1><p>Text <img alt='Abc' src='g.png'/>more</p></body>").mainParagraphs, ["Text Abcmore"]))
        #expect(scalarsEqual(try parse("<body><h1>T</h1><p>Text <img alt='𠀋' src='g.png'/>more</p></body>").mainParagraphs, ["Text 𠀋more"]))
        let wide = try parse("<body><h1>T</h1><p>Text <img alt='𠀋𠀋' src='g.png'/>more</p></body>")
        #expect(scalarsEqual(wide.mainParagraphs, ["Text more"]), "\(wide.mainParagraphs)")
        #expect(wide.imageRefs == [HtmlChapterExtractor.ImageRef(src: "g.png", anchorParagraph: 1, isAfterHeading: true)])
    }

    @Test func imagesAfterTheHeadingAreInLegacyLayoutOthersNot() throws {
        // EpubParser keeps an SVG/markup picture only when isAfterHeading is set.
        let r = try parse("<body><img src='lead.png'/><h1>T</h1><p>x</p><img src='after.png'/></body>")
        #expect(r.imageRefs == [
            HtmlChapterExtractor.ImageRef(src: "lead.png", anchorParagraph: 0, isAfterHeading: false),
            HtmlChapterExtractor.ImageRef(src: "after.png", anchorParagraph: 1, isAfterHeading: true),
        ])
        let headingless = try parse("<body><p>Twenty one chars and more</p><img src='hl.png'/></body>")
        #expect(headingless.imageRefs == [HtmlChapterExtractor.ImageRef(src: "hl.png", anchorParagraph: 1, isAfterHeading: false)])
    }

    @Test func aDropCapBeforeTheHeadingFollowedByADivKeepsItsPicture() throws {
        // The lead-in has no <p>, so its div is not read and the initial stays an image.
        let r = try parse("<body><div><img src='orn.png' alt='I'/></div><div>LICE text</div><h2>Chapter I</h2><p>Text.</p></body>")
        #expect(r.preHeadingParagraphs.isEmpty, "\(r.preHeadingParagraphs)")
        #expect(scalarsEqual(r.mainParagraphs, ["Text."]), "\(r.mainParagraphs)")
        #expect(r.imageRefs == [HtmlChapterExtractor.ImageRef(src: "orn.png", anchorParagraph: 0)])
    }

    @Test func anHrInsideAParagraphMakesNoHeadinglessChapter() throws {
        // Jsoup closes the <p> at the <hr>, so "Two words" is bare text: without a heading it is not read.
        #expect(scalarsEqual(try parse("<body><p><hr/>Two words</p><p>x</p></body>").mainParagraphs, ["x"]))
        #expect(scalarsEqual(try parse("<body><h1>T</h1><p>a<b>b<hr/>c</b>d</p></body>").mainParagraphs, ["ab", "cd"]))
        #expect(scalarsEqual(try parse("<body><h1>T</h1><ul><li><p>a<hr>b</p>c</li></ul></body>").mainParagraphs, ["a b c"]))
    }

    @Test func aTextualHrInAnAttributeValueLeavesTheParagraphsAlone() throws {
        // Fix round 2 (the Android run): a `<hr` inside a double-quoted value is attribute text.
        let img = try parse("<body><h1>T</h1><p>One <img alt=\"<hr>\" src=\"a.png\"> two</p><p>Three</p></body>")
        #expect(scalarsEqual(img.mainParagraphs, ["One two", "Three"]), "\(img.mainParagraphs)")
        #expect(img.imageRefs == [HtmlChapterExtractor.ImageRef(src: "a.png", anchorParagraph: 1, isAfterHeading: true)])
        #expect(scalarsEqual(try parse("<body><p title=\"<hr/>\">x</p></body>").mainParagraphs, ["x"]))
        #expect(scalarsEqual(try parse("<body><h1>T</h1><p>a<a href=\"x?<hr>\">l</a>m</p></body>").mainParagraphs, ["alm"]))
        #expect(scalarsEqual(try parse("<body><h1>T</h1><p>a<hr b=\"<hr>\">c</p></body>").mainParagraphs, ["a", "c"]))
    }

    @Test func aPreStartingWithALineFeedThenAnElementHasNoEmptyTextNode() throws {
        // Jsoup's pre has only the span, so the span's leading space is raw whitespace and the drop
        // cap gets its separator.
        let r = try parse("<body><h1>T</h1><div><img alt='A' src='a.png'/></div><pre>\n<span> LICE was here</span></pre></body>")
        #expect(scalarsEqual(r.mainParagraphs, ["A  LICE was here"]), "\(r.mainParagraphs)")
    }

    @Test func ownTextReadsABrAsASpace() throws {
        // v25's heading-less rule takes a div's own text over 20 units: 10 + " " + 10 is 21.
        let r = try parse("<body><div>aaaaaaaaaa<br>bbbbbbbbbb</div></body>")
        #expect(scalarsEqual(r.mainParagraphs, ["aaaaaaaaaa bbbbbbbbbb"]), "\(r.mainParagraphs)")
    }

    // ── Swift-only: Review Focus 2 (whitespace classes). Expected values: a run of the Android code. ──

    @Test func aParagraphOfOnlyNBSPIsNotAParagraph() throws {
        // Jsoup's text() treats NBSP as whitespace and drops it at the edges, so blockText (and
        // v25's rule) see "" and skip the <p> — before Kotlin's trim() is even reached.
        for nbsp in ["&nbsp;", "\u{00A0}\u{00A0}"] {
            let r = try parse("<body><h1>T</h1><p>\(nbsp)</p><p>x</p></body>")
            #expect(scalarsEqual(r.mainParagraphs, ["x"]), "\(r.mainParagraphs)")
        }
        #expect(scalarsEqual(try parse("<body><p>&nbsp;</p><p>Text here.</p></body>").mainParagraphs, ["Text here."]))
        #expect(try parse("<body><p>&nbsp;</p></body>").isEmpty)
    }

    @Test func aPreKeepsNBSPTabsAndInnerBlankLines() throws {
        // preText keeps whitespace as written and trims only the wrapping \n / \r; the line feed
        // right after <pre> is dropped by the HTML parser.
        let r = try parse("<body><h1>T</h1><pre>\n\u{00A0}\tline one\t end\n\n  \u{00A0}line two\u{00A0}\n\n</pre></body>")
        #expect(scalarsEqual(r.mainParagraphs, ["\u{00A0}\tline one\t end\n\n  \u{00A0}line two\u{00A0}"]), "\(r.mainParagraphs)")
        let br = try parse("<body><h1>T</h1><pre>\r\n\ta<br>b\u{00A0}<br/>\n\n</pre></body>")
        #expect(scalarsEqual(br.mainParagraphs, ["\ta\nb\u{00A0}"]), "\(br.mainParagraphs)")
    }

    // ── Swift-only: Review Focus 5 (encodings), through parse(Data) as EPUB chapters are read ──

    @Test func aUTF8BOMIsDropped() throws {
        let withHeading = try HtmlChapterExtractor.parse(Data([0xEF, 0xBB, 0xBF]) + Data("<html><body><h1>T</h1><p>Hello</p></body></html>".utf8))
        #expect(withHeading.headingTitle.map { scalarsEqual($0, "T") } == true)
        #expect(scalarsEqual(withHeading.mainParagraphs, ["Hello"]), "\(withHeading.mainParagraphs)")
        let headingless = try HtmlChapterExtractor.parse(Data([0xEF, 0xBB, 0xBF]) + Data("<p>Hello</p>".utf8))
        #expect(scalarsEqual(headingless.mainParagraphs, ["Hello"]), "\(headingless.mainParagraphs)")
    }

    @Test func invalidUTF8BytesBecomeReplacementCharacters() throws {
        // A lone Latin-1 byte, 0xFF, and a truncated 3-byte sequence each become one U+FFFD.
        var bytes = Data("<body><h1>T</h1><p>caf".utf8)
        bytes.append(contentsOf: [0xE9])
        bytes.append(contentsOf: Data(" x".utf8))
        bytes.append(contentsOf: [0xFF])
        bytes.append(contentsOf: Data("y ".utf8))
        bytes.append(contentsOf: [0xE2, 0x82])
        bytes.append(contentsOf: Data(" z</p></body>".utf8))
        let r = try HtmlChapterExtractor.parse(bytes)
        #expect(scalarsEqual(r.mainParagraphs, ["caf\u{FFFD} x\u{FFFD}y \u{FFFD} z"]), "\(r.mainParagraphs)")
    }

    @Test func aMetaCharsetIsIgnoredTheBytesAreUTF8() throws {
        var bytes = Data("<html><head><meta charset=\"windows-1251\"></head><body><h1>T</h1><p>".utf8)
        bytes.append(contentsOf: [0xD0, 0x9F, 0xD1, 0x80])
        bytes.append(contentsOf: Data("</p></body></html>".utf8))
        #expect(scalarsEqual(try HtmlChapterExtractor.parse(bytes).mainParagraphs, ["Пр"]))
    }

    // ── Swift-only: where SwiftSoup differs from Jsoup (see JsoupCompat). Expected: the Android run. ──

    @Test func anImageOutsideSvgIsAnImgAsInJsoup() throws {
        // Jsoup turns <image> outside <svg> into <img>, so "p img" finds the glyph.
        let glyph = try parse("<body><h1>T</h1><p>Text <image href='c.png' alt='C'/>here and more</p></body>")
        #expect(scalarsEqual(glyph.mainParagraphs, ["Text Chere and more"]), "\(glyph.mainParagraphs)")
        // An unclosed <image> is an empty <img>: the text after it is the div's own text.
        let open = try parse("<body><div><image src='a.png'>Twenty-one characters of text</div></body>")
        #expect(scalarsEqual(open.mainParagraphs, ["Twenty-one characters of text"]), "\(open.mainParagraphs)")
        #expect(open.imageRefs == [HtmlChapterExtractor.ImageRef(src: "a.png", anchorParagraph: 0)])
        // Inside <svg> it stays an SVG <image> (and is still an image).
        let svg = try parse("<body><h1>T</h1><p>One</p><svg><image xlink:href='s.png'/></svg><p>Two</p></body>")
        #expect(scalarsEqual(svg.mainParagraphs, ["One", "Two"]), "\(svg.mainParagraphs)")
        #expect(svg.imageRefs == [HtmlChapterExtractor.ImageRef(src: "s.png", anchorParagraph: 1, isAfterHeading: true)])
    }

    @Test func anImageInSvgContentStaysAnImageUnlessJsoupLeftForeignContent() throws {
        // Jsoup 1.17.2 has SVG/MathML namespaces: <svg><g><image> is an SVG image (no glyph), but
        // under an integration point (desc, mi) or a breakout tag (h2) it is an HTML <img>.
        let g = try parse("<body><h1>T</h1><p>Text <svg><g><image alt='C' href='c.png'/></g></svg>more words</p></body>")
        #expect(scalarsEqual(g.mainParagraphs, ["Text more words"]), "\(g.mainParagraphs)")
        #expect(g.imageRefs == [HtmlChapterExtractor.ImageRef(src: "c.png", anchorParagraph: 1, isAfterHeading: true)])
        for html in [
            "<body><h1>T</h1><p>Text <svg><desc><image alt='C' href='c.png'/></desc></svg>more words</p></body>",
            "<body><h1>T</h1><p>Text <math><mi><image alt='C' href='c.png'/></mi></math>more words</p></body>",
        ] {
            let r = try parse(html)
            #expect(scalarsEqual(r.mainParagraphs, ["Text C more words"]), "\(r.mainParagraphs)")
            #expect(r.imageRefs.isEmpty, "\(r.imageRefs)")
        }
    }

    @Test func anXmlDeclarationStillMeansTheHtmlParser() throws {
        // SwiftSoup.parse would switch to its XML parser and nest the unclosed <p>s.
        let r = try parse("<?xml version=\"1.0\" encoding=\"utf-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body><h1>T</h1><p>One<p>Two</p></body></html>")
        #expect(scalarsEqual(r.mainParagraphs, ["One", "Two"]), "\(r.mainParagraphs)")
    }

    @Test func aBlockFollowedByInlineContentIsSeparatedByASpace() throws {
        let r = try parse("<body><h1>T</h1><dl><dd><p>Inner</p>tail text</dd></dl><ul><li><div>Div</div><span>span</span></li></ul></body>")
        #expect(scalarsEqual(r.mainParagraphs, ["Inner tail text", "Div span"]), "\(r.mainParagraphs)")
    }

    @Test func zeroWidthSpaceAndSoftHyphenAreDroppedFromText() throws {
        let r = try parse("<body><h1>T</h1><p>zero\u{200B}width soft\u{00AD}hyphen a \u{200B} b</p></body>")
        #expect(scalarsEqual(r.mainParagraphs, ["zerowidth softhyphen a b"]), "\(r.mainParagraphs)")
        let own = try parse("<body><div>\u{00A0}Twenty-one characters\u{00A0} here\u{200B}<br>x</div></body>")
        #expect(scalarsEqual(own.mainParagraphs, ["Twenty-one characters here x"]), "\(own.mainParagraphs)")
    }

    @Test func theLineFeedAfterPreIsNotLeadingWhitespaceForADropCap() throws {
        let r = try parse("<body><h1>T</h1><div><img alt='A' src='a.png'/></div><pre>\nLICE was here</pre></body>")
        #expect(scalarsEqual(r.mainParagraphs, ["ALICE was here"]), "\(r.mainParagraphs)")
    }

    @Test func aFramesetDocumentIsEmpty() throws {
        #expect(try parse("<html><frameset><frame src='a.html'></frameset></html>").isEmpty)
    }
}
