package com.example.splitreader.domain.model

import java.util.BitSet

/**
 * Where the paragraphs of a book stood when the parser of versionCode 32 read it. Places, bookmarks,
 * notes and saved words of that time are numbered that way; this leads from their numbers to today's.
 * The parsers work it out from their reading rules in the same parse, never by comparing texts.
 *
 * Every old paragraph has a place now. A paragraph of today that no old one leads to is new.
 *
 * Only for carrying saved places over: it is never stored, and it says how the book was numbered, not
 * what is in it, so it makes no difference to the equality of two books.
 */
class EarlierLayout(internal val chapters: List<EarlierChapter>) {

    /** Where an old paragraph is now. */
    data class Place(
        val chapter: Int,
        val paragraph: Int,
        /** It stood among the quotes at the chapter's top and now stands where the book has it, further on. */
        val isMovedQuote: Boolean,
        /** It is now part of a bigger paragraph (a quote read with the list item it is in): an offset into it says nothing. */
        val isPartOfBigger: Boolean = false,
    )

    /** How many chapters the book had. */
    val chapterCount: Int get() = chapters.size

    /** How many paragraphs an old chapter had, 0 for one that did not exist. */
    fun paragraphCount(chapter: Int): Int = chapters.getOrNull(chapter)?.paragraphs?.count ?: 0

    /**
     * The place of an old (chapter, paragraph), or null when the book had none there. The start of a
     * chapter without paragraphs (a heading alone, pictures alone) counts as one.
     */
    fun placeOf(chapter: Int, paragraph: Int): Place? {
        val old = chapters.getOrNull(chapter) ?: return null
        if (paragraph !in 0 until maxOf(old.paragraphs.count, 1)) return null
        val moves = old.paragraphs.moves ?: return Place(old.chapterNow, paragraph, isMovedQuote = false)
        return Place(old.chapterNow, moves.paragraphNow(paragraph), moves.isMovedQuote(paragraph), moves.isPartOfBigger(paragraph))
    }

    override fun equals(other: Any?): Boolean = other is EarlierLayout
    override fun hashCode(): Int = 0
    override fun toString(): String = "EarlierLayout($chapterCount chapters)"

    companion object {
        /** Of a book that is numbered as it was. */
        fun unchanged(chapters: List<Chapter>) =
            EarlierLayout(chapters.mapIndexed { i, chapter -> EarlierChapter(i, EarlierParagraphs(chapter.paragraphs.size)) })
    }
}

/** An old chapter: its number now and its paragraphs. */
class EarlierChapter(val chapterNow: Int, val paragraphs: EarlierParagraphs)

/** How many paragraphs a chapter had and, unless each has kept its number, their numbers now. */
class EarlierParagraphs(val count: Int, val moves: ParagraphMoves? = null) {
    companion object {
        /** All but the last as in [ParagraphMoves], which is kept only when it says anything. */
        fun of(now: IntArray, quotes: Int = 0, opening: Int = 0, parts: BitSet? = null): EarlierParagraphs {
            val anyParts = parts?.takeUnless { it.isEmpty }
            val isAsItWas = anyParts == null && now.indices.all { now[it] == it }
            return EarlierParagraphs(now.size, if (isAsItWas) null else ParagraphMoves(now, quotes, opening, anyParts))
        }
    }
}

/**
 * The old paragraphs of one chapter, by number: [now] holds their numbers now. The first [quotes] of them
 * were quotes, put before the rest wherever they stood; today those from [opening] on, the number of the
 * chapter's own first paragraph, are not. [parts]: those that are part of a bigger paragraph now.
 */
class ParagraphMoves(
    private val now: IntArray,
    private val quotes: Int = 0,
    private val opening: Int = 0,
    private val parts: BitSet? = null,
) {
    fun paragraphNow(paragraph: Int): Int = now[paragraph]
    fun isMovedQuote(paragraph: Int): Boolean = paragraph < quotes && now[paragraph] >= opening
    fun isPartOfBigger(paragraph: Int): Boolean = parts?.get(paragraph) == true
}
