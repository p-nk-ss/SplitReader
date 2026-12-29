package com.example.splitreader.domain.parser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SynopsisExtractorTest {

    @Test
    fun `normalize returns null for null or blank`() {
        assertNull(SynopsisExtractor.normalize(null))
        assertNull(SynopsisExtractor.normalize("   "))
    }

    @Test
    fun `normalize strips html and collapses whitespace`() {
        val raw = "<p>The story   of  <b>Emma</b>.</p>"
        assertEquals("The story of Emma.", SynopsisExtractor.normalize(raw))
    }

    @Test
    fun `normalize clamps long text and appends ellipsis`() {
        val result = SynopsisExtractor.normalize("a".repeat(400))!!
        assertEquals(281, result.length) // 280 content chars + 1 ellipsis char
        assertEquals('…', result.last())
    }

    @Test
    fun `normalize strips trailing punctuation at the clamp boundary before ellipsis`() {
        // 279 'a's then ',' as the 280th char -> after take(280) the comma is trailing
        // punctuation and must be stripped before the ellipsis is appended.
        val raw = "a".repeat(279) + "," + "b".repeat(50)
        val result = SynopsisExtractor.normalize(raw)!!
        assertEquals("a".repeat(279) + "…", result)
    }

    /** As it was before only a part of a long text was parsed. */
    private fun ofTheWhole(raw: String): String? {
        val text = org.jsoup.Jsoup.parse(raw).text().replace(Regex("\\s+"), " ").trim().ifBlank { return null }
        return if (text.length <= 280) text else text.take(280).trimEnd().trimEnd(',', '.', ';', ':') + "…"
    }

    @Test
    fun `a long text gives what the whole of it would`() {
        val words = "Tom &amp; Jerry, a <i>very</i> long tale. ".repeat(3_000)
        val shapes = listOf(
            words,
            "<p>$words</p>".repeat(3),
            "<!-- ${"x".repeat(50_000)} --><p>$words</p>",
            "<style>${"p { margin: 0 } ".repeat(5_000)}</style>$words",
            "<div class=\"a\"><br/> </div>\n".repeat(20_000) + words, // the text comes after much markup
            "<div><br/></div>".repeat(20_000) + "Short.",
            "Short." + "<div><br/></div>".repeat(20_000) + "And more.",
            "<table><tr><td>$words</td></tr></table>",
            "<table><tr><td>$words</td></tr><p>What a table cannot hold goes before it.</p></table>",
            // The first 4,096 characters end in the middle of the entity, right where the synopsis does.
            "<!--" + "x".repeat(4_096 - 7 - 279 - 2) + "-->" + "a".repeat(279) + "&copy;" + "b".repeat(5_000),
            "\uD83D\uDE00".repeat(5_000),
            " \u00A0".repeat(5_000) + words,
        )
        for (s in shapes) assertEquals(s.take(60), ofTheWhole(s), SynopsisExtractor.normalize(s))
    }

    @Test
    fun `wherever a long text is cut, the synopsis is the same`() {
        val pieces = listOf("<p>", "</p>", "<b x='<p>'>", "</b>", "<!-- c > -->", "&lt;", "&amp;", "&#8212;", "word ", "Слово, ", " \n ", "<br/>", "<i>", "</i>", "<", "&", "<li>", "<script>if (a<b) c()</script>")
        repeat(300) { seed ->
            val random = kotlin.random.Random(seed)
            val s = buildString { repeat(4_000) { append(pieces[random.nextInt(pieces.size)]) } }
            assertEquals("seed $seed", ofTheWhole(s), SynopsisExtractor.normalize(s))
        }
    }

    @Test
    fun `a text whose tree would not fit gives no synopsis, one that shows its text early does`() {
        val tags = "<p></p>".repeat(100_000)
        assertNull(SynopsisExtractor.normalize(tags + "Text.", maxWeight = 1_000_000))
        assertEquals("Text.", SynopsisExtractor.normalize(tags + "Text.", maxWeight = 100_000_000))
        val words = "word ".repeat(100)
        assertEquals(ofTheWhole(words + tags), SynopsisExtractor.normalize(words + tags, maxWeight = 1_000_000))
        assertEquals("the paragraph instead", "p".repeat(40), SynopsisExtractor.build(tags, listOf("p".repeat(40)), maxWeight = 1_000_000))
    }

    @Test
    fun `build prefers description over paragraph`() {
        val result = SynopsisExtractor.build(
            description = "A real description here.",
            paragraphs = listOf("This is the opening paragraph of the book body."),
        )
        assertEquals("A real description here.", result)
    }

    @Test
    fun `build falls back to first meaningful paragraph`() {
        val result = SynopsisExtractor.build(
            description = null,
            paragraphs = listOf("Short.", "This opening paragraph is clearly long enough to qualify."),
        )
        assertEquals("This opening paragraph is clearly long enough to qualify.", result)
    }

    @Test
    fun `build returns null when nothing qualifies`() {
        assertNull(SynopsisExtractor.build(null, listOf("tiny", "also")))
    }
}
