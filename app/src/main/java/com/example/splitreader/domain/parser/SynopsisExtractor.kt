package com.example.splitreader.domain.parser

import com.example.splitreader.domain.parser.util.MarkupBudget
import com.example.splitreader.domain.parser.util.effectiveMaxDecompressed
import org.jsoup.Jsoup

/**
 * Builds the short "synopsis" teaser shown in the Library's Continue Reading hero.
 *
 * Prefers a real book description; falls back to the opening paragraph of the body.
 * Strips any HTML, collapses whitespace, and clamps to a teaser length so it stays
 * a few lines at most.
 */
object SynopsisExtractor {

    private const val MAX_LENGTH = 280
    private const val MIN_PARAGRAPH_LENGTH = 40
    private val WHITESPACE = Regex("\\s+")

    /** How much of a long text is parsed first. */
    private const val FIRST_PART = 4096

    /** What a cut in the middle of a tag or an entity (33 characters at most) may leave wrong at the end. */
    private const val CUT_MARGIN = 64

    /**
     * Strips HTML and collapses whitespace, trims, and returns null if blank.
     * When the text exceeds [MAX_LENGTH] it is clamped to [MAX_LENGTH], any trailing
     * `, . ; :` at the cut point is stripped, and an ellipsis is appended.
     * Null too when finding the text would take a tree of more than [maxWeight] bytes: [raw] may be
     * megabytes of markup that was escaped in the book, where nothing has weighed it.
     */
    fun normalize(raw: String?, maxWeight: Long = effectiveMaxDecompressed()): String? {
        if (raw.isNullOrBlank()) return null
        val text = openingText(raw, maxWeight) ?: return null
        if (text.isBlank()) return null
        return if (text.length <= MAX_LENGTH) {
            text
        } else {
            text.take(MAX_LENGTH).trimEnd().trimEnd(',', '.', ';', ':') + "…"
        }
    }

    /**
     * The text of [raw], or of as much of its beginning as holds more than a synopsis shows: a part is
     * parsed, then four times as much, until there is enough. A table is the one thing that can move
     * later text before earlier, so a text with one is parsed whole. Null when the next part's tree
     * would weigh more than [maxWeight].
     */
    private fun openingText(raw: String, maxWeight: Long): String? {
        var length = FIRST_PART
        while (true) {
            val whole = length >= raw.length
            val part = if (whole) raw else raw.substring(0, length)
            if (MarkupBudget.markupWeight(part.length) { part[it].code } > maxWeight) return null
            if (whole || !part.contains("<table", ignoreCase = true)) {
                val text = Jsoup.parse(part).text().replace(WHITESPACE, " ").trim()
                if (whole || text.length > MAX_LENGTH + CUT_MARGIN) return text
            }
            length = if (length > raw.length / 4) raw.length else length * 4
        }
    }

    /** [description] if present, else the first meaningful body paragraph — normalized. */
    fun build(description: String?, paragraphs: List<String>, maxWeight: Long = effectiveMaxDecompressed()): String? =
        normalize(description, maxWeight)
            ?: normalize(paragraphs.firstOrNull { it.trim().length >= MIN_PARAGRAPH_LENGTH }, maxWeight)
}
