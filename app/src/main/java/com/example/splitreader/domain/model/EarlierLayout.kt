package com.example.splitreader.domain.model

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
    )

    /** How many chapters the book had. */
    val chapterCount: Int get() = chapters.size

    /** How many paragraphs an old chapter had, 0 for one that did not exist. */
    fun paragraphCount(chapter: Int): Int = chapters.getOrNull(chapter)?.paragraphCount ?: 0

    /**
     * The place of an old (chapter, paragraph), or null when the book had none there. The start of a
     * chapter without paragraphs (a heading alone, pictures alone) counts as one.
     */
    fun placeOf(chapter: Int, paragraph: Int): Place? {
        val old = chapters.getOrNull(chapter) ?: return null
        if (paragraph !in 0 until maxOf(old.paragraphCount, 1)) return null
        val moves = old.moves ?: return Place(old.chapterNow, paragraph, isMovedQuote = false)
        return Place(old.chapterNow, moves.paragraphNow(paragraph), moves.isMovedQuote(paragraph))
    }

    override fun equals(other: Any?): Boolean = other is EarlierLayout
    override fun hashCode(): Int = 0
    override fun toString(): String = "EarlierLayout($chapterCount chapters)"

    companion object {
        /** Of a book that is numbered as it was. */
        fun unchanged(chapters: List<Chapter>) =
            EarlierLayout(chapters.mapIndexed { i, chapter -> EarlierChapter(i, chapter.paragraphs.size) })
    }
}

/** An old chapter: its number now, how many paragraphs it had, and, unless each has kept its number, their numbers now. */
class EarlierChapter(val chapterNow: Int, val paragraphCount: Int, val moves: ParagraphMoves? = null)

/**
 * The old paragraphs of one chapter, by number: [now] holds their numbers now. The first [quotes] of them
 * were quotes, put before the rest wherever they stood; today only the first [opening] paragraphs are.
 */
class ParagraphMoves(private val now: IntArray, private val quotes: Int = 0, private val opening: Int = 0) {
    val count: Int get() = now.size
    fun paragraphNow(paragraph: Int): Int = now[paragraph]
    fun isMovedQuote(paragraph: Int): Boolean = paragraph < quotes && now[paragraph] >= opening
}
