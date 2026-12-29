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
                events.plusAssign(Fb2Event.Start(name, a.getValue("href"), a.getValue("id")))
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
            listOf("Part: EPI | AUTH | late | [pic] | tail (3)"),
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

    @Test fun `a section of a title alone adds nothing, as before`() {
        assertEquals(listOf("One: text One"), read("<section>${title("Empty")}</section>" + chapter("One")))
        assertEquals(emptyList<String>(), read("<section>${title("Empty")}<section>${title("Too")}</section></section>"))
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
}
