package com.example.splitreader.domain.parser.fb2

import com.example.splitreader.domain.parser.util.BookTooLargeException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.helpers.DefaultHandler
import java.io.StringReader
import javax.xml.parsers.SAXParserFactory

/**
 * Every text and picture of an FB2 section is read, where the book has it, and no chapter is added,
 * removed or renumbered by it: a chapter is still a section with a `<p>`, `<v>` or `<subtitle>` of its own.
 */
class Fb2EveryTextTest {

    private fun document(xml: String, builder: Fb2DocumentBuilder = Fb2DocumentBuilder()): Fb2Document {
        val events = mutableListOf<Fb2Event>()
        SAXParserFactory.newInstance().newSAXParser().parse(InputSource(StringReader("<FictionBook>$xml</FictionBook>")), object : DefaultHandler() {
            override fun startElement(uri: String, local: String, name: String, a: Attributes) =
                events.plusAssign(Fb2Event.Start(name, a.getValue("href"), a.getValue("id"), a.getValue("name")))
            override fun characters(ch: CharArray, start: Int, length: Int) = events.plusAssign(Fb2Event.Text(String(ch, start, length)))
            override fun endElement(uri: String, local: String, name: String) = events.plusAssign(Fb2Event.End(name))
        })
        events.forEach(builder::accept)
        return builder.finish()
    }

    /** `title: paragraph | [picture] | …` of every chapter, a `;` after the epigraph when it has one. */
    private fun read(body: String): List<String> = document("<body>$body</body>").chapters.mapIndexed { i, ch ->
        assertEquals(i, ch.index)
        val texts = (0..ch.paragraphs.size).flatMap { p ->
            ch.imageRefs.filter { it.first == p }.map { "[${it.second}]" } + listOfNotNull(ch.paragraphs.getOrNull(p))
        }
        "${ch.title}: ${texts.joinToString(" | ")}" + if (ch.epigraphCount > 0) " (${ch.epigraphCount})" else ""
    }

    private fun title(t: String) = "<title><p>$t</p></title>"
    private fun chapter(t: String, text: String = "text $t") = "<section>${title(t)}<p>$text</p></section>"
    private val epigraph = "<epigraph><p>EPI</p><text-author>AUTH</text-author></epigraph>"
    private fun image(id: String) = "<image href=\"$id\"/>"

    // ── (a) what a wrapper section holds opens the first chapter inside it ──

    @Test fun `a part's epigraph and picture open its first chapter`() {
        assertEquals(
            listOf("Zero: text Zero", "Part · One: EPI | AUTH | [pic] | text One (2)", "Part · Two: text Two"),
            read(chapter("Zero") + "<section>${title("Part")}$epigraph${image("pic")}${chapter("One")}${chapter("Two")}</section>"),
        )
    }

    @Test fun `parts in parts open the chapter from the outermost in, after the book's own epigraph`() {
        assertEquals(
            listOf("A · B · One: BOOK | a | [a] | b | own | [b] | text (4)"),
            read(
                "<epigraph><p>BOOK</p></epigraph><section>${title("A")}<epigraph><p>a</p></epigraph>${image("a")}" +
                    "<section>${title("B")}<epigraph><p>b</p></epigraph>" +
                    "<section>${title("One")}<epigraph><p>own</p></epigraph>${image("b")}<p>text</p></section></section></section>",
            ),
        )
    }

    @Test fun `a part with text of its own is a chapter and keeps what it holds`() {
        // As before, it comes after the chapters inside it: chapter numbers are saved.
        assertEquals(
            listOf("Part · One: text One", "Part: EPI | AUTH | [pic] | intro (2)"),
            read("<section>${title("Part")}$epigraph${image("pic")}<p>intro</p>${chapter("One")}</section>"),
        )
        // Even when its text comes only after them.
        assertEquals(
            listOf("Part · One: text One", "Part · Two: text Two", "Part: EPI | AUTH | row | [pic] | tail (2)"),
            read(
                "<section>${title("Part")}$epigraph${chapter("One")}<table><tr><td>row</td></tr></table>${image("pic")}" +
                    "${chapter("Two")}<p>tail</p></section>",
            ),
        )
    }

    @Test fun `an epigraph out of its place joins the one the part has, in their order`() {
        assertEquals(
            listOf("Part: EPI | AUTH | [pic] | late | tail (3)"),
            read("<section>${title("Part")}$epigraph<section>${image("pic")}</section><epigraph><p>late</p></epigraph><p>tail</p></section>"),
        )
    }

    @Test fun `what a part holds between its chapters opens the next one, after the last one closes it`() {
        assertEquals(
            listOf("Part · One: text One", "Part · Two: [between] | text Two | [after]"),
            read("<section>${title("Part")}${chapter("One")}${image("between")}${chapter("Two")}${image("after")}</section>"),
        )
    }

    // ── (b) a section without text makes no chapter ──

    @Test fun `a section of a picture or a table opens the next chapter, its title first`() {
        assertEquals(
            listOf("One: text One", "Two: Plate | [pic] | text Two", "Three: a — b | text Three"),
            read(
                chapter("One") + "<section>${title("Plate")}${image("pic")}</section>" + chapter("Two") +
                    "<section><table><tr><td>a</td><td>b</td></tr></table></section>" + chapter("Three"),
            ),
        )
    }

    @Test fun `with no chapter after it, it closes the last one`() {
        assertEquals(
            listOf("One: EPI | AUTH | text One | Plate | [p1] | [p2] (2)"),
            read(
                "<section>${title("One")}$epigraph<p>text One</p></section>" +
                    "<section>${title("Plate")}${image("p1")}</section><section>${image("p2")}</section>",
            ),
        )
    }

    @Test fun `a section of an epigraph alone or an annotation alone makes no chapter either`() {
        assertEquals(
            listOf("One: EPI | AUTH | Note | about | text One (2)"),
            read("<section>$epigraph</section><section>${title("Note")}<annotation><p>about</p></annotation></section>" + chapter("One")),
        )
    }

    @Test fun `plates before a part come before what the part holds, a part of plates keeps its title`() {
        assertEquals(
            listOf("Part · One: [p0] | Plates | Map | [p1] | EPI | AUTH | text One"),
            read(
                "<section>${image("p0")}</section><section>${title("Plates")}<section>${title("Map")}${image("p1")}</section></section>" +
                    "<section>${title("Part")}$epigraph${chapter("One")}</section>",
            ),
        )
    }

    @Test fun `a plate inside a section with text stays where it stands`() {
        assertEquals(
            listOf("One: before | Plate | [pic] | after | [end]"),
            read(
                "<section>${title("One")}<p>before</p><section>${title("Plate")}${image("pic")}</section><p>after</p>" +
                    "<section>${image("end")}</section></section>",
            ),
        )
        assertEquals(
            listOf("One: before | Plate | [p1] | [p2] | after"),
            read("<section>${title("One")}<p>before</p><section>${title("Plate")}${image("p1")}</section>${image("p2")}<p>after</p></section>"),
        )
        // Also after a chapter inside has taken what waited before them all.
        assertEquals(
            listOf("Part · One: [p0] | text One", "Part: x | [p1] | tail"),
            read("<section>${image("p0")}</section><section>${title("Part")}${chapter("One")}<p>x</p><section>${image("p1")}</section><p>tail</p></section>"),
        )
        assertEquals(listOf("One: [pic] | after"), read("<section>${title("One")}<section>${image("pic")}</section><p>after</p></section>"))
    }

    @Test fun `a section of a title alone opens the next chapter with it, or closes the last`() {
        assertEquals(
            listOf("One: I | II | text One", "Part · Two: III | text Two | Part 2 | End"),
            read(
                "<section>${title("I")}</section><section>${title("II")}</section>" + chapter("One") +
                    "<section>${title("Part")}<section>${title("III")}</section>${chapter("Two")}</section>" +
                    "<section>${title("Part 2")}<section>${title("End")}</section></section>",
            ),
        )
        assertEquals(listOf("One: a | I | [pic] | b"), read("<section>${title("One")}<p>a</p><section>${title("I")}</section>${image("pic")}<p>b</p></section>"))
        // The number of an empty footnote is not text; one with a picture has something to number.
        assertEquals(
            listOf("One" to listOf("text One"), "2" to listOf("note"), "4" to listOf("3", "note")),
            document(
                "<body>${chapter("One")}</body><body name=\"notes\"><section>${title("1")}</section>${chapter("2", "note")}" +
                    "<section>${title("3")}${image("p")}</section>${chapter("4", "note")}<section>${title("5")}</section></body>",
            ).chapters.map { it.title to it.paragraphs },
        )
        assertEquals("titles alone are no book", emptyList<String>(), read("<section>${title("Empty")}<section>${title("Too")}</section></section>"))
    }

    @Test fun `a book of nothing else is one chapter`() {
        assertEquals(
            listOf("Chapter 1: EPI | AUTH | Map | [p1] | a — b | [p2] (2)"),
            read(
                "$epigraph<section>${title("Map")}${image("p1")}</section><section><table><tr><td>a</td><td>b</td></tr></table>${image("p2")}</section>",
            ),
        )
    }

    @Test fun `what ends a body stays in it, the notes begin with their first note`() {
        val book = "<body>${chapter("One")}<section>${title("Map")}${image("m")}</section></body>" +
            "<body>${title("Notes")}<section>${title("1")}<p>note</p></section><section>${title("2")}<table><tr><td>t</td></tr></table></section></body>"
        assertEquals(
            listOf("One" to listOf("text One", "Map"), "1" to listOf("note", "2", "t")),
            document(book).chapters.map { it.title to it.paragraphs },
        )
        // A body without a chapter has no last one: its plate opens the next body's first.
        assertEquals(
            listOf("One" to listOf("text One"), "Two" to listOf("Map", "text Two")),
            document("<body>${chapter("One")}</body><body><section>${title("Map")}${image("m")}</section></body><body>${chapter("Two")}</body>")
                .chapters.map { it.title to it.paragraphs },
        )
        assertEquals(
            listOf("One" to listOf("Map", "text One")),
            document("<body><section>${title("Map")}${image("m")}</section></body><body>${chapter("One")}</body>").chapters.map { it.title to it.paragraphs },
        )
    }

    // ── (c) the author's line ──

    @Test fun `the author's line of a letter or a poem is a paragraph in its place`() {
        assertEquals(
            listOf("One: text | letter | brother | verse | poet | end"),
            read(
                "<section>${title("One")}<p>text</p><cite><p>letter</p><text-author>brother</text-author></cite>" +
                    "<poem><stanza><v>verse</v></stanza><text-author>poet</text-author></poem><p>end</p></section>",
            ),
        )
        // A <p> in it is read as one already.
        assertEquals(
            listOf("One: letter | brother"),
            read("<section>${title("One")}<cite><p>letter</p><text-author><p>brother</p></text-author></cite></section>"),
        )
        assertEquals("no chapter comes of it", emptyList<String>(), read("<section><text-author> </text-author></section>"))
        assertEquals(listOf("Two: One | who | text Two"), read("<section>${title("One")}<poem><text-author>who</text-author></poem></section>" + chapter("Two")))
    }

    // ── (d) tables and a section's annotation ──

    @Test fun `table rows are paragraphs in place, header rows and numbers too`() {
        assertEquals(
            listOf("One: text | Year — Event | 1812 — war | end — 7 | [pic] | with picture | end"),
            read(
                "<section>${title("One")}<p>text</p><table><tr><th>Year</th><th>Event</th></tr><tr><td> 1812 </td><td/><td>w<strong>ar</strong></td></tr>" +
                    "<tr><td> </td></tr><tr><td>end</td><td>7</td></tr><tr><td>${image("pic")}with picture</td></tr></table><p>end</p></section>",
            ),
        )
    }

    @Test fun `paragraphs in a cell are read as before, the text around them beside them`() {
        assertEquals(
            listOf("One: a | b | c — d | e"),
            read("<section>${title("One")}<table><tr><td>a</td><td><p>b</p>c</td><td>d</td></tr><tr><td><p>e</p></td></tr></table></section>"),
        )
        assertEquals("a table in a paragraph is that paragraph's text", listOf("One: x y z"), read("<section>${title("One")}<p>x <table><tr><td>y</td></tr></table> z</p></section>"))
    }

    @Test fun `a table in a quote of the epigraph belongs to the epigraph`() {
        assertEquals(
            listOf("One: q | a — b | text (2)"),
            read("<section>${title("One")}<epigraph><cite><p>q</p><table><tr><td>a</td><td>b</td></tr></table></cite></epigraph><p>text</p></section>"),
        )
    }

    @Test fun `a section's annotation is its text, the book's is its description`() {
        val doc = document(
            "<description><title-info><annotation><p>About the book.</p></annotation></title-info></description>" +
                "<body><section>${title("One")}$epigraph<annotation><p>About</p><poem><stanza><v>the chapter</v></stanza></poem></annotation><p>text</p></section></body>",
        )
        assertEquals("About the book.", doc.annotation.trim())
        assertEquals(listOf("EPI", "AUTH", "About", "the chapter", "text"), doc.chapters.single().paragraphs)
        assertEquals(2, doc.chapters.single().epigraphCount)
    }

    @Test fun `cells count against the text budget, and what joins them`() {
        fun table(cells: Int) = "<body><section><p>x</p><table><tr>${"<td>a</td>".repeat(cells)}</tr></table></section></body>"
        assertEquals(2, document(table(10), Fb2DocumentBuilder(maxBytes = 76)).chapters.single().paragraphs.size) // 11 letters, 9 joints of 3
        assertThrows(BookTooLargeException::class.java) { document(table(10), Fb2DocumentBuilder(maxBytes = 74)) }
        assertThrows(BookTooLargeException::class.java) { document("<body><section><annotation><p>${"a".repeat(50)}</p></annotation></section></body>", Fb2DocumentBuilder(maxBytes = 98)) }
        assertTrue(document("<body/>").chapters.isEmpty())
    }

    // ── (f) the rest ──

    @Test fun `an epigraph after other text stays after it`() {
        assertEquals(listOf("One: a | EPI | AUTH | b"), read("<section>${title("One")}<p>a</p>$epigraph<p>b</p></section>"))
        assertEquals(
            listOf("Part · One: text One", "Part: row | EPI | AUTH | tail"),
            read("<section>${title("Part")}<table><tr><td>row</td></tr></table>${chapter("One")}$epigraph<p>tail</p></section>"),
        )
        // One at the end of a body was the next body's, so it still is.
        val doc = document("<body>${chapter("One")}<epigraph><p>late</p></epigraph></body><body>${chapter("Two")}</body>")
        assertEquals(listOf(listOf("text One"), listOf("late", "text Two")), doc.chapters.map { it.paragraphs })
        assertEquals(2, doc.earlier.paragraphCount(1))
    }

    @Test fun `a title in the epigraph of a body is read, as it was not`() {
        val doc = document("<body><epigraph><poem>${title("Song")}<stanza><v>verse</v></stanza></poem></epigraph>${chapter("One")}</body>")
        assertEquals(listOf("Song", "verse", "text One"), doc.chapters.single().paragraphs)
        assertEquals(listOf(1, 2), (0 until doc.earlier.paragraphCount(0)).map { doc.earlier.placeOf(0, it)!!.paragraph })
    }

    @Test fun `a date of a poem, a letter or an epigraph is a paragraph in its place`() {
        assertEquals(
            listOf("One: EPI | 1820 | verse | poet | 1831 | letter | 5 May | end (2)"),
            read(
                "<section>${title("One")}<epigraph><p>EPI</p><date>1820</date></epigraph><poem><stanza><v>verse</v></stanza><text-author>poet</text-author>" +
                    "<date value=\"1831-01-01\">1831</date></poem><cite><p>letter</p><date>5 May</date></cite><p>end</p></section>",
            ),
        )
        assertEquals("a <p> in it is read already", listOf("One: x | 1831"), read("<section>${title("One")}<p>x</p><date><p>1831</p></date></section>"))
        assertEquals("in a text it is that text", listOf("On a day: on 5 May then"), read("<section><title><p>On <date>a day</date></p></title><p>on <date>5 May</date> then</p></section>"))
    }

    @Test fun `every body's epigraph and pictures open its first chapter`() {
        val body = { n: Int, name: String -> "<body$name><image href=\"p$n\"/><title><p>B$n</p></title><epigraph><p>e$n</p></epigraph><section>${title("Map $n")}</section>${chapter("One $n")}${chapter("Two $n")}</body>" }
        val chapters = document(body(1, "") + body(2, " name=\"notes\"")).chapters
        assertEquals(
            listOf(listOf("e1", "Map 1", "text One 1"), listOf("text Two 1"), listOf("e2", "text One 2"), listOf("text Two 2")),
            chapters.map { it.paragraphs },
        )
        assertEquals(listOf(1, 0, 1, 0), chapters.map { it.epigraphCount })
        assertEquals(listOf(listOf(0 to "p1"), emptyList(), listOf(0 to "p2"), emptyList()), chapters.map { it.imageRefs })
        assertEquals(listOf("Chapter 1: [p]"), read(image("p")))
    }

    @Test fun `a poem's epigraph stays in the poem`() {
        assertEquals(
            listOf("One: before | Poem | EPI | AUTH | verse"),
            read("<section>${title("One")}<p>before</p><poem>${title("Poem")}$epigraph<stanza><v>verse</v></stanza></poem></section>"),
        )
        assertEquals(
            "even when the section begins with it",
            listOf("One: EPI | AUTH | verse"),
            read("<section>${title("One")}<poem>$epigraph<stanza><v>verse</v></stanza></poem></section>"),
        )
        assertEquals(
            listOf("One: verse | EPI | text (2)"),
            read("<section>${title("One")}<epigraph><poem><stanza><v>verse</v></stanza><epigraph><p>EPI</p></epigraph></poem></epigraph><p>text</p></section>"),
        )
    }

    @Test fun `text in no paragraph is one, up to the next block`() {
        assertEquals(
            listOf("One: a b c | p | d | [pic] | e | verse | r | f", "Two: g | text Two"),
            read(
                "<section>${title("One")} a <emphasis>b</emphasis> c<p>p</p>d${image("pic")}e<poem><stanza><v>verse</v></stanza></poem>" +
                    "<table><tr><td>r</td></tr>f</table></section>" + "<section>g</section>" + chapter("Two"),
            ),
        )
        assertEquals(listOf("One: x | r | f | s"), read("<section>${title("One")}<p>x</p><table><tr><td>r</td>f<td>s</td></tr></table></section>"))
        assertEquals(listOf("One: q | EPI | text One (2)"), read("<epigraph>q<p>EPI</p></epigraph>" + chapter("One")))
    }

    @Test fun `a paragraph in an author's line is read once, with what stands around it`() {
        assertEquals(
            listOf("One: EPI | AUTH | text (2)"),
            read("<section>${title("One")}<epigraph><p>EPI</p><text-author><p>AUTH</p></text-author></epigraph><p>text</p></section>"),
        )
        assertEquals(
            listOf("One: x | by | AUTH | esq"),
            read("<section>${title("One")}<p>x</p><cite><text-author>by <p>AUTH</p> esq</text-author></cite></section>"),
        )
        assertEquals(listOf("One: a | b"), read("<section>${title("One")}<p>a<p>b</p></p></section>"))
    }

    @Test fun `loose text and dates count against the text budget`() {
        for (text in listOf("a".repeat(50), "<poem><date>${"a".repeat(50)}</date></poem>")) {
            assertThrows(BookTooLargeException::class.java) { document("<body><section>$text</section></body>", Fb2DocumentBuilder(maxBytes = 98)) }
        }
    }
}
