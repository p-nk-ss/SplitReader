package com.example.splitreader.domain.parser

import android.app.Application
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.parser.TestEpub.doc
import com.example.splitreader.domain.parser.TestEpub.html
import com.example.splitreader.domain.parser.util.BookTooLargeException
import com.example.splitreader.domain.parser.util.MarkupBudget
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * A few KB of a hostile EPUB or MOBI unpack to a text inside the budget whose tree is not: such a book
 * is refused before the tree is built, and a real book as large as the largest known one is not.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ParserMarkupBudgetTest {
    @get:Rule val tmp = TemporaryFolder()

    private val mb = 1024 * 1024
    private val smallHeap = 16L * mb // budget 4 MB

    private fun epub(chapters: List<String>, manifestExtra: String = ""): Uri = TestEpub.write(
        tmp.root,
        chapters.mapIndexed { i, body -> "OEBPS/c$i.xhtml" to html(body).toByteArray() },
        manifest = chapters.indices.joinToString("") { doc("c$it", "c$it.xhtml") } + manifestExtra,
        spine = chapters.indices.map { "c$it" },
    )

    private fun parse(uri: Uri, heap: Long): Book = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Application>()
        if (uri.path!!.endsWith(".mobi")) {
            MobiParser().apply { heapLimit = { heap } }.parse(uri, context)
        } else {
            EpubParser().apply { heapLimit = { heap } }.parse(uri, context)
        }
    }

    /** The file is far smaller than what it is refused for: 4 MB of text, 8 MB with a tree. */
    private fun assertRefused(uri: Uri, maxFileBytes: Int = 40 * 1024, heap: Long = smallHeap) {
        val size = File(uri.path!!).length()
        assertTrue("the file is $size bytes: not a small one", size <= maxFileBytes)
        val e = assertThrows(BookTooLargeException::class.java) { parse(uri, heap) }
        assertEquals("Book is too large to open safely.", e.message)
    }

    // ── EPUB ──

    @Test
    fun `a small epub of nothing but tags is refused`() {
        assertRefused(epub(listOf("<h1>T</h1>" + "<p>a</p>".repeat(2 * mb / 8))))
        assertRefused(epub(listOf("<h1>T</h1>" + "a<p>".repeat(2 * mb / 4))))
        // One paragraph is all it leaves: only the tree is large.
        assertRefused(epub(listOf("<h1>T</h1><p>x" + "a<br>".repeat(2 * mb / 5))))
    }

    @Test
    fun `a small epub of nothing but attributes is refused`() {
        assertRefused(epub(listOf("<h1>T</h1><p>x</p>" + ("<p" + " a b c d".repeat(100) + ">").repeat(2 * mb / 804))))
    }

    @Test
    fun `tags spread over many small chapters are refused too`() {
        // Each tree is a small part of the budget; the paragraphs they leave behind are not.
        assertRefused(epub(List(100) { "<h1>T</h1>" + "<p>a".repeat(2_000) }), maxFileBytes = 60 * 1024)
    }

    @Test
    fun `pictures spread over many chapters count like paragraphs`() {
        val chapters = List(100) { "<h1>T</h1><p>x</p>" + """<img src="p.png"/>""".repeat(1_000) }
        val uri = TestEpub.write(
            tmp.root,
            chapters.mapIndexed { i, body -> "OEBPS/c$i.xhtml" to html(body).toByteArray() } + ("OEBPS/p.png" to TestEpub.picture("P")),
            manifest = chapters.indices.joinToString("") { doc("c$it", "c$it.xhtml") },
            spine = chapters.indices.map { "c$it" },
        )
        assertRefused(uri, maxFileBytes = 60 * 1024)
    }

    @Test
    fun `the book's own xml files of nothing but tags are refused`() {
        assertRefused(epub(listOf("<h1>T</h1><p>Text.</p>"), manifestExtra = "<item/>".repeat(100_000)))
        for (name in listOf("META-INF/encryption.xml", "META-INF/container.xml")) {
            val uri = TestEpub.write(
                tmp.root,
                listOf("OEBPS/c0.xhtml" to html("<h1>T</h1><p>Text.</p>").toByteArray(), name to "<a/>".repeat(100_000).toByteArray()),
                manifest = doc("c0", "c0.xhtml"), spine = listOf("c0"),
            )
            assertRefused(uri)
        }
    }

    @Test
    fun `an epub of the same size in ordinary paragraphs opens`() {
        val paragraph = "<p>" + "word ".repeat(200) + "</p>"
        val book = parse(epub(listOf("<h1>T</h1>" + paragraph.repeat(2 * mb / paragraph.length))), smallHeap)
        assertEquals(2 * mb / paragraph.length, book.chapters.single().paragraphs.size)
    }

    /** The Greek Iliad (Gutenberg 36248), the corpus book with the most markup: one file of 1.8 MB, 72,939 `<`. */
    @Test
    fun `a book marked up like the largest real one opens wherever its text does`() {
        val row = "<tr><td class=\"line\">" + "\u03bc\u03ae\u03bd\u03b9\u03bd ".repeat(4) + "</td><td><a id=\"l\"></a>5</td></tr>\n"
        val uri = epub(listOf("<h1>T</h1><table>" + row.repeat(73_000 / 8) + "</table>"))
        for (heap in listOf(64L, 96L, 128L, 256L)) assertEquals(73_000 / 8, parse(uri, heap * mb).chapters.single().paragraphs.size)
    }

    // ── The synopsis: escaped markup holds no `<` until it is decoded ──

    @Test
    fun `escaped markup in the description or the first paragraph is not all built into a tree`() {
        // Its tree would be over the budget, so it is given up; the book opens all the same.
        val escaped = "&lt;br&gt;".repeat(100_000)
        val described = TestEpub.write(
            tmp.root, listOf("OEBPS/c0.xhtml" to html("<h1>T</h1><p>${"Text. ".repeat(10)}</p>").toByteArray()),
            manifest = doc("c0", "c0.xhtml"), spine = listOf("c0"), metadata = "<dc:description>${escaped}Late.</dc:description>",
        )
        assertEquals("Text. ".repeat(10).trim(), parse(described, smallHeap).synopsis)
        assertEquals(null, parse(epub(listOf("<h1>T</h1><p>${escaped}Late.</p>")), smallHeap).synopsis)
        assertEquals(null, parse(mobi("<p>${escaped}Late.", times = 1), smallHeap).synopsis)
    }

    // ── Nested blockquotes: each level reads its paragraphs again ──

    private fun quotes(levels: Int, inside: String) = "<h1>T</h1>" + "<blockquote>".repeat(levels) + inside + "</blockquote>".repeat(levels)

    @Test
    fun `blockquotes nested in hundreds are refused`() {
        val heap = 256L * mb
        val shape = "<h1>T</h1>" + "<blockquote>".repeat(1500) + "<p>a".repeat(1500) // 24 KB
        assertRefused(epub(listOf(shape)), heap = heap)
        assertRefused(mobi(shape, times = 1), heap = heap)
        // By the extractor itself: not when the paragraphs are there to be counted.
        assertThrows(BookTooLargeException::class.java) { HtmlChapterExtractor.parse(shape, MarkupBudget(heap / 4, held = 0)) }
        // Few items but long texts: in paragraphs, straight in the quote, in paragraphs inside paragraphs.
        val text = "word ".repeat(20_000)
        assertRefused(epub(listOf(quotes(1500, "<p>$text</p>"))), heap = heap)
        assertRefused(epub(listOf(quotes(1500, text))), heap = heap)
        assertRefused(mobi(quotes(1500, "word ".repeat(8_000)), times = 1), maxFileBytes = 100 * 1024, heap = heap)
        assertRefused(epub(listOf(quotes(1500, "<p>\u00AD\u200B </p>$text"))), heap = heap) // a paragraph read as blank
        assertRefused(epub(listOf(quotes(1, "<p><object>".repeat(1500) + text))), heap = heap)
    }

    @Test
    fun `what the quotes of a chapter repeat counts for the next one`() {
        // 2 MB of repeated text a chapter, half the budget, in one paragraph a level.
        assertRefused(epub(List(3) { quotes(101, "<p>" + "word ".repeat(2_000) + "</p>") }))
    }

    @Test
    fun `quotes in quotes open, every level's paragraphs read as before`() {
        val text = "word ".repeat(200).trim()
        val book = parse(epub(listOf(quotes(4, "<p>$text</p>".repeat(1_000)) + "<p>End.</p>")), 256L * mb)
        val chapter = book.chapters.single()
        assertEquals(4_001, chapter.paragraphs.size)
        assertEquals(4_000, chapter.epigraphCount)
        assertEquals(text, chapter.paragraphs.first())
    }

    @Test
    fun `a book all in one level of quotes costs no more than any other`() {
        val paragraph = "<p>" + "word ".repeat(200) + "</p>"
        val times = 2 * mb / paragraph.length // half the budget
        assertEquals(times, parse(epub(listOf(quotes(1, paragraph.repeat(times)))), smallHeap).chapters.single().paragraphs.size)
    }

    @Test
    fun `quotes before the heading or without one are not read by level and do not count`() {
        val nested = "<blockquote>".repeat(1500) + "<p>a</p>".repeat(1500) + "</blockquote>".repeat(1500)
        assertEquals(1, parse(epub(listOf("$nested<h1>T</h1><p>Text.</p>")), 256L * mb).chapters.single().paragraphs.size)
        assertEquals(1500, parse(epub(listOf(nested)), 256L * mb).chapters.single().paragraphs.size)
    }

    // ── MOBI ──

    private fun u16(v: Int) = byteArrayOf((v shr 8).toByte(), v.toByte())
    private fun u32(v: Int) = u16(v ushr 16) + u16(v and 0xFFFF)

    /**
     * An uncompressed MOBI whose text is [block] [times] times over while the file holds it once: the
     * record offsets go back and forth between the block's start and its end.
     */
    private fun mobi(block: String, times: Int): Uri {
        val text = block.toByteArray()
        val rec0 = u16(1) + u16(0) + u32(0) + u16(2 * times) + u16(4096) + u32(0)
        val count = 2 * times + 1
        val dataStart = 78 + count * 8 + 2
        val textStart = dataStart + rec0.size
        val out = ByteArrayOutputStream()
        out.write(ByteArray(78).also { "BOOKMOBI".toByteArray().copyInto(it, 60); u16(count).copyInto(it, 76) })
        out.write(u32(dataStart)); out.write(u32(0))
        for (i in 1 until count) { out.write(u32(if (i % 2 == 1) textStart else textStart + text.size)); out.write(u32(i)) }
        out.write(u16(0)); out.write(rec0); out.write(text)
        return Uri.fromFile(File(tmp.root, "b${System.nanoTime()}.mobi").apply { writeBytes(out.toByteArray()) })
    }

    @Test
    fun `a small mobi of nothing but tags is refused`() {
        assertRefused(mobi("<p>a</p>".repeat(1250), times = 200)) // 2 MB of text
    }

    @Test
    fun `a small mobi of nothing but page breaks is refused`() {
        assertRefused(mobi("a<mbp:pagebreak>".repeat(1250), times = 100))
    }

    @Test
    fun `a mobi whose pieces fit is refused for the tree of one`() {
        assertRefused(mobi("<p>x" + "a<br>".repeat(400), times = 150)) // 60,000 tags: 3.7 MB as pieces, 9.2 MB as a tree
    }

    @Test
    fun `what a mobi's chapters leave behind counts for the next one`() {
        // 80,000 tags in four chapters: 4.9 MB as pieces, each tree 3.1 MB, each chapter's paragraphs 1.2 MB.
        assertRefused(mobi("<p>a".repeat(20_000) + "<mbp:pagebreak>", times = 4), maxFileBytes = 100 * 1024)
    }

    @Test
    fun `a mobi of the same size in ordinary paragraphs opens`() {
        val block = ("<p>" + "word ".repeat(200) + "</p>").repeat(10)
        val book = parse(mobi(block, times = 200), smallHeap)
        assertEquals(2_000, book.chapters.single().paragraphs.size)
    }
}
