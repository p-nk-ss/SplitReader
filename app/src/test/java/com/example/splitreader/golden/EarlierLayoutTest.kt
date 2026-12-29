package com.example.splitreader.golden

import android.app.Application
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.Chapter
import com.example.splitreader.domain.model.EarlierLayout
import com.example.splitreader.domain.model.EarlierLayout.Place
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import kotlin.time.Duration.Companion.minutes

/**
 * [com.example.splitreader.domain.model.EarlierLayout] against what the parser of versionCode 32 really
 * made of the same files (`golden/v32`, or a corpus export of it): every paragraph it had is found again
 * with its text, and one that no old number leads to was not there.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class EarlierLayoutTest {
    @get:Rule val tmp = TemporaryFolder()

    private val books = File("../e2e/books")
    private val v32 = File("../golden/v32")

    @Test
    fun `every paragraph of version 32 is found where it is now`() = runTest {
        // Refused since: its text is encrypted.
        assertEquals(FIXTURES, check(books, v32, unreadableNow = setOf("protected.epub")))
    }

    /** `-PgoldenExtraDir=<books> -PgoldenExtraV32=<their export by the parser of versionCode 32>`. */
    @Test
    fun `corpus, every paragraph of version 32 is found where it is now`() = runTest(timeout = 30.minutes) {
        val dir = System.getProperty("golden.extraDir")?.takeIf { it.isNotBlank() }
        val export = System.getProperty("golden.extraV32")?.takeIf { it.isNotBlank() }
        assumeTrue("off (no -PgoldenExtraDir and -PgoldenExtraV32)", dir != null && export != null)
        val checked = check(File(requireNotNull(dir)), File(requireNotNull(export)), unreadableNow = emptySet())
        assertTrue("nothing to check in $export", checked > 0)
    }

    @Test
    fun `where quotes, inserted chapters and new texts have moved to`() = runTest {
        suspend fun book(name: String) = requireNotNull(GoldenExporter.parse(File(books, name), tmp.newFolder()))
        val quotes = book("quotes-in-place.epub").earlier
        assertEquals(Place(0, 1, false), quotes.placeOf(0, 1)) // opens the chapter still
        assertEquals(Place(0, 4, true), quotes.placeOf(0, 3)) // "Dear sister,"
        assertEquals(Place(0, 3, false), quotes.placeOf(0, 7)) // the chapter's first own paragraph
        assertEquals(Place(1, 1, false), quotes.placeOf(1, 1)) // a quote in a quote
        assertEquals(Place(1, 1, false), quotes.placeOf(1, 3)) // its second copy
        assertEquals(Place(3, 1, true, isPartOfBigger = true), quotes.placeOf(3, 0)) // read with the list item it is in
        assertEquals(13, quotes.paragraphCount(1))

        val cover = book("cover-spelled-otherwise.epub") // all the book has, and it was its chapter
        assertEquals(1, cover.chapters.single().images.size)
        assertEquals(1, cover.earlier.chapterCount)

        val files = book("spine-hrefs.epub").earlier // four files that were not found stand between
        assertEquals(2, files.chapterCount)
        assertEquals(Place(5, 0, false), files.placeOf(1, 0))
        assertEquals(null, files.placeOf(2, 0))

        val texts = book("every-text.fb2").earlier
        assertEquals(Place(0, 4, false), texts.placeOf(0, 2)) // an epigraph, after its part's
        assertEquals(Place(0, 12, false), texts.placeOf(0, 7))
        assertEquals(Place(1, 5, false), texts.placeOf(1, 0))
        assertEquals(null, texts.placeOf(1, 2))
    }

    @Test
    fun `the start of a chapter without paragraphs is a place`() {
        val book = Book("t", "a", listOf(Chapter(0, "A heading alone", emptyList())), "path")
        assertEquals(Place(0, 0, false), book.earlier.placeOf(0, 0))
        assertEquals(null, book.earlier.placeOf(0, 1))
        assertEquals(0, book.earlier.paragraphCount(0))
        assertEquals(0, book.earlier.paragraphCount(7))
    }

    @Test
    fun `it stays with a copy and makes no two books different`() = runTest {
        val book = requireNotNull(GoldenExporter.parse(File(books, "quotes-in-place.epub"), tmp.newFolder()))
        val copy = book.copy(chapters = book.chapters.map { it.copy(images = emptyList()) })
        assertEquals(Place(0, 4, true), copy.earlier.placeOf(0, 3))
        val renumbered = book.copy(earlier = EarlierLayout.unchanged(book.chapters))
        assertEquals(book, renumbered)
        assertEquals(book.hashCode(), renumbered.hashCode())
    }

    /** Returns how many books it compared. */
    private suspend fun check(books: File, exports: File, unreadableNow: Set<String>): Int {
        val problems = mutableListOf<String>()
        val files = exports.listFiles { f -> f.name.endsWith(".json") }.orEmpty().sortedBy { it.name }
        for (file in files) {
            val old = GoldenBook.fromJson(file.readText())
            val source = File(books, old.file)
            if (!source.isFile) {
                problems += "${old.file}: no such book"
                continue
            }
            val now = GoldenExporter.parse(source, tmp.newFolder())
            when {
                now == null -> if (!old.fails && old.file !in unreadableNow) problems += "${old.file}: not read any more"
                old.fails -> if (now.earlier.chapterCount != 0) problems += "${old.file}: was not read, so has no old places"
                else -> problems += problems(old, now).take(5).map { "${old.file}: $it" }
            }
        }
        assertTrue(problems.joinToString("\n"), problems.isEmpty())
        return files.size
    }

    private fun problems(old: GoldenBook, now: Book): List<String> = buildList {
        val layout = now.earlier
        val oldChapters = requireNotNull(old.chapters)
        if (layout.chapterCount != oldChapters.size) add("${oldChapters.size} old chapters, the layout has ${layout.chapterCount}")
        var before = -1
        for ((c, chapter) in oldChapters.withIndex()) {
            val texts = chapter.paragraphs
            if (layout.paragraphCount(c) != texts.size) {
                add("[$c] had ${texts.size} paragraphs, the layout has ${layout.paragraphCount(c)}")
                continue
            }
            if (layout.placeOf(c, -1) != null || layout.placeOf(c, maxOf(texts.size, 1)) != null) add("[$c] a place out of its range")
            val places = (0 until maxOf(texts.size, 1)).map { layout.placeOf(c, it) }
            val to = places[0]?.chapter
            val today = to?.let(now.chapters::getOrNull)
            if (today == null || places.any { it?.chapter != to } || to <= before) {
                add("[$c] leads to chapter $to, the one before it to $before")
                continue
            }
            before = to
            // A chapter without a heading is called by its number.
            if (today.title != chapter.title && !(chapter.title == "Chapter ${c + 1}" && today.title == "Chapter ${to + 1}")) {
                add("[$c] ${chapter.title} leads to ${today.title}")
            }
            if (texts.isEmpty()) {
                if (places[0] != Place(to, 0, false)) add("[$c] its start leads to ${places[0]}")
            }
            val numbers = texts.indices.map { requireNotNull(places[it]).paragraph }
            for ((p, text) in texts.withIndex()) {
                val found = today.paragraphs.getOrNull(numbers[p])
                // A quote may now be read with the block it is part of. (If it is also there by itself, something
                // must lead to it: see below.)
                val within = p < chapter.epigraphCount && found != null && squeezed(text) in squeezed(found)
                if (places[p]?.isPartOfBigger != (found != text)) add("[$c, $p] part of a bigger one: ${places[p]?.isPartOfBigger}")
                if (found != text && !within) add("[$c, $p] '${text.take(40)}' leads to [$to, ${numbers[p]}] '${found?.take(40)}'")
                // It stood before the chapter's own text and does not now. (New texts before it do not move it.)
                val moved = p < chapter.epigraphCount && texts.size > chapter.epigraphCount && numbers[p] >= numbers[chapter.epigraphCount]
                if (places[p]?.isMovedQuote != moved) add("[$c, $p] moved quote: ${places[p]?.isMovedQuote}, should be $moved")
            }
            // The text kept its order (a paragraph around another was read as that one again), and so did
            // quotes of the same words (others need not: a quote in a quote was read after the one around it).
            val rest = numbers.drop(chapter.epigraphCount)
            val sameWords = (0 until chapter.epigraphCount).groupBy({ texts[it] }, { numbers[it] }).values.map { it.distinct() }
            if (rest != rest.sorted() || sameWords.any { it != it.sorted() }) add("[$c] out of order: $numbers")
            for (p in today.paragraphs.indices - numbers.toSet()) {
                if (today.paragraphs[p] in texts) add("[$c] '${today.paragraphs[p].take(40)}' was there, but nothing leads to [$to, $p]")
            }
            // The ordinary chapter costs nothing.
            if (numbers == texts.indices.toList() && places.none { it?.isMovedQuote == true || it?.isPartOfBigger == true } && layout.chapters[c].paragraphs.moves != null) {
                add("[$c] keeps numbers that are what they were")
            }
        }
    }

    private fun squeezed(text: String) = text.filterNot { it.isWhitespace() }

    private companion object {
        const val FIXTURES = 62
    }
}
