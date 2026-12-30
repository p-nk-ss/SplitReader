package com.example.splitreader.domain.parser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.system.measureTimeMillis

/**
 * Guards the reader's "trim the beginning" behaviour: Project Gutenberg source/license boilerplate
 * is stripped, but the actual opening of the book must never be lost or over-trimmed. Pure JVM —
 * [HtmlChapterExtractor] runs on Jsoup with no Android dependency.
 */
class HtmlChapterExtractorTest {

    private fun allParagraphs(r: HtmlChapterExtractor.Result): List<String> =
        r.preHeadingParagraphs + r.epigraphParagraphs + r.mainParagraphs

    // ── Concern #1/#2: Gutenberg boilerplate removed, real opening kept ────────

    @Test
    fun `strips Project Gutenberg boilerplate but keeps the first real paragraph`() {
        val html = """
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
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals("Chapter I", r.headingTitle)
        assertEquals(
            listOf(
                "It was the best of times, it was the worst of times.",
                "The second real paragraph of the story.",
            ),
            r.mainParagraphs,
        )
        // The opening of the book is the FIRST main paragraph — not lost, not shifted.
        assertEquals("It was the best of times, it was the worst of times.", r.mainParagraphs.first())
        // No boilerplate leaked into any bucket.
        val joined = allParagraphs(r).joinToString("\n")
        assertFalse(joined.contains("Project Gutenberg"))
        assertFalse(joined.contains("for the use of anyone"))
        assertFalse(joined.contains("license", ignoreCase = true))
    }

    // ── No-op on non-Gutenberg content ────────────────────────────────────────

    @Test
    fun `leaves non-Gutenberg html untouched`() {
        val html = """
            <body>
              <h2>Глава 1</h2>
              <p>Первый абзац книги.</p>
              <p>Второй абзац книги.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals("Глава 1", r.headingTitle)
        assertEquals(listOf("Первый абзац книги.", "Второй абзац книги."), r.mainParagraphs)
        assertEquals("Первый абзац книги.", r.mainParagraphs.first())
    }

    // ── Anti-over-trim: trimming is structural (by container), not by text ─────

    @Test
    fun `keeps real content that merely mentions Project Gutenberg in its text`() {
        // A paragraph that *names* Project Gutenberg but is NOT inside a pg-* container must survive:
        // over-eager text-based stripping would wrongly delete the book's opening.
        val html = """
            <body>
              <h1>Preface</h1>
              <p>This edition was produced from Project Gutenberg sources, yet it is real prose.</p>
              <p>The story proper begins right here.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(2, r.mainParagraphs.size)
        assertTrue(r.mainParagraphs.first().contains("Project Gutenberg sources"))
    }

    @Test
    fun `keeps content in pg-like classes that are not the known boilerplate containers`() {
        // div.pgwide / id="pgepubid00001" are real-content wrappers in some PG epubs; the selectors
        // only target the specific boilerplate ids/classes, so this content must remain.
        val html = """
            <body>
              <h1>Chapter One</h1>
              <div class="pgwide"><p>A wide table caption that is genuine content.</p></div>
              <p id="pgepubid00001">An anchored opening paragraph.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        val joined = allParagraphs(r).joinToString("\n")
        assertTrue(joined.contains("genuine content"))
        assertTrue(joined.contains("An anchored opening paragraph."))
    }

    // ── Headless lead-in (content before the first heading) is preserved ──────

    @Test
    fun `preserves content that appears before the first heading after stripping boilerplate`() {
        val html = """
            <body>
              <section id="pg-header"><p>Boilerplate to remove.</p></section>
              <p>A headless lead-in paragraph that opens the book before any heading.</p>
              <h1>Chapter One</h1>
              <p>Body text follows.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertTrue(
            "pre-heading opening must be retained",
            r.preHeadingParagraphs.any { it.contains("headless lead-in") },
        )
        assertFalse(allParagraphs(r).joinToString("\n").contains("Boilerplate"))
    }

    // ── Edge: empty boilerplate containers are a clean no-op ──────────────────

    @Test
    fun `empty Gutenberg containers do not affect real content`() {
        val html = """
            <body>
              <div id="pg-header"></div>
              <div id="pg-start-separator">   </div>
              <h1>T</h1>
              <p>The only real paragraph.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals("T", r.headingTitle)
        assertEquals(listOf("The only real paragraph."), r.mainParagraphs)
    }

    // ── Text set in tables (2026-11-04: Czech R.U.R. opened empty, the Greek Iliad showed only notes) ──

    @Test
    fun `a play set in a table reads as one paragraph per line, speaker first`() {
        val html = """
            <body><h2>PŘEDEHRA</h2><p>Ústřední kancelář továrny.</p>
            <table>
              <tr><td>Domin</td><td>(slavnostně) A tehdy, slečno, starý Rossum napsal mezi své chemické vzorce tohleto.</td></tr>
              <tr><td>Helena</td><td>Tak dál.</td></tr>
              <tr><td></td><td></td></tr>
              <tr><td>Domin</td><td>Dál? Teď šlo o to, dostat život ze zkumavky ven a zrychlit vývoj.</td></tr>
            </table></body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(
            listOf(
                "Ústřední kancelář továrny.",
                "Domin — (slavnostně) A tehdy, slečno, starý Rossum napsal mezi své chemické vzorce tohleto.",
                "Helena — Tak dál.",
                "Domin — Dál? Teď šlo o to, dostat život ze zkumavky ven a zrychlit vývoj.",
            ),
            allParagraphs(r),
        )
    }

    @Test
    fun `verse set in a table drops its line numbers and stanza dots`() {
        val html = """
            <body><h2>Α</h2>
            <table>
              <tr><td>Μούσα, τραγούδα το θυμό του ξακουστού Αχιλέα,</td><td></td></tr>
              <tr><td>κι' όλα τα όρνια (του Διός έτσι είχε η γνώμη ορίσει),</td><td>5</td></tr>
              <tr><td>.</td><td></td></tr>
              <tr><td>Πιος τάχα λες τους έβαλε θεός να λογοφέρουν;</td><td></td></tr>
            </table></body>
        """.trimIndent()

        assertEquals(
            listOf(
                "Μούσα, τραγούδα το θυμό του ξακουστού Αχιλέα,",
                "κι' όλα τα όρνια (του Διός έτσι είχε η γνώμη ορίσει),",
                "Πιος τάχα λες τους έβαλε θεός να λογοφέρουν;",
            ),
            allParagraphs(HtmlChapterExtractor.parse(html)),
        )
    }

    @Test
    fun `a small table in a book of paragraphs adds nothing, so saved positions keep their paragraphs`() {
        val html = """
            <body><h1>Chapter I</h1>
            <p>A long first paragraph of the story, written in the ordinary way, with plenty of words in it.</p>
            <table><tr><td>Table 1</td><td>12</td></tr></table>
            <p>A second paragraph of the story, also long enough to outweigh the little table above it.</p>
            </body>
        """.trimIndent()

        assertEquals(2, HtmlChapterExtractor.parse(html).mainParagraphs.size)
    }

    @Test
    fun `a table without a heading, or before it, adds nothing, so no chapter appears or moves`() {
        // A headless table file (a contents page) was dropped as empty; read, it would become a new
        // chapter and renumber every chapter after it. Rows before a heading would open one.
        val headless = """<body><table><tr><td>Domin</td><td>Slečno Gloryová, to byl ohromný okamžik.</td></tr></table></body>"""
        assertTrue(HtmlChapterExtractor.parse(headless).isEmpty)
        val before = """<body><table><tr><td>Domin</td><td>Slečno Gloryová, to byl ohromný okamžik.</td></tr></table>
            <h2>PŘEDEHRA</h2><table><tr><td>Helena</td><td>Tak dál.</td></tr></table></body>"""
        val r = HtmlChapterExtractor.parse(before)
        assertEquals(emptyList<String>(), r.preHeadingParagraphs)
        assertEquals(listOf("Helena — Tak dál."), r.mainParagraphs)
    }

    // ── Review (v22): only books whose text really is in tables change ──

    @Test
    fun `a contents table bigger than the prose around it adds nothing`() {
        val rows = (1..30).joinToString("") { "<tr><td><a href=\"#ch$it\">Chapter $it. The adventure of the number $it</a></td><td><a href=\"#ch$it\">$it</a></td></tr>" }
        val html = """<body><h1>The Book</h1><p>Contents</p><table>$rows</table>
            <p>Transcriber's note: spelling has been kept as in the original.</p></body>"""
        assertEquals(2, HtmlChapterExtractor.parse(html).mainParagraphs.size)
    }

    @Test
    fun `a table that only outweighs the prose a little adds nothing`() {
        val rows = (1..6).joinToString("") { "<tr><td>Year $it of the reign</td><td>The harvest failed again and the granaries stood empty</td></tr>" }
        val prose = "<p>" + "A long paragraph of ordinary prose about the reign and its troubles. ".repeat(3) + "</p>"
        val html = "<body><h1>Appendix</h1>$prose<table>$rows</table>$prose</body>"
        assertEquals(2, HtmlChapterExtractor.parse(html).mainParagraphs.size)
    }

    @Test
    fun `a table inside a blockquote is not read twice`() {
        val html = """<body><h2>I</h2><blockquote><table>
            <tr><td>Arma virumque cano, Troiae qui primus ab oris</td></tr>
            <tr><td>Italiam fato profugus Laviniaque venit litora</td></tr></table></blockquote></body>"""
        val all = allParagraphs(HtmlChapterExtractor.parse(html))
        assertEquals("$all", 1, all.count { "Arma virumque" in it })
    }

    @Test
    fun `a year in the first column is kept, a line number in the last is dropped, a header row is skipped`() {
        val html = """<body><h2>Chronology</h2><table>
            <tr><th>Year</th><th>Event</th></tr>
            <tr><td>1066</td><td>Battle of Hastings, and the end of Anglo-Saxon rule in England</td></tr>
            <tr><td>Domesday Book compiled for the whole of the conquered kingdom</td><td>5</td></tr>
            </table></body>"""
        assertEquals(
            listOf(
                "1066 — Battle of Hastings, and the end of Anglo-Saxon rule in England",
                "Domesday Book compiled for the whole of the conquered kingdom",
            ),
            allParagraphs(HtmlChapterExtractor.parse(html)),
        )
    }

    // ── Tables of contents / lists of plates are not read as text (v25: Gutenberg's illustrated
    // "Alice", ebook 28885 — "PAGE", "To face page" and every contents/plates line were translated) ──

    @Test
    fun `a contents table nested inside an outer layout table, and a list-of-plates table, are not read as paragraphs, prose survives`() {
        // Mirrors Alice's real front matter exactly: the contents table is nested inside an outer
        // layout table (one row: a spine image in one cell, the real contents table in the other) —
        // the structure that makes isContentsTable's "own rows only" rule (tr.closest("table") ==
        // this table) matter: judging the OUTER table's rows would see only 1 own row (holding the
        // nested table) and never reach 80%; the INNER table must be judged on its own 13 rows.
        //
        // This must fail on main 7f00ed6's logic (pre-v25, no isContentsTable at all) for the same
        // reason the non-nested case does: rowText there only skips a row when ALL its cells are
        // blank or "nothing but a link" (isLinkCell); the header row ("PAGE"/"To face page") has one
        // non-blank, non-link cell, so it reads as a paragraph, and every contents/plates data row
        // reads as "<numeral> — <title>" once its trailing page-link cell is dropped as a line
        // number. Nesting the table inside an outer one changes nothing about that: the outer row
        // holding the nested table is already skipped by the pre-existing `tr.selectFirst("p, table")
        // != null` check in rowText, so the bug is exactly the inner table's rows, nested or not.
        val contentsRows = (1..12).joinToString("") {
            "<tr><td>$it.</td><td>Chapter $it of the story</td><td><a href=\"#p$it\">$it</a></td></tr>"
        }
        val platesRows = (1..13).joinToString("") {
            "<tr><td>Plate caption number $it describing a picture</td><td><a href=\"#pl$it\">$it</a></td></tr>"
        }
        val html = """
            <body>
              <h1>The Book</h1>
              <p>A short preface paragraph with a little real prose in it, which must survive untouched.</p>
              <h2>CONTENTS</h2>
              <table><tbody><tr><td><img src="spine.jpg"/></td><td>
                <table><tbody>
                  <tr><td> </td><td> </td><td><small>PAGE</small></td></tr>
                  $contentsRows
                </tbody></table>
              </td></tr></tbody></table>
              <h2>LIST OF THE PLATES</h2>
              <table><tbody>
                <tr><td> </td><td><i>To face page</i></td></tr>
                $platesRows
              </tbody></table>
            </body>
        """.trimIndent()

        val all = allParagraphs(HtmlChapterExtractor.parse(html))

        assertTrue("$all", all.none { it.contains("PAGE") })
        assertTrue("$all", all.none { it.contains("To face page") })
        assertTrue("$all", all.none { it.contains("Chapter") && it.contains("of the story") })
        assertTrue("$all", all.none { it.contains("Plate caption") })
        assertTrue("$all", all.any { it.contains("preface paragraph") })
    }

    @Test
    fun `the same contents and plates tables with no surrounding prose still read nothing from them`() {
        val contentsRows = (1..12).joinToString("") {
            "<tr><td>$it.</td><td>Chapter $it of the story</td><td><a href=\"#p$it\">$it</a></td></tr>"
        }
        val platesRows = (1..13).joinToString("") {
            "<tr><td>Plate caption number $it describing a picture</td><td><a href=\"#pl$it\">$it</a></td></tr>"
        }
        val html = """
            <body>
              <h1>The Book</h1>
              <h2>CONTENTS</h2>
              <table><tbody>
                <tr><td> </td><td> </td><td><small>PAGE</small></td></tr>
                $contentsRows
              </tbody></table>
              <h2>LIST OF THE PLATES</h2>
              <table><tbody>
                <tr><td> </td><td><i>To face page</i></td></tr>
                $platesRows
              </tbody></table>
            </body>
        """.trimIndent()

        val all = allParagraphs(HtmlChapterExtractor.parse(html))

        assertTrue("$all", all.none { it.contains("PAGE") })
        assertTrue("$all", all.none { it.contains("To face page") })
        assertTrue("$all", all.none { it.contains("Chapter") && it.contains("of the story") })
        assertTrue("$all", all.none { it.contains("Plate caption") })
    }

    @Test
    fun `a play table with one footnote link in ten rows still reads every row`() {
        // A minority link (a footnote reference) must not make an ordinary dialogue table look like
        // a contents list: isLinkCell requires (nearly) the whole cell to be link text, which a cell
        // of real dialogue plus a small footnote anchor never satisfies.
        val rows = (1..10).joinToString("") {
            val footnote = if (it == 5) """<sup><a href="#fn1">1</a></sup>""" else ""
            "<tr><td>Speaker $it</td><td>Line of dialogue number $it spoken on stage$footnote</td></tr>"
        }
        val html = "<body><h2>Act I</h2><table>$rows</table></body>"

        val all = allParagraphs(HtmlChapterExtractor.parse(html))

        assertEquals(10, all.size)
    }

    @Test
    fun `uppercase text is never treated as a table header or contents row, nor is an all-caps paragraph dropped`() {
        val html = """
            <body><h2>PŘEDEHRA</h2>
            <p>THE END.</p>
            <table>
              <tr><td>Domin</td><td>(slavnostně) A tehdy, slečno, starý Rossum napsal mezi své chemické vzorce tohleto.</td></tr>
              <tr><td>HELENA</td><td>WHAT DOES THIS MEAN? I DEMAND AN ANSWER AT ONCE.</td></tr>
            </table></body>
        """.trimIndent()

        val all = allParagraphs(HtmlChapterExtractor.parse(html))

        assertTrue("$all", all.any { it == "THE END." })
        assertTrue("$all", all.any { it == "HELENA — WHAT DOES THIS MEAN? I DEMAND AN ANSWER AT ONCE." })
    }

    // ── Review round 2 (v25): decide contents tables once per document, not once per row/cell ──

    @Test
    fun `a play table where every row's line number is an anchor without href still reads every row`() {
        // Some books wrap a line number in <a id="lineN"> purely for cross-referencing — no href, so
        // it is not a hyperlink to another page. isContentsTable must use isLinkTargetCell (a[href]
        // only), not isLinkCell (any <a>): isLinkCell would see the whole last cell's text as "link"
        // text (the anchor has visible text "N") in every one of these 10 rows, score 100%, and wrongly
        // classify this ordinary dialogue table as a table of contents — dropping all 10 rows.
        val rows = (1..10).joinToString("") {
            "<tr><td>Speaker $it</td><td>Line of dialogue number $it spoken on stage</td><td><a id=\"line$it\">$it</a></td></tr>"
        }
        val html = "<body><h2>Act I</h2><table>$rows</table></body>"

        val all = allParagraphs(HtmlChapterExtractor.parse(html))

        assertEquals("$all", 10, all.size)
    }

    @Test
    fun `a table of several thousand rows parses well within a time budget`() {
        // isContentsTable does an O(rows-in-that-table) scan; calling it from inside rowText (once
        // per row) or readsTables (once per cell) — as the first v25 commit did — made parsing
        // quadratic in the row count. Measured on the real fixtures: Gutenberg's Czech R.U.R. (1,798
        // <tr>) went from 83 ms to 13.2 s, and the Greek Iliad (13,989 <tr>) from 145 ms to ~11
        // minutes, for identical output. Contents tables must be decided ONCE per document
        // (findContentsTables) so this stays linear: 4,000 rows well under a generous 3 s budget.
        val rows = (1..4000).joinToString("") {
            "<tr><td>Speaker $it</td><td>Line of dialogue number $it spoken on stage during the performance</td></tr>"
        }
        val html = "<body><h2>Act I</h2><table>$rows</table></body>"

        var size = -1
        val elapsedMs = measureTimeMillis { size = HtmlChapterExtractor.parse(html).mainParagraphs.size }

        assertEquals(4000, size)
        assertTrue("parsing 4000 table rows took ${elapsedMs}ms, expected well under 3000ms", elapsedMs < 3000)
    }

    // ── v26: heading-less chapters that set text in divs, not <p> (Gutenberg's illustrated "Alice",
    // ebook 28885, file …-h-1.htm.xhtml — the opening paragraph and "CHAPTER I" / "Down the
    // Rabbit-Hole" were dropped entirely, and the drop-cap "A" showed as a stray picture) ──

    @Test
    fun `a heading-less chapter files its text divs as paragraphs, and merges a standalone drop cap into the next block`() {
        // Mirrors the real file's opening exactly: a title div, a subtitle div (text wrapped in
        // <i>), a div holding ONLY the drop-cap image (no other content), then the div that
        // continues the sentence the drop cap started, then an ordinary <p>.
        val html = """
            <body><div class="chapter">CHAPTER I</div>
            <div class="sidenote"><i>Down the Rabbit-Hole</i></div>
            <div class="figleft" style="width: 71px;"><img alt="A" src="images/a.png"/></div><div class="unindent">LICE was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do: once or twice she had peeped into the book her sister was reading, but it had no pictures or conversations in it, "and what is the use of a book," thought Alice, "without pictures or conversations?"</div>
            <p>So she was considering in her own mind (as well as she could, for the hot day made her feel very sleepy and stupid), whether the pleasure of making a daisy-chain would be worth the trouble of getting up and picking the daisies, when suddenly a White Rabbit with pink eyes ran close by her.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(
            listOf(
                "CHAPTER I",
                "Down the Rabbit-Hole",
                "ALICE was beginning to get very tired of sitting by her sister on the bank, and of having " +
                    "nothing to do: once or twice she had peeped into the book her sister was reading, but it " +
                    "had no pictures or conversations in it, \"and what is the use of a book,\" thought Alice, " +
                    "\"without pictures or conversations?\"",
                "So she was considering in her own mind (as well as she could, for the hot day made her feel " +
                    "very sleepy and stupid), whether the pleasure of making a daisy-chain would be worth the " +
                    "trouble of getting up and picking the daisies, when suddenly a White Rabbit with pink eyes " +
                    "ran close by her.",
            ),
            r.mainParagraphs,
        )
        // The drop cap was merged into the text, not emitted as a picture.
        assertTrue("${r.imageRefs}", r.imageRefs.isEmpty())
    }

    @Test
    fun `a caption beside a picture is text of a chapter, but makes none`() {
        val plate = HtmlChapterExtractor.parse("""<body><div class="figright"><img src="a.png"/><span class="caption">Caption text here</span></div></body>""")
        assertTrue("a page of plates stays one: a chapter more would renumber the rest", plate.isImageOnly)
        val html = """
            <body><p>Real paragraph one, long enough to be unambiguous prose.</p>
            <div class="figright"><img src="a.png"/><span class="caption">Caption text here</span></div>
            <p>Real paragraph two, also long enough to be unambiguous prose.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(
            listOf("Real paragraph one, long enough to be unambiguous prose.", "Caption text here", "Real paragraph two, also long enough to be unambiguous prose."),
            r.mainParagraphs,
        )
        assertEquals(listOf(1), r.imageRefs.map { it.anchorParagraph })
        assertEquals(listOf(0, 2), (0 until r.earlier.count).map { r.earlier.moves!!.paragraphNow(it) })
    }

    private fun texts(html: String) = HtmlChapterExtractor.parse("<body>$html</body>").let { it.epigraphParagraphs + it.mainParagraphs }

    @Test
    fun `bare text is a paragraph up to the next block or two breaks`() {
        assertEquals(
            listOf("one two three", "four", "five", "p", "six", "seven"),
            texts("<h1>T</h1>one <i>two</i><br/>three<br/> <br/>four<hr/>five<p>p</p>six<div><p> </p>seven</div>"),
        )
        assertEquals("two breaks inside markup", listOf("a", "b", "c"), texts("<h1>T</h1><font>a<br/><br/>b</font><br/><br/>c"))
        assertEquals("a block inside markup", listOf("a", "p", "b"), texts("<h1>T</h1><span>a<p>p</p>b</span>"))
        val whole = HtmlChapterExtractor.parse("<body><h1>T</h1>nothing but<br/>bare text</body>")
        assertEquals(listOf("nothing but bare text"), whole.mainParagraphs)
        assertEquals("it had none", 0, whole.earlier.count)
        for (tag in listOf("section", "article", "aside", "main", "header", "footer", "center", "address", "figure", "figcaption")) {
            assertEquals(tag, listOf("p", "bare", "q"), texts("<h1>T</h1><p>p</p><$tag>bare<p>q</p></$tag>"))
        }
    }

    @Test
    fun `a comment and any blank between two breaks leave them a pair`() {
        for (between in listOf(" ", "<!-- c -->", "&nbsp;", "\n<!-- c --> &nbsp;<!-- d -->\u3000")) {
            assertEquals(between, listOf("a", "b"), texts("<h1>T</h1>a<br/>$between<br/>b"))
            assertEquals("in a figure without a heading: $between", listOf("p", "a", "b"), texts("<p>p</p><figure><img src='a'/><span>a<br/>$between<br/>b</span></figure>"))
        }
        assertEquals("a text between them", listOf("a - b"), texts("<h1>T</h1>a<br/>-<br/>b"))
    }

    @Test
    fun `a long bare text is a paragraph per line, a short one stays whole`() {
        // 142 lines of six letters, a space after each, and the last.
        fun lines(n: Int, last: String) = List(n) { "line %d".format(it % 10) } + last
        val verse = lines(142, "abcdef")
        assertEquals(1000, verse.joinToString(" ").length)
        assertEquals("1000 long", listOf(verse.joinToString(" ")), texts("<h1>T</h1>" + verse.joinToString("<br/>")))
        val prose = lines(142, "abcdefg")
        assertEquals("1001 long", prose, texts("<h1>T</h1>" + prose.joinToString("<br/>")))
        assertEquals("between two breaks in a row", listOf(verse.joinToString(" "), "a b") + prose, texts("<h1>T</h1>" + verse.joinToString("<br/>") + "<br/><br/>a<br/>b<br/><br/>" + prose.joinToString("<br/>")))
        assertEquals("all in one element", prose, texts("<h1>T</h1><font>" + prose.joinToString("<br/>") + "</font>"))
        val long = "word ".repeat(200) + "end"
        assertEquals("a break inside markup cuts nothing but the line", listOf("$long one", "two three", "* * *", "4"), texts("<h1>T</h1>$long <i>one<br/>two</i> three<br/>* * *<br/> &nbsp;<b>4</b>"))
        assertEquals("a number of a page is no line", listOf(long, "a b"), texts("<h1>T</h1>$long<br/><span class='pagenum'>7<br/>8</span><br/>a <span class='pagenum'>9<br/></span>b"))
        assertEquals("text read whole is not bare", listOf("$long a b", "$long c", "$long d"), texts("<h1>T</h1><div>$long a<br/>b</div><p>$long<br/>c</p><blockquote>$long<br/>d</blockquote>").sorted())
        assertEquals("a caption without a heading", listOf("p", long, "a"), texts("<p>p</p><figure>$long<br/>a</figure>"))
    }

    @Test
    fun `pictures between the lines of a long bare text stay there`() {
        val long = "word ".repeat(200) + "end"
        val r = HtmlChapterExtractor.parse("<body><h1>T</h1><font><img src='a'/>$long<br/><img src='b'/>x<br/>y<img src='c'/></font></body>")
        assertEquals(listOf(long, "x", "y"), r.mainParagraphs)
        assertEquals(listOf("a" to 0, "b" to 1, "c" to 3), r.imageRefs.map { it.src to it.anchorParagraph })
    }

    /** Read in time that grows with the size of the document, however deep it is: what grew faster took minutes or worse. */
    private fun assertReadInAMoment(expected: List<String>, html: String) {
        val started = System.nanoTime()
        val read = texts(html)
        val ms = (System.nanoTime() - started) / 1_000_000
        println("bare text of ${html.length} characters, ${html.take(30)}...: $ms ms")
        assertEquals(expected.size, read.size)
        assertEquals(expected, read)
        assertTrue("it took $ms ms", ms < 2_000)
    }

    private val manyLines = List(20_000) { "line number $it" }

    @Test(timeout = 30_000)
    fun `twenty thousand lines are read in a moment`() =
        assertReadInAMoment(manyLines, "<h1>T</h1>" + manyLines.joinToString("<br/>"))

    @Test(timeout = 30_000)
    fun `lines that each open a tag nobody closes are read in a moment`() {
        val lines = manyLines.take(4_000)
        assertReadInAMoment(lines, "<h1>T</h1>" + lines.joinToString("") { "<font>$it<br>" })
    }

    @Test(timeout = 30_000)
    fun `lines that each open an unknown tag are read in a moment`() =
        assertReadInAMoment(manyLines, "<h1>T</h1>" + manyLines.joinToString("") { "<o:p>$it<br>" })

    @Test(timeout = 30_000)
    fun `lines in a deep nest are read in a moment`() =
        assertReadInAMoment(manyLines, "<h1>T</h1>" + "<b>".repeat(500) + manyLines.joinToString("<br>"))

    @Test(timeout = 30_000)
    fun `pairs of breaks and pictures in a deep nest are read in a moment`() {
        assertReadInAMoment(manyLines, "<h1>T</h1>" + manyLines.joinToString("") { "<o:p>$it<br><br>" })
        assertReadInAMoment(manyLines, "<h1>T</h1>" + manyLines.joinToString("") { "<o:p><img src='a'>$it<br><img src='b'>" })
        val figure = "<p>p</p><figure>" + manyLines.joinToString("") { "<o:p>$it<br>" } + "</figure>"
        assertReadInAMoment(listOf("p") + manyLines, figure)
    }

    @Test
    fun `the spaces of a line are those of its text in the document`() {
        val long = "word ".repeat(200) + "end"
        fun line(html: String) = texts("<h1>T</h1>$long<br/>$html").drop(1)
        assertEquals("unknown tags", listOf("ab cd", "e"), line("a<o:p>b</o:p> <o:p>c</o:p>d<br/><o:p>e</o:p>"))
        assertEquals("what is a block to jsoup only", listOf("a b c", "a bc d"), line("a<video>b</video>c<br/>a<video><i>b</i></video><o:p>c</o:p> d"))
        assertEquals("a page mark after one", listOf("a b c"), line("a<video>b</video><i class='pagenum'>9</i>c"))
        assertEquals("a text that keeps its blanks", listOf("a  b c"), line("<textarea>a  b</textarea>  c"))
        assertEquals("blanks", listOf("a b c", "d"), line(" a\n\t b&nbsp;&nbsp;c&#173;&#8203; <br/>&nbsp;d&nbsp;"))
    }

    @Test
    fun `what is read already is not read again as bare text`() {
        val div = "<div>line<br/><br/>line <aside>aside</aside><hr/>end</div>"
        assertEquals(listOf("line line aside end"), texts("<h1>T</h1>$div"))
        assertEquals("a quote without a paragraph is one", listOf("a b"), texts("<h1>T</h1><blockquote>a<br/><br/>b</blockquote>"))
        assertEquals("to the letter", listOf("a b c d e"), texts("<h1>T</h1><blockquote><pre>a</pre>b<br/>c<hr/>d<h4></h4><b>e</b></blockquote>"))
        for ((after, now) in listOf("<st1:place>London</st1:place> is far" to "HeadLondon is far", "<b>London</b> is far" to "Head London is far", "<!-- c -->London" to "HeadLondon")) {
            assertEquals("the spaces of version 32", listOf(now), texts("<h1>T</h1><blockquote><h4>Head</h4>$after</blockquote>"))
        }
        assertEquals(listOf("item text"), texts("<h1>T</h1><ul> <li>item <div>text<hr/></div></li></ul>"))
        assertEquals("cells stay as they were", listOf("p", "b"), texts("<h1>T</h1><p>p</p><table><caption>c</caption><tr><td>a<div>b</div></td></tr></table>"))
        assertEquals("a file without a heading", listOf("p", "x y"), texts("<p>p</p><div>x<br/><br/><figcaption>y</figcaption></div>"))
    }

    @Test
    fun `numbers, links and page marks are not bare text`() {
        assertEquals(
            listOf("p"),
            texts("""<h1>T</h1><div>12<p>p</p>* * *</div><a href="#a">Back</a> | <i><a href="#b">Next</a></i><hr/><nav>Contents</nav><a href="#c"><hr/>c</a>"""),
        )
        assertEquals("a link in a text is text", listOf("See chapter one."), texts("""<h1>T</h1>See <a href="#1">chapter one</a>."""))
        assertEquals("an anchor is no link", listOf("one"), texts("""<h1>T</h1><a id="x">one</a><hr/>"""))
        for (mark in listOf("epub:type='pagebreak'", "role='doc-pagebreak'", "class='x pagenum'", "class='PageNo'", "class='page-number'")) {
            assertEquals(mark, listOf("one two"), texts("<h1>T</h1><span $mark>Page 1</span><hr/>one <span $mark>Page 2</span>two<hr/><div $mark>Page 3<hr/>x<img src='a'/></div>"))
        }
    }

    @Test
    fun `pictures at either end of a bare text stay there`() {
        val r = HtmlChapterExtractor.parse("""<body><h1>T</h1><div><img src="a"/> <span>caption</span><br/><img src="b"/></div><figure>c<img src="c"/></figure></body>""")
        assertEquals(listOf("caption", "c"), r.mainParagraphs)
        assertEquals(listOf("a" to 0, "b" to 1, "c" to 2), r.imageRefs.map { it.src to it.anchorParagraph })
        val drawing = "<svg><text>drawn</text></svg>"
        assertEquals("words in a drawing", listOf("one two"), texts("<h1>T</h1>${drawing}one${drawing}two$drawing<hr/>$drawing"))
    }

    @Test
    fun `a file without a heading gets its captions, not its other bare text`() {
        assertEquals(
            listOf("p", "cap", "fig", "beside", "q"),
            texts("""<b>On every page</b><p>p</p><div><img src="a"/>cap</div><figure><img src="b"/><figcaption>fig</figcaption></figure><blockquote><img src="c"/>beside</blockquote><div>bare<p>q</p></div><img src="d"/>"""),
        )
        assertEquals("beside a picture and a block", listOf("q"), texts("""<div><img src="a"/>bare<p>q</p></div>"""))
        assertEquals("bare text alone made no chapter", emptyList<String>(), texts("bare text of a page<br/><br/>without a block"))
    }

    @Test
    fun `bare text in a quote stands where the quote has it, and moves nothing`() {
        val r = HtmlChapterExtractor.parse("<body><h1>T</h1><blockquote>a<p>b</p>c</blockquote>d<blockquote><p>e</p></blockquote><p>f</p></body>")
        assertEquals(listOf("a", "b", "c"), r.epigraphParagraphs)
        assertEquals(listOf("d", "e", "f"), r.mainParagraphs)
        val moves = r.earlier.moves!!
        assertEquals(listOf(1, 4, 5), (0 until r.earlier.count).map(moves::paragraphNow))
        assertEquals("only new text is before it", listOf(false, false, false), (0..2).map(moves::isMovedQuote))
    }

    @Test
    fun `a quote now read with what is around it is part of a bigger paragraph`() {
        fun parts(html: String) = HtmlChapterExtractor.parse("<body><h1>T</h1>$html</body>").earlier
            .let { e -> (0 until e.count).map { e.moves?.isPartOfBigger(it) == true } }
        assertEquals("the quote, then the item", listOf(true, false), parts("<ul><li>item<blockquote>q</blockquote></li></ul>"))
        assertEquals("nothing else in it", listOf(false, false), parts("<ul><li><blockquote><p>q</p></blockquote></li></ul>"))
        assertEquals("an initial", listOf(true, false), parts("""<div><img src="a" alt="A"/></div><ul><li><blockquote>q</blockquote></li></ul>"""))
        assertEquals("in an item that is new itself", listOf(true, false), parts("<blockquote><ul><li>item<p>q</p></li></ul><p>r</p></blockquote>"))
        assertEquals("both read in their places", listOf(false, false, false), parts("<blockquote><p>q</p><blockquote><p>r</p></blockquote></blockquote>").take(3))
    }

    @Test
    fun `bare text before the heading is read where there was a lead-in, and moves it`() {
        val r = HtmlChapterExtractor.parse("<body>bare<p>lead-in</p><h1>T</h1><p>p</p></body>")
        assertEquals(listOf("bare", "lead-in"), r.preHeadingParagraphs)
        assertEquals(listOf(1), (0 until r.earlierLeadIn.count).map(r.earlierLeadIn.moves!!::paragraphNow))
        val none = HtmlChapterExtractor.parse("<body>bare<h1>T</h1><p>p</p></body>")
        assertEquals(emptyList<String>(), none.preHeadingParagraphs)
    }

    @Test
    fun `the tag of the mark in a book is no text`() {
        assertEquals(listOf("a b"), texts("<h1>T</h1><p>a <keygen/>b</p>"))
        assertEquals(listOf("p"), texts("<p>p</p><keygen/><div><img src='a'/></div>"))
    }

    @Test
    fun `an initial passes over bare text to the paragraph it was read with`() {
        assertEquals(listOf("by the author", "ALICE was"), texts("""<h1>T</h1><div><img src="a" alt="A"/></div>by the author<p>LICE was</p>"""))
    }

    @Test
    fun `bare text counts against the memory of the tree`() {
        val html = "<body><h1>T</h1>" + "a<hr>".repeat(1000) + "</body>"
        val weight = com.example.splitreader.domain.parser.util.MarkupBudget.markupWeight(html.length) { html[it].code }
        fun parse(limit: Long) = HtmlChapterExtractor.parse(html, com.example.splitreader.domain.parser.util.MarkupBudget(limit, held = 0).also { it.beforeTree(html) })
        assertEquals(1000, parse(weight).mainParagraphs.size)
        org.junit.Assert.assertThrows(com.example.splitreader.domain.parser.util.BookTooLargeException::class.java) { parse(weight / 2 + 1000) }
    }

    @Test
    fun `an image-only heading-less file is still image-only, not a new chapter`() {
        val html = """<body><div class="figright"><img src="a.png"/><span class="caption">Caption</span></div></body>"""

        val r = HtmlChapterExtractor.parse(html)

        assertTrue("$r", r.isImageOnly)
    }

    @Test
    fun `a heading-less chapter of only paragraphs is unchanged`() {
        val html = """
            <body><p>First paragraph of a heading-less chapter.</p>
            <p>Second paragraph continues the text.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(
            listOf("First paragraph of a heading-less chapter.", "Second paragraph continues the text."),
            r.mainParagraphs,
        )
    }

    @Test
    fun `a drop cap that is itself a whole word keeps the space before the next word`() {
        // Alice's real Chapter VIII: the drop cap "A" is the complete word "A" (not the start of a
        // longer word like "ALICE"), and the source has three literal spaces before "LARGE" —
        // Element.text() normalizes (discards) that leading whitespace entirely, so naively
        // concatenating alt + next.text() would wrongly produce "ALARGE".
        val html = """
            <body><div class="chapter">CHAPTER VIII</div>
            <div class="figleft" style="width: 71px;"><img alt="A" src="images/a.png"/></div><div class="unindent">   LARGE rose-tree stood near the entrance of the garden.</div>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(
            listOf("CHAPTER VIII", "A LARGE rose-tree stood near the entrance of the garden."),
            r.mainParagraphs,
        )
        assertTrue("$r", r.imageRefs.isEmpty())
    }

    // ── v26: every visible text block is read — later headings, lists, pre, divs with a heading
    // (audit of 67 real books: 450 visible text blocks silently dropped in 21 books) ──

    @Test
    fun `every h1 to h6 after the first heading becomes an ordinary paragraph, in order`() {
        val html = """
            <body><h1>Don Quixote</h1>
            <p>An introductory paragraph.</p>
            <h2>Capítulo I</h2>
            <p>En un lugar de la Mancha.</p>
            <h4>A deep aeolus headline</h4>
            <p>Text after the headline.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals("Don Quixote", r.headingTitle)
        assertEquals(
            listOf(
                "An introductory paragraph.",
                "Capítulo I",
                "En un lugar de la Mancha.",
                "A deep aeolus headline",
                "Text after the headline.",
            ),
            r.mainParagraphs,
        )
    }

    @Test
    fun `an h4 to h6 anywhere in a heading-less file is read as a paragraph too`() {
        val html = """
            <body><h5>A subheading</h5>
            <p>Body text.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(listOf("A subheading", "Body text."), r.mainParagraphs)
    }

    @Test
    fun `an h4 to h6 before the chapter heading is NOT read when the lead-in has no p at all`() {
        // EpubParser turns any non-empty preHeadingParagraphs into a brand-new chapter, so when the
        // lead-in (content before the chapter heading) has no <p> at all -- meaning EpubParser was
        // NOT already going to create a chapter for it -- the new block types must not create one
        // either. Gutenberg's own "other editions of this ebook" notice is an h4 OUTSIDE any of the
        // known boilerplate containers, right before a real book's title heading
        // (alice-illustrated.epub, ebook 28885) -- reading it here would silently add a chapter and
        // renumber every chapter after it.
        val html = """
            <body><h5>Not a real chapter heading, must not create one</h5>
            <h1>Chapter I</h1>
            <p>Body text.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(emptyList<String>(), r.preHeadingParagraphs)
        assertEquals("Chapter I", r.headingTitle)
        assertEquals(listOf("Body text."), r.mainParagraphs)
    }

    @Test
    fun `an h4 to h6 before the chapter heading IS read once the lead-in already has a p`() {
        // When the lead-in already has a real <p> (anywhere in it, even AFTER this h5), EpubParser
        // was already going to turn it into its own chapter -- so reading the h5 too only adds
        // another paragraph to a chapter that exists either way (allowed: paragraph indices inside
        // a chapter may shift). Mirrors a real case: Gutenberg's illustrated "Alice" repeats a
        // chapter's closing lines (set in divs) before the NEXT chapter's own heading in the same
        // file, alongside <p>-based lead-in text.
        val html = """
            <body><h5>A real subheading in the lead-in</h5>
            <p>Lead-in text.</p>
            <h1>Chapter I</h1>
            <p>Body text.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(listOf("A real subheading in the lead-in", "Lead-in text."), r.preHeadingParagraphs)
        assertEquals("Chapter I", r.headingTitle)
        assertEquals(listOf("Body text."), r.mainParagraphs)
    }

    @Test
    fun `ordinary list items are read as paragraphs, in document order`() {
        val html = """
            <body><h1>Ulysses</h1>
            <ul>
              <li>First plain list item with real prose in it.</li>
              <li>Second plain list item, also real prose.</li>
            </ul>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(
            listOf("First plain list item with real prose in it.", "Second plain list item, also real prose."),
            r.mainParagraphs,
        )
    }

    @Test
    fun `a list where nearly every item is a link to elsewhere is a table of contents and is skipped whole`() {
        val rows = (1..12).joinToString("") { "<li><a href=\"#ch$it\">Chapter $it</a></li>" }
        val html = """<body><h1>The Book</h1><p>Preface prose that must survive.</p><ol class="toc">$rows</ol></body>"""

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(listOf("Preface prose that must survive."), r.mainParagraphs)
    }

    @Test
    fun `a nested list reads the parent item's own text once, and its nested items separately`() {
        val html = """
            <body><h1>Chapter</h1>
            <ul>
              <li>Outer item own text.
                <ul><li>Inner item one.</li><li>Inner item two.</li></ul>
              </li>
            </ul>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(listOf("Outer item own text.", "Inner item one.", "Inner item two."), r.mainParagraphs)
    }

    @Test
    fun `a div or section after the chapter heading is read as a paragraph too`() {
        val html = """
            <body><h1>Alice</h1>
            <div class="unindent">A paragraph set in a div after the heading, not a p tag.</div>
            <p>An ordinary paragraph that follows it.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(
            listOf("A paragraph set in a div after the heading, not a p tag.", "An ordinary paragraph that follows it."),
            r.mainParagraphs,
        )
    }

    @Test
    fun `a pre block is read as one paragraph, keeping its line breaks`() {
        // Not a triple-quoted/trimIndent literal: trimIndent would strip the ASCII-art-style leading
        // spaces on the <pre> content's second line along with the markup's own indentation.
        val html = "<body><h1>Moby-Dick</h1><pre>   Call me Ishmael.\n   Some years ago--never mind how long precisely--</pre></body>"

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(1, r.mainParagraphs.size)
        assertTrue(r.mainParagraphs[0].contains("\n"))
        assertEquals(
            "   Call me Ishmael.\n   Some years ago--never mind how long precisely--",
            r.mainParagraphs[0],
        )
    }

    @Test
    fun `a standalone drop cap is merged into the next block even in a file that has a heading`() {
        val html = """
            <body><h1>Chapter VIII</h1>
            <div class="figleft" style="width: 71px;"><img alt="A" src="images/a.png"/></div><p>LICE wondered what would happen next.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(listOf("ALICE wondered what would happen next."), r.mainParagraphs)
        assertTrue("${r.imageRefs}", r.imageRefs.isEmpty())
    }

    @Test
    fun `a list item, pre, or div before the chapter heading is not read either, same as h4-h6`() {
        val html = """
            <body><ul><li>A list item before any heading, must not become a chapter.</li></ul>
            <pre>A pre block before any heading, must not become a chapter.</pre>
            <div>A leaf div before any heading, must not become a chapter.</div>
            <h1>Chapter I</h1>
            <p>Body text.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(emptyList<String>(), r.preHeadingParagraphs)
        assertEquals("Chapter I", r.headingTitle)
        assertEquals(listOf("Body text."), r.mainParagraphs)
    }

    @Test
    fun `nothing is read twice -- a paragraph inside a list item, and a div inside a list item`() {
        val html = """
            <body><h1>Chapter</h1>
            <ul>
              <li><p>A paragraph living inside a list item.</p></li>
              <li><div>A div living inside a list item.</div></li>
            </ul>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(1, r.mainParagraphs.count { it.contains("A paragraph living inside a list item.") })
        assertEquals(1, r.mainParagraphs.count { it.contains("A div living inside a list item.") })
    }

    // ── v26 fix round: the chapter structure is exactly v25's (12e9c6f) for every file. Whether a
    // file yields a chapter (heading-less), an image-only page, or a lead-in chapter is decided by
    // whether v25 found text there -- never by the new block types. ──

    private fun assertNoChapter(html: String) {
        val r = HtmlChapterExtractor.parse(html)
        assertTrue("v25 read nothing here, so no chapter may appear: $r", r.isEmpty)
    }

    private fun assertImageOnly(html: String, images: List<String>) {
        val r = HtmlChapterExtractor.parse(html)
        assertTrue("v25 saw an image page here, not a chapter: $r", r.isImageOnly)
        assertEquals(images, r.imageRefs.map { it.src })
    }

    @Test
    fun `a heading-less file whose only text is a short div, h4, list, pre or span-wrapped div gains no chapter`() {
        assertNoChapter("<body><div class='part'>Part One</div></body>")
        assertNoChapter("<body><h4>Part One</h4></body>")
        assertNoChapter("<body><ul><li>To my mother</li><li>To my father</li></ul></body>")
        assertNoChapter("<body><pre>  *  *  *</pre></body>")
        assertNoChapter("<body><div><span>This is a long dedication set inside a span in a div</span></div></body>")
    }

    @Test
    fun `a MOBI title-page fragment set in font tags inside a div gains no chapter`() {
        assertNoChapter("<body><div align='center'><font size='+2'>The Title Of The Book</font></div></body>")
    }

    @Test
    fun `a heading-less picture page with a caption div stays an image page`() {
        assertImageOnly("<body><div><img src='a.jpg' alt='Frontispiece'/></div><div class='caption'>She went on.</div></body>", listOf("a.jpg"))
        assertImageOnly("<body><img src='a.jpg'/><div><span>This is a long caption of a picture page here</span></div></body>", listOf("a.jpg"))
    }

    @Test
    fun `a drop cap followed by a short div in a heading-less file stays an image page with its image`() {
        assertImageOnly("<body><div class='figleft'><img src='a.png' alt='A'/></div><div>LICE was beginning</div></body>", listOf("a.png"))
    }

    @Test
    fun `a file whose heading has no text, followed by only a short div, stays an image page`() {
        assertImageOnly("<body><h1><img src='t.png'/></h1><div>Part One</div></body>", listOf("t.png"))
    }

    @Test
    fun `a heading-less contents list of paragraphs in list items still yields its chapter`() {
        val r = HtmlChapterExtractor.parse(
            "<body><ol><li><p><a href='c1.html'>Chapter 1</a></p></li><li><p><a href='c2.html'>Chapter 2</a></p></li></ol></body>",
        )
        assertEquals(listOf("Chapter 1", "Chapter 2"), r.mainParagraphs)
    }

    @Test
    fun `a contents list of paragraphs before the heading still yields the lead-in chapter`() {
        val r = HtmlChapterExtractor.parse(
            "<body><ol><li><p><a href='c1.html'>One</a></p></li><li><p><a href='c2.html'>Two</a></p></li></ol><h2>Chapter</h2><p>Text.</p></body>",
        )
        assertEquals(listOf("One", "Two"), r.preHeadingParagraphs)
        assertEquals("Chapter", r.headingTitle)
        assertEquals(listOf("Text."), r.mainParagraphs)
    }

    // ── Verse in divs stays where it is (Dracula's "Denn die Todten reiten schnell") ──

    @Test
    fun `verse set in poem and stanza divs stays in document order, not moved to the chapter start`() {
        val html = """
            <body><h2>CHAPTER I</h2>
            <p class="epigraph">An epigraph paragraph keeps going first.</p>
            <p>First paragraph of the chapter.</p>
            <div class="poem"><div class="stanza"><span class="i0">Denn die Todten reiten schnell.<br/></span></div></div>
            <p>The paragraph after the verse.</p>
            </body>
        """.trimIndent()

        val r = HtmlChapterExtractor.parse(html)

        assertEquals(listOf("An epigraph paragraph keeps going first."), r.epigraphParagraphs)
        assertEquals(
            listOf("First paragraph of the chapter.", "Denn die Todten reiten schnell.", "The paragraph after the verse."),
            r.mainParagraphs,
        )
    }

    // ── Each text is read once ──

    private fun assertReadOnce(html: String, vararg texts: String) {
        val all = allParagraphs(HtmlChapterExtractor.parse(html))
        for (t in texts) assertEquals("'$t' in $all", 1, all.count { it.contains(t) })
    }

    @Test
    fun `a paragraph inside a dd is read once`() {
        assertReadOnce("<body><h2>H</h2><dl><dt>Term</dt><dd><p>Definition text that is long enough</p></dd></dl></body>", "Term", "Definition text")
    }

    @Test
    fun `nested dl verse reads each line once`() {
        assertReadOnce(
            "<body><h2>H</h2><dl><dd>Outer line of verse here<dl><dd>Inner indented line of verse</dd></dl></dd></dl></body>",
            "Outer line of verse here", "Inner indented line of verse",
        )
    }

    @Test
    fun `a div inside a table cell of a play read as rows is read once`() {
        assertReadOnce(
            "<body><h2>H</h2><table><tr><td><div>Speaker</div></td><td>A long line spoken by the speaker in the play</td></tr></table></body>",
            "Speaker", "A long line spoken",
        )
    }

    @Test
    fun `a table inside a list item is read once`() {
        assertReadOnce(
            "<body><h2>H</h2><ul><li><table><tr><td>Alpha cell text long enough</td><td>Beta</td></tr></table></li></ul></body>",
            "Alpha cell text",
        )
    }

    @Test
    fun `a paragraph inside a pre is read once`() {
        assertReadOnce("<body><h2>H</h2><pre><p>Para inside pre</p></pre></body>", "Para inside pre")
    }

    // ── A drop cap merges only into text that is actually read ──

    @Test
    fun `an ornament initial before the chapter heading keeps its image and is not merged across the heading`() {
        val r = HtmlChapterExtractor.parse("<body><div><img src='orn.png' alt='I'/></div><h2>Chapter I</h2><p>Text.</p></body>")

        assertEquals("Chapter I", r.headingTitle)
        assertEquals(emptyList<String>(), r.preHeadingParagraphs)
        assertEquals(listOf("Text."), r.mainParagraphs)
        assertEquals(listOf("orn.png"), r.imageRefs.map { it.src })
    }

    // ── D1: quotes and verse stay where the book has them, each read once ──

    private fun epigraphAndMain(body: String): Pair<List<String>, List<String>> =
        HtmlChapterExtractor.parse("<body>$body</body>").let { it.epigraphParagraphs to it.mainParagraphs }

    @Test
    fun `a quote right under the heading is the chapter's epigraph`() {
        assertEquals(listOf("letter") to listOf("one", "two"), epigraphAndMain("<h2>T</h2><blockquote><p>letter</p></blockquote><p>one</p><p>two</p>"))
    }

    @Test
    fun `a quote, verse or an italic paragraph in the middle of a chapter stays there`() {
        for (quote in listOf(
            "<blockquote><p>letter</p></blockquote>", "<blockquote>letter</blockquote>",
            "<p style=\"font-style: italic\">letter</p>", "<p class=\"cite\">letter</p>", "<div class=\"poem\"><p>letter</p></div>",
        )) {
            assertEquals(quote, emptyList<String>() to listOf("one", "letter", "two"), epigraphAndMain("<h2>T</h2><p>one</p>$quote<p>two</p>"))
        }
    }

    @Test
    fun `only the quotes that open the chapter are its epigraph, the later ones stay in place`() {
        assertEquals(
            listOf("q1", "q2", "v1") to listOf("one", "q3", "two", "v2"),
            epigraphAndMain(
                "<h2>T</h2><blockquote><p>q1</p><p>q2</p></blockquote><p class=\"verse\">v1</p><p>one</p>" +
                    "<blockquote><p>q3</p></blockquote><p>two</p><p class=\"verse\">v2</p>",
            ),
        )
    }

    @Test
    fun `whatever text comes first ends the epigraph, a picture does not`() {
        val quote = "<blockquote><p>q</p></blockquote>"
        val table = "<table><tr><td>A cell of quite some length</td><td>b</td></tr></table>"
        for ((first, text) in listOf(
            "<ul><li>x</li></ul>" to "x", "<h4>x</h4>" to "x", "<h2>x</h2>" to "x", "<div>x</div>" to "x", "<div>x</div><div>y</div>" to "x",
            "<pre>x</pre>" to "x", "<dl><dt>x</dt></dl>" to "x", table to "A cell of quite some length — b",
            "<div><img src=\"d.png\" alt=\"X\"/></div><p>yz</p>" to "Xyz", // a drop cap
        )) {
            val (epigraph, main) = epigraphAndMain("<h2>T</h2>$first$quote")
            assertEquals(first, emptyList<String>(), epigraph)
            assertEquals(first, text to "q", main.first() to main.last())
        }
        assertEquals(listOf("q") to listOf("one"), epigraphAndMain("<h2>T</h2><div><img src=\"p.png\" alt=\"a plate\"/></div>$quote<p>one</p>"))
    }

    @Test
    fun `a chapter of nothing but quotes is all epigraph`() {
        assertEquals(
            listOf("a", "b", "c") to emptyList<String>(),
            epigraphAndMain("<h2>T</h2><blockquote><p>a</p></blockquote><blockquote>b</blockquote><p class=\"poem\">c</p>"),
        )
    }

    @Test
    fun `a quote inside a quote is read once, in its place`() {
        assertEquals(listOf("a", "b", "c") to listOf("one"), epigraphAndMain("<h2>T</h2><blockquote><p>a</p><blockquote><p>b</p></blockquote><p>c</p></blockquote><p>one</p>"))
        assertEquals(
            emptyList<String>() to listOf("one", "a", "b", "c", "two"),
            epigraphAndMain("<h2>T</h2><p>one</p><blockquote><p>a</p><blockquote><blockquote><p>b</p></blockquote></blockquote><p>c</p></blockquote><p>two</p>"),
        )
    }

    @Test
    fun `a quote without paragraphs loses nothing, whatever is around it`() {
        // Straight in one that has paragraphs, in one that has none, beside one that has, in a paragraph of one.
        assertEquals(listOf("a", "b") to listOf("one"), epigraphAndMain("<h2>T</h2><blockquote><p>a</p><blockquote>b</blockquote></blockquote><p>one</p>"))
        assertEquals(listOf("a b") to listOf("one"), epigraphAndMain("<h2>T</h2><blockquote>a <blockquote>b</blockquote></blockquote><p>one</p>"))
        assertEquals(
            listOf("a", "b") to listOf("one"),
            epigraphAndMain("<h2>T</h2><blockquote><blockquote>a</blockquote><blockquote><p>b</p></blockquote></blockquote><p>one</p>"),
        )
        assertEquals(
            listOf("a b", "c") to listOf("one"),
            epigraphAndMain("<h2>T</h2><blockquote><p>a <object><blockquote>b</blockquote></object></p><p>c</p></blockquote><p>one</p>"),
        )
        assertEquals(listOf("a") to listOf("one"), epigraphAndMain("<h2>T</h2><blockquote><p> </p>a</blockquote><p>one</p>"))
    }

    @Test
    fun `a quote inside a block that is read whole is read with that block only`() {
        assertEquals(emptyList<String>() to listOf("x a b", "one"), epigraphAndMain("<h2>T</h2><ul><li>x <blockquote><p>a</p> <p>b</p></blockquote></li></ul><p>one</p>"))
        assertEquals(emptyList<String>() to listOf("t", "x a"), epigraphAndMain("<h2>T</h2><dl><dt>t</dt><dd>x <blockquote>a</blockquote></dd></dl>"))
        val row = "<table><tr><td>A speaker with a long line</td><td><blockquote>a line</blockquote></td></tr></table>"
        assertEquals(emptyList<String>() to listOf("A speaker with a long line — a line"), epigraphAndMain("<h2>T</h2>$row"))
    }

    @Test
    fun `a quote inside a block that leaves it out is still read`() {
        // A contents list is skipped; a list's own quote is no item's; a number that ends a row is dropped.
        val toc = "<ul><li><a href=\"#1\">One</a></li><li><a href=\"#2\">Two</a></li><li><a href=\"#3\">Three</a></li>" +
            "<li><a href=\"#4\">Four</a></li><li>x <blockquote><p>q</p></blockquote></li></ul>"
        assertEquals(listOf("q") to listOf("one"), epigraphAndMain("<h2>T</h2>$toc<p>one</p>"))
        assertEquals(emptyList<String>() to listOf("x", "q", "one"), epigraphAndMain("<h2>T</h2><ul><li>x<ul><blockquote>q</blockquote></ul></li></ul><p>one</p>"))
        val row = "<table><tr><td>A speaker with a long line</td><td><blockquote>12</blockquote></td></tr></table>"
        assertEquals(emptyList<String>() to listOf("A speaker with a long line", "12"), epigraphAndMain("<h2>T</h2>$row"))
    }

    @Test
    fun `a quote around the heading does not hide the quotes after the heading`() {
        assertEquals(
            listOf("q") to emptyList<String>(),
            epigraphAndMain("<blockquote><h2>T</h2><blockquote><p>q</p></blockquote></blockquote>"),
        )
    }

    @Test
    fun `pictures keep their place among quotes and text`() {
        val r = HtmlChapterExtractor.parse(
            "<body><img src=\"0\"/><h2>T</h2><img src=\"1\"/><blockquote><p>q1</p><img src=\"2\"/><p>q2</p></blockquote><img src=\"3\"/><p>one</p>" +
                "<img src=\"4\"/><blockquote>q3</blockquote><img src=\"5\"/><p>two</p><img src=\"6\"/></body>",
        )
        assertEquals(listOf("q1", "q2", "one", "q3", "two"), r.epigraphParagraphs + r.mainParagraphs)
        assertEquals(listOf("0" to 0, "1" to 0, "2" to 1, "3" to 2, "4" to 3, "5" to 4, "6" to 5), r.imageRefs.map { it.src to it.anchorParagraph })
    }

    @Test
    fun `the paragraphs of a contents list under a heading without text keep their order too`() {
        // v26 skips the list, so the chapter stands by v25's paragraphs.
        val item = { cls: String, t: String -> "<li><p$cls><a href=\"#$t\">$t</a></p></li>" }
        val r = HtmlChapterExtractor.parse(
            "<body><h1><img src=\"t\"/></h1><ul>${item(" class=\"quote\"", "zero")}${item("", "one")}<img src=\"p\"/>${item(" class=\"quote\"", "two")}${item("", "three")}</ul></body>",
        )
        assertEquals(listOf("zero") to listOf("one", "two", "three"), r.epigraphParagraphs to r.mainParagraphs)
        assertEquals(listOf("t" to 0, "p" to 2), r.imageRefs.map { it.src to it.anchorParagraph })
    }

    @Test
    fun `an initial in front of a quote stays a picture, as before`() {
        for (quote in listOf("<blockquote><p>lice was</p></blockquote>", "<blockquote>lice was</blockquote>")) {
            val r = HtmlChapterExtractor.parse("<body><h2>T</h2><div><img src=\"a.png\" alt=\"A\"/></div>$quote<p>one</p></body>")
            assertEquals(quote, listOf("lice was") to listOf("one"), r.epigraphParagraphs to r.mainParagraphs)
            assertEquals(quote, listOf("a.png" to 0), r.imageRefs.map { it.src to it.anchorParagraph })
        }
    }

    @Test
    fun `a quote with a list in an item is read by itself, the item leaves lists out`() {
        assertEquals(
            emptyList<String>() to listOf("a", "b c", "d"),
            epigraphAndMain("<h2>T</h2><ul><li>a<blockquote><ul><li>b</li><li>c</li></ul></blockquote></li></ul><p>d</p>"),
        )
        assertEquals(
            emptyList<String>() to listOf("a", "b c"),
            epigraphAndMain("<h2>T</h2><dl><dt>a</dt><dd><blockquote><dl><dt>b</dt><dd>c</dd></dl></blockquote></dd></dl>"),
        )
    }

    @Test
    fun `a quote after the heading is not left to an item that began before it`() {
        val r = HtmlChapterExtractor.parse("<body><p>lead-in</p><ul><li>a<h2>T</h2><blockquote>q</blockquote></li></ul><p>one</p></body>")
        assertEquals(listOf("q") to listOf("one"), r.epigraphParagraphs to r.mainParagraphs)
    }

    @Test
    fun `lists, pre and the other blocks of a quote with paragraphs are read in their places`() {
        assertEquals(
            listOf("p1", "a", "b", "p2", "x\n y", "Head", "div", "t", "d", "p3") to listOf("one", "p4", "c with p", "two"),
            epigraphAndMain(
                "<h2>T</h2><blockquote><p>p1</p><ul><li>a<ul><li>b</li></ul></li></ul><p>p2</p><pre>x\n y</pre><h4>Head</h4><div>div</div>" +
                    "<dl><dt>t</dt><dd>d</dd></dl><p>p3</p></blockquote><p>one</p><blockquote><p>p4</p><ol><li>c <p>with p</p></li></ol></blockquote><p>two</p>",
            ),
        )
        // A list of links is no more text in a quote than outside one.
        assertEquals(
            listOf("p1") to listOf("one"),
            epigraphAndMain("<h2>T</h2><blockquote><p>p1</p><ul><li><a href=\"#1\">a</a></li><li><a href=\"#2\">b</a></li></ul></blockquote><p>one</p>"),
        )
    }

    @Test
    fun `the rows of a quote with paragraphs are read where rows are`() {
        val rows = (1..6).joinToString("") { "<tr><td>speaker $it</td><td>a long line of the play</td></tr>" }
        val (_, main) = epigraphAndMain("<h2>T</h2><table>$rows</table><blockquote><p>p</p><table><tr><td>who</td><td>what</td></tr></table></blockquote>")
        assertEquals(listOf("p", "who — what"), main.drop(6))
    }

    @Test
    fun `a quote around the heading is read, before it only where there is a lead-in`() {
        val quote = "<blockquote><p>before</p><h2>T</h2><p>after</p><ul><li>item</li></ul></blockquote><p>one</p>"
        val alone = HtmlChapterExtractor.parse("<body>$quote</body>")
        assertEquals(emptyList<String>(), alone.preHeadingParagraphs)
        assertEquals(listOf("after", "item") to listOf("one"), alone.epigraphParagraphs to alone.mainParagraphs)
        val led = HtmlChapterExtractor.parse("<body><blockquote>whole</blockquote><p>lead-in</p>$quote</body>")
        assertEquals(listOf("whole", "lead-in", "before"), led.preHeadingParagraphs)
        val bare = HtmlChapterExtractor.parse("<body><p>lead-in</p><blockquote>a<h2>T</h2>b</blockquote><p>one</p></body>")
        assertEquals("the heading is not text of the lead-in", listOf("lead-in", "a"), bare.preHeadingParagraphs)
        val item = HtmlChapterExtractor.parse(
            "<body><p>lead-in</p><ol><li>item<blockquote>quote<ul><li>in it</li></ul></blockquote></li></ol><h2>T</h2><p>one</p></body>",
        )
        assertEquals("a quote in an item is read with it, its list apart", listOf("lead-in", "item quote", "in it"), item.preHeadingParagraphs)
        assertEquals(listOf("after", "item") to listOf("one"), led.epigraphParagraphs to led.mainParagraphs)
    }

    @Test
    fun `new text in a quote does not make a chapter where there was none`() {
        val around = HtmlChapterExtractor.parse("<body><blockquote><h1><img src=\"t\"/></h1><p>text</p></blockquote></body>")
        assertTrue(around.isImageOnly)
        val before = HtmlChapterExtractor.parse("<body><blockquote><p>text</p></blockquote><h1>T</h1></body>")
        assertEquals(emptyList<String>(), before.preHeadingParagraphs)
        // Nor does it take the place of the text a chapter or page stood by.
        val links = "<ul><li><p><a href=\"#1\">one</a></p></li><li><p><a href=\"#2\">two</a></p></li></ul>"
        val stood = HtmlChapterExtractor.parse("<body><blockquote><h1><img src=\"t\"/></h1><p>new</p></blockquote>$links</body>")
        assertEquals(listOf("one", "two"), stood.epigraphParagraphs + stood.mainParagraphs)
        val page = HtmlChapterExtractor.parse("<body><div>text of a page without any block<blockquote>new</blockquote></div></body>")
        assertEquals(listOf("text of a page without any block"), page.mainParagraphs)
    }

    @Test
    fun `without a heading a quote without paragraphs is read too`() {
        val r = HtmlChapterExtractor.parse("<body><p>one</p><blockquote>quote</blockquote><blockquote><div>div</div><ul><li>item</li></ul></blockquote><img src=\"i\"/><p>two</p></body>")
        assertEquals(listOf("one", "quote", "div", "item", "two"), r.mainParagraphs)
        assertEquals(listOf(4), r.imageRefs.map { it.anchorParagraph })
        assertTrue(HtmlChapterExtractor.parse("<body><img src=\"i\"/><blockquote>short</blockquote></body>").isImageOnly)
    }

    @Test
    fun `an initial goes to the same text as before, past a quote that was not read`() {
        val initial = "<div><img src=\"a\" alt=\"A\"/></div>"
        val led = HtmlChapterExtractor.parse("<body>$initial<blockquote><p>quote</p></blockquote><p>lice was</p><h2>T</h2><p>one</p></body>")
        assertEquals(listOf("quote", "Alice was"), led.preHeadingParagraphs)
        val headless = HtmlChapterExtractor.parse("<body>$initial<blockquote>quote</blockquote><p>lice was</p></body>")
        assertEquals(listOf("quote", "Alice was"), headless.mainParagraphs)
    }
}
