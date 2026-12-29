package com.example.splitreader.fakes

import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.Chapter
import com.example.splitreader.domain.model.EarlierChapter
import com.example.splitreader.domain.model.EarlierLayout
import com.example.splitreader.domain.model.EarlierParagraphs
import com.example.splitreader.domain.model.ParagraphMoves
import java.util.BitSet

/**
 * A book numbered otherwise in versionCode 32, with every way a paragraph can have moved:
 *
 *     today                              versionCode 32
 *     0  a chapter that was missing      -
 *     1  [title, a, b]                   0  [a, b]
 *     2  [q, x, moved, y, big z]         1  [q, moved, z | x, y, y again]   quotes first, z by itself
 *     3  a heading alone                 2  the same
 *     4  [end, last]                     3  [end, last]
 */
internal fun renumberedBook(uri: String = "/b/renumbered") = Book(
    title = "T", author = "A", filePath = uri,
    chapters = listOf(
        listOf("missing"), listOf("title", "a", "b"), listOf("q", "x", "moved", "y", "big z"), emptyList(), listOf("end", "last"),
    ).mapIndexed { i, texts -> Chapter(index = i, title = "C$i", paragraphs = texts) },
    earlier = EarlierLayout(
        listOf(
            EarlierChapter(1, EarlierParagraphs.of(intArrayOf(1, 2))),
            EarlierChapter(2, EarlierParagraphs.of(intArrayOf(0, 2, 4, 1, 3, 3), quotes = 3, opening = 1, parts = BitSet().apply { set(2) })),
            EarlierChapter(3, EarlierParagraphs(0)),
            EarlierChapter(4, EarlierParagraphs(2)),
        )
    ),
)

/** The book, but asking where a paragraph of its old chapter [chapter] is now fails: a fault in the parser. */
internal fun Book.lostIn(chapter: Int) = copy(
    earlier = EarlierLayout(earlier.chapters.mapIndexed { i, old ->
        if (i == chapter) EarlierChapter(old.chapterNow, EarlierParagraphs(old.paragraphs.count, ParagraphMoves(intArrayOf()))) else old
    })
)

internal fun Book.textAt(chapter: Int, paragraph: Int): String? = chapters.getOrNull(chapter)?.paragraphs?.getOrNull(paragraph)
