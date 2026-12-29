package com.example.splitreader.domain.model

/**
 * In whose numbers a saved (chapter, paragraph) is. The parsers of this version number the
 * paragraphs of many books otherwise than those of versionCode 32 did ([EarlierLayout]), so whatever
 * stores such numbers also stores which of the two they are -- in the same write, always.
 */
object BookLayout {
    /** As versionCode 32 numbered them. What a store without a mark holds: nothing marked them then. */
    const val V32 = 0

    /** As the parsers do today. */
    const val TODAY = 1
}

/** A saved place in today's numbers, and the share of the book it is at. */
data class CarriedPlace(val position: ReadingPosition, val progress: Float)

/** The paragraph a bookmark, note or saved word is on, in today's numbers. */
data class CarriedMark(
    val chapter: Int,
    val paragraph: Int,
    /**
     * A guess: the old book had no such paragraph (its file has changed since) and this is the nearest
     * it had, or where the paragraph went could not be worked out ([sameNumber]).
     */
    val isNearest: Boolean = false,
)

/**
 * Where a reader who was at [then] in versionCode 32 goes on. It follows its paragraph, except where
 * that would skip text the reader has not seen: a quote that stood at the chapter's top and now stands
 * further on, and the chapter's very start (a title or an epigraph may stand before it now), lead to
 * the start of the chapter; the book's start stays the book's start.
 */
fun Book.carriedPlace(then: ReadingPosition): CarriedPlace {
    val now = placeToday(then).coercedTo(this)
    return CarriedPlace(now, progressAt(now))
}

private fun Book.placeToday(then: ReadingPosition): ReadingPosition {
    val (chapter, paragraph) = earlier.nearest(then.chapter, then.paragraph) ?: return ReadingPosition.START
    // An offset into another paragraph than the one it was saved for says nothing.
    val offset = if (chapter == then.chapter && paragraph == then.paragraph) then.offset else 0
    val place = earlier.placeOf(chapter, paragraph) ?: return ReadingPosition.START
    val wasAtChapterStart = paragraph == 0 && offset == 0
    val wasAtStart = wasAtChapterStart && (0 until chapter).all { earlier.paragraphCount(it) == 0 }
    val now = when {
        wasAtChapterStart || place.isMovedQuote -> ReadingPosition(place.chapter, 0, 0)
        place.isPartOfBigger -> ReadingPosition(place.chapter, place.paragraph, 0)
        else -> ReadingPosition(place.chapter, place.paragraph, offset)
    }
    return if (wasAtStart && !isAtStart(now)) ReadingPosition.START else now
}

/**
 * Where the paragraph (chapter, paragraph) of versionCode 32 is now, for what the reader left on it:
 * it follows the paragraph, a quote too. Numbers of a book that version could not read stay as they are.
 */
fun Book.carriedMark(chapter: Int, paragraph: Int): CarriedMark {
    val old = earlier.nearest(chapter, paragraph) ?: return CarriedMark(chapter, paragraph, isNearest = true)
    val place = earlier.placeOf(old.first, old.second) ?: return CarriedMark(chapter, paragraph, isNearest = true)
    return CarriedMark(place.chapter, place.paragraph, isNearest = old != chapter to paragraph)
}

/**
 * Where a reader who was at [then] goes on when [carriedPlace] fails: at the start of the chapter with
 * that number. Never at the paragraph with the old number, which may be any other.
 */
fun Book.chapterStart(then: ReadingPosition): CarriedPlace {
    val start = ReadingPosition(then.chapter, 0, 0).coercedTo(this)
    return CarriedPlace(start, progressAt(start))
}

/** Where a mark stays when [carriedMark] fails: at its old number, or the nearest there is today. */
fun Book.sameNumber(chapter: Int, paragraph: Int): CarriedMark {
    val same = ReadingPosition(chapter, paragraph, 0).coercedTo(this)
    return CarriedMark(same.chapter, same.paragraph, isNearest = true)
}

/** The (chapter, paragraph) the old book had that is nearest to this one; null when it had no chapters. */
private fun EarlierLayout.nearest(chapter: Int, paragraph: Int): Pair<Int, Int>? {
    if (chapterCount == 0) return null
    val c = chapter.coerceIn(0, chapterCount - 1)
    return c to paragraph.coerceIn(0, (paragraphCount(c) - 1).coerceAtLeast(0))
}
