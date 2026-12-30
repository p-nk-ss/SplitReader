package com.example.splitreader.domain.model

import com.example.splitreader.fakes.renumberedBook
import org.junit.Assert.assertEquals
import org.junit.Test

/** Where a place and a bookmark of versionCode 32 lead today (the rules of docs/adr/0003). */
class CarriedPlaceTest {
    private val book = renumberedBook()
    private fun place(chapter: Int, paragraph: Int, offset: Int = 0) =
        book.carriedPlace(ReadingPosition(chapter, paragraph, offset)).position
    private fun mark(chapter: Int, paragraph: Int) = book.carriedMark(chapter, paragraph)

    @Test
    fun `a place follows its paragraph and keeps its offset`() {
        assertEquals(ReadingPosition(2, 1, 40), place(1, 3, 40)) // the chapter's first own paragraph
        assertEquals(ReadingPosition(1, 2, 0), place(0, 1))
        assertEquals("the chapter's last paragraph", ReadingPosition(4, 1, 7), place(3, 1, 7))
        assertEquals("into the first paragraph, not at the chapter's start", ReadingPosition(1, 1, 5), place(0, 0, 5))
    }

    @Test
    fun `a place on a quote that no longer opens the chapter goes to the chapter's start`() {
        assertEquals(ReadingPosition(2, 0, 0), place(1, 1, 40))
        assertEquals("one that does stays on it", ReadingPosition(2, 0, 12), place(1, 0, 12))
    }

    @Test
    fun `the start of a chapter stays its start, before a title that is new there`() {
        val titled = renumberedBook().let { it.copy(earlier = EarlierLayout(listOf(EarlierChapter(0, EarlierParagraphs(1))) + it.earlier.chapters)) }
        assertEquals(ReadingPosition(1, 0, 0), titled.carriedPlace(ReadingPosition(1, 0, 0)).position)
        assertEquals("a chapter without text", ReadingPosition(3, 0, 0), place(2, 0))
    }

    @Test
    fun `the start of the book stays the start of the book`() {
        assertEquals(CarriedPlace(ReadingPosition.START, 0f), book.carriedPlace(ReadingPosition.START))
        // The first text stood in the second chapter, and a chapter has come before both since.
        val empty = book.copy(earlier = EarlierLayout(listOf(EarlierChapter(3, EarlierParagraphs(0)), EarlierChapter(4, EarlierParagraphs(2)))))
        assertEquals(ReadingPosition.START, empty.carriedPlace(ReadingPosition(1, 0, 0)).position)
        // Still nothing to read before it: the place itself is kept.
        val same = Book("t", "a", listOf(Chapter(0, "A heading alone", emptyList()), Chapter(1, "One", listOf("p"))), "/b")
        assertEquals(ReadingPosition(1, 0, 0), same.carriedPlace(ReadingPosition(1, 0, 0)).position)
    }

    @Test
    fun `an offset into a paragraph that is part of a bigger one now is dropped`() {
        val opening = book.copy(earlier = EarlierLayout(listOf(EarlierChapter(4, EarlierParagraphs.of(intArrayOf(0, 1), parts = java.util.BitSet().apply { set(1) })))))
        assertEquals(ReadingPosition(4, 1, 0), opening.carriedPlace(ReadingPosition(0, 1, 40)).position)
    }

    @Test
    fun `a place the old book did not have is first put on the nearest it had`() {
        assertEquals(ReadingPosition(2, 3, 0), place(1, 99, 40))
        assertEquals("as version 32 opened it", ReadingPosition(4, 1, 0), place(99, 99, 40))
        assertEquals(ReadingPosition(4, 0, 0), place(99, 0, 40))
        assertEquals(ReadingPosition(3, 0, 0), place(2, 5, 40))
        assertEquals(ReadingPosition.START, place(-1, -1, 40))
    }

    @Test
    fun `without any old chapter the start it is`() {
        val unread = book.copy(earlier = EarlierLayout(emptyList()))
        assertEquals(CarriedPlace(ReadingPosition.START, 0f), unread.carriedPlace(ReadingPosition(3, 4, 5)))
        assertEquals("but a bookmark is not moved on a guess", CarriedMark(3, 4, isNearest = true), unread.carriedMark(3, 4))
    }

    @Test
    fun `the share read is counted in today's book`() {
        assertEquals(5f / 11, book.carriedPlace(ReadingPosition(1, 3, 40)).progress, 0.0001f)
    }

    @Test
    fun `a bookmark follows its paragraph, a moved quote and a chapter's first paragraph too`() {
        assertEquals(CarriedMark(1, 1), mark(0, 0)) // "a", not the new title before it
        assertEquals(CarriedMark(2, 2), mark(1, 1)) // the moved quote
        assertEquals(CarriedMark(2, 4), mark(1, 2)) // within a bigger paragraph
        assertEquals(CarriedMark(3, 0), mark(2, 0))
        assertEquals(CarriedMark(2, 3), mark(1, 5))
        assertEquals(CarriedMark(2, 3, isNearest = true), mark(1, 6))
        assertEquals(CarriedMark(4, 1, isNearest = true), mark(9, 9))
    }

    @Test
    fun `nothing moves in a book that is numbered as it was`() {
        val same = book.copy(earlier = EarlierLayout.unchanged(book.chapters))
        for ((c, chapter) in book.chapters.withIndex()) for (p in chapter.paragraphs.indices) {
            assertEquals(ReadingPosition(c, p, 9), same.carriedPlace(ReadingPosition(c, p, 9)).position)
            assertEquals(ReadingPosition(c, p, 0), same.carriedPlace(ReadingPosition(c, p, 0)).position)
            assertEquals(CarriedMark(c, p), same.carriedMark(c, p))
        }
    }
}
