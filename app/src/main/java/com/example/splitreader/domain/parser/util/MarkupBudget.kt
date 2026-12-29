package com.example.splitreader.domain.parser.util

/**
 * Keeps a book's markup inside the memory budget its text already counts against
 * ([effectiveMaxDecompressed]). The size of the text does not bound what is built from it: `<p>a</p>`
 * is 8 bytes and about 300 in memory, so a book of a few KB that unpacks to 60 MB of it took
 * gigabytes. [held] is the text in memory, in bytes, and stays within [limit], a quarter of the heap.
 * With what is there only for a while -- a document's tree -- it may reach twice that, half the heap:
 * the densest markup measured (`a<p>` over and over) runs out of memory at 0.55 of it.
 *
 * Every size here is an estimate made before the thing itself is built. One crafted shape costs more
 * than it says: formatting tags left open, which jsoup opens again in every later paragraph (up to 16
 * times the tag weight).
 */
class MarkupBudget(private val limit: Long, private var held: Long) {
    /** The weight of the last document's tree. */
    private var tree = 0L

    /** Called before the tree of [document] is built. The tree is gone before the next one: it is not added up. */
    fun beforeTree(document: ByteArray) = beforeTree(markupWeight(document.size) { document[it].toInt() })

    fun beforeTree(document: String) = beforeTree(markupWeight(document.length) { document[it].code })

    private fun beforeTree(weight: Long) {
        tree = weight
        require(passing = weight)
    }

    /** Called before [text] is cut into chapters: each piece starts at a tag. */
    fun beforeSplit(text: String) = require(passing = text.count { it == '<' } * ITEM_WEIGHT)

    /** [items] paragraphs and pictures that stay in memory until the book is complete. */
    fun keep(items: Int) {
        held += items * ITEM_WEIGHT
        require()
    }

    /**
     * Called before the paragraphs of nested blockquotes are gathered: [items] paragraphs of [chars]
     * characters in all that v25's rule, which decides whether there is a chapter, will read a second
     * time and more while the tree is there. The chapter keeps each text once; the repeats are counted
     * as if it kept them and gathered them twice, as it did: more than there is, never less.
     */
    fun beforeRepeats(items: Long, chars: Long) {
        val text = chars * Char.SIZE_BYTES
        val paragraphs = items * ITEM_WEIGHT
        held += text
        require(staying = paragraphs, passing = tree + text + paragraphs)
    }

    /** Called before the [runs]-th element for bare text joins the last document's tree. */
    fun beforeBareText(runs: Int) = require(passing = tree + runs * TAG_WEIGHT)

    /** [staying] is about to be held as well; [passing] is there for a while beside all that. */
    private fun require(staying: Long = 0, passing: Long = 0) {
        val text = held + staying
        if (text > limit || text + passing > 2 * limit) throw BookTooLargeException("Book is too large to open safely.")
    }

    companion object {
        /**
         * Bytes per `<`. Measured with jsoup 1.17.2 on a 64-bit JVM: 131-134 for an element with its
         * text, whether its end tag is written or not (66 per `<` when it is).
         */
        const val TAG_WEIGHT = 160L

        /** Bytes per attribute separator. Measured: 26-47 for a bare attribute (one), 152 for `class="calibre1"` (three). */
        const val ATTRIBUTE_WEIGHT = 48L

        /** Bytes a paragraph, a picture or a piece of a MOBI takes beside its text (measured: 55). */
        const val ITEM_WEIGHT = 64L

        /**
         * The memory the tree of a document will take beside its text: every `<` (a start tag, an end
         * tag, a comment) and, inside tags, every whitespace, `/`, `"` and `'`, one of which precedes
         * each attribute. "Inside a tag" is any stretch between two angle brackets but one that starts
         * at `>` and ends at `<`; quotes are not followed, so none can hide what comes after it.
         */
        internal inline fun markupWeight(length: Int, charAt: (Int) -> Int): Long {
            var tags = 0L
            var attributes = 0L
            var separators = 0L // since the last angle bracket
            var last = '>'.code
            for (i in 0 until length) {
                when (val c = charAt(i)) {
                    '<'.code, '>'.code -> {
                        if (last == '<'.code || c == '>'.code) attributes += separators
                        if (c == '<'.code) tags++
                        separators = 0
                        last = c
                    }
                    ' '.code, '\n'.code, '\r'.code, '\t'.code, 0x0C, '/'.code, '"'.code, '\''.code -> separators++
                }
            }
            if (last == '<'.code) attributes += separators
            return tags * TAG_WEIGHT + attributes * ATTRIBUTE_WEIGHT
        }
    }
}
