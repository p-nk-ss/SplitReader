package com.example.splitreader.domain.parser

import com.example.splitreader.domain.model.EarlierParagraphs
import com.example.splitreader.domain.parser.util.MarkupBudget
import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.select.NodeFilter
import org.jsoup.select.NodeTraversor
import org.jsoup.select.NodeVisitor

/**
 * Shared HTML → chapter-content extraction used by every HTML-based format (EPUB, MOBI).
 *
 * Splits a single HTML document into a heading title plus three runs of paragraphs, each in document
 * order: what stands *before* the chapter heading (a headless lead-in chapter), the epigraph (the
 * quotes between the heading and the first other text) and the rest of the chapter — applying the
 * same heuristics across formats.
 */
object HtmlChapterExtractor {

    /** Substring markers used to heuristically detect epigraph/verse blocks by CSS class name. */
    private val EPIGRAPH_KEYWORDS = listOf(
        "epigraph", "epigraf",
        "poem", "stih", "verse", "stanza",
        "quote", "cite", "citation",
        "litany", "poetry",
    )

    /** h1–h6: the FIRST h1–h3 in a file is the chapter heading (unchanged); every other heading
     * tag — later h1–h3, or h4–h6 anywhere — is read as an ordinary paragraph (see [blockText]). */
    private val HEADING_TAGS = setOf("h1", "h2", "h3", "h4", "h5", "h6")

    /** An inline image reference. [src] is the raw HTML src/href; [anchorParagraph] indexes into the
     * chapter's paragraphs (epigraph + main), before which the image renders. */
    data class ImageRef(
        val src: String,
        val anchorParagraph: Int,
        /** It stands after the file's chapter heading. (Not: before it, or in a file without one.) */
        val isAfterHeading: Boolean = false,
    )

    data class Result(
        val headingTitle: String?,
        val preHeadingParagraphs: List<String>,
        /** The quotes and verse the chapter opens with; [mainParagraphs] follow, later quotes among them. */
        val epigraphParagraphs: List<String>,
        val mainParagraphs: List<String>,
        val imageRefs: List<ImageRef> = emptyList(),
        /** The lead-in's paragraphs of versionCode 32, and the chapter's (all quotes first, then the rest), in epigraph + main now. */
        val earlierLeadIn: EarlierParagraphs = EarlierParagraphs(preHeadingParagraphs.size),
        val earlier: EarlierParagraphs = EarlierParagraphs(epigraphParagraphs.size + mainParagraphs.size),
    ) {
        val isEmpty: Boolean
            get() = headingTitle == null &&
                preHeadingParagraphs.isEmpty() &&
                epigraphParagraphs.isEmpty() &&
                mainParagraphs.isEmpty()

        /** The paragraphs and image references held, for the memory budget (MarkupBudget.keep). */
        val itemCount: Int
            get() = preHeadingParagraphs.size + epigraphParagraphs.size + mainParagraphs.size + imageRefs.size

        /** No heading and no text, only images: a plate, cover or title page. */
        val isImageOnly: Boolean get() = isEmpty && imageRefs.isNotEmpty()
    }

    /** Parses raw HTML bytes (with declared encoding fallback to UTF-8). What it repeats counts against [budget]. */
    fun parse(content: ByteArray, budget: MarkupBudget? = null): Result =
        parse(Jsoup.parse(content.inputStream(), "UTF-8", ""), budget)

    /** Parses an HTML/XHTML fragment or document supplied as a string. */
    fun parse(html: String, budget: MarkupBudget? = null): Result = parse(Jsoup.parse(html), budget)

    private fun parse(doc: org.jsoup.nodes.Document, budget: MarkupBudget?): Result {
        // Project Gutenberg boilerplate/license is wrapped in stable containers; remove it so only
        // the actual book text remains (no-op for non-Gutenberg HTML — selectors won't match).
        doc.select(
            "div.pg-boilerplate, #pg-header, #pg-footer, #project-gutenberg-license, " +
                "#pg-start-separator, #pg-end-separator",
        ).remove()
        val body = doc.body() ?: return Result(null, emptyList(), emptyList(), emptyList())
        val headingEl = body.selectFirst("h1, h2, h3")
        // Before anything is gathered: only a file with a heading reads its quotes by level.
        if (headingEl != null && budget != null) countRepeats(body, headingEl, budget)
        // Decided ONCE per document (not per row/cell — see findContentsTables): which tables are
        // tables of contents or plate lists, so none of their rows is text to read.
        val contentsTables = if (headingEl != null) findContentsTables(body) else emptySet()
        // Decided ONCE per document, same spirit, for <ul>/<ol>: a list where (nearly) every item is
        // a link elsewhere (Don Quixote's list-formatted tables of contents) is never text to read.
        val tocLists = findTocLists(body)
        // Rows join the paragraphs only where the text lives in tables (see readsTables), and only
        // after a heading: a file with a heading was always one chapter, so the book's chapters stay
        // as they were. A headless table file, or rows before the heading, would add a chapter and
        // renumber every chapter after it — and chapter indices are saved too.
        val readRows = headingEl != null && readsTables(body, contentsTables)

        // A small image inside a paragraph of text is a glyph (a Gutenberg drop cap "C"), not an
        // illustration: keep its letter in the text instead of a full-width image after it. Applies
        // everywhere (heading or heading-less file) since it only ever touches text already inside a
        // <p> with other content — it never turns an empty <p> into text.
        for (glyph in imagesInParagraphs(body)) {
            if (!looksLikeGlyph(glyph)) continue
            val p = glyph.closest("p") ?: continue
            if (p.text().isNotBlank()) glyph.replaceWith(org.jsoup.nodes.TextNode(glyph.attr("alt").trim()))
        }

        return if (headingEl == null) {
            parseHeadingless(body, tocLists, budget)
        } else {
            parseWithHeading(body, headingEl, contentsTables, tocLists, readRows, budget)
        }
    }

    /*
     * CHAPTER STRUCTURE IS v25's (12e9c6f), ALWAYS. Chapter indices are saved (positions, bookmarks,
     * excerpts), so whether a file yields a chapter, an image-only page (whose pictures open the next
     * chapter), or an untitled lead-in chapter before its heading must never change. v26 reads more
     * kinds of block (later headings, lists, pre, dd/dt, text divs), so each of those three decisions
     * is gated on "did v25 find text here", computed by v25's own rule ([legacyHeadingless],
     * [legacyWithHeading]) — never on the block type:
     *  - v25 found no text → v25's result stands (empty, or image-only with every image);
     *  - v25 found text but v26 finds none (a contents list of `<li><p><a>` that v26 skips) → v25's
     *    paragraphs stand;
     *  - otherwise v26's richer paragraphs (only paragraph indices inside the chapter shift).
     */

    /** A file without an h1–h3: one chapter of paragraphs, or nothing / an image page (see above). */
    private fun parseHeadingless(body: Element, tocLists: Set<Element>, budget: MarkupBudget?): Result {
        val legacy = legacyHeadingless(body)
        if (legacy.mainParagraphs.isEmpty()) return legacy
        val captions = BareText.mark(body, captionsOnly = true, budget)

        // Candidates in document order: headings, <p>, <li>, <pre>, <dd>/<dt> and leaf div/section text
        // blocks (some Gutenberg editions set a chapter's text in divs, not <p> — the illustrated
        // "Alice", ebook 28885). A blockquote is read by the blocks in it too, or as a leaf itself.
        val elements = body.select("h1, h2, h3, h4, h5, h6, p, li, pre, dd, dt, div, section, blockquote, img, image, ${BareText.TAG}")
        val noRows: Set<Element> = emptySet()
        val texts = arrayOfNulls<String>(elements.size)
        val readWhole = identitySet()
        for ((i, el) in elements.withIndex()) {
            texts[i] = when {
                isImageTag(el) || (el.tagName() == BareText.TAG && el !in captions) -> null
                el in captions -> captions.getValue(el).let { if (isAround(it.block) { block -> block in readWhole }) null else it.text }
                else -> blockText(el, tocLists, noRows)?.also { readWhole.add(el) }
            }
        }
        // versionCode 32 did not read a leaf blockquote, nor a leaf div in one, nor bare text.
        val isNew = BooleanArray(elements.size) { i ->
            val el = elements[i]
            texts[i] != null && (el in captions || el.tagName() == "blockquote" || ((el.tagName() == "div" || el.tagName() == "section") && hasAncestor(el, BLOCKQUOTE)))
        }
        val merge = mergeDropCaps(elements, Array(elements.size) { i -> texts[i].takeUnless { isNew[i] } }) { false }

        val paras = mutableListOf<String>()
        val refs = mutableListOf<ImageRef>()
        val old = mutableListOf<Int>()
        for ((i, el) in elements.withIndex()) {
            when {
                merge.skipImage[i] -> Unit
                isImageTag(el) -> imageSrc(el)?.let { refs.add(ImageRef(it, paras.size)) }
                else -> texts[i]?.let {
                    if (!isNew[i]) old.add(paras.size)
                    paras.add((merge.prefix[i] ?: "") + it)
                }
            }
        }
        if (old.isEmpty()) return legacy
        val images = refs.map { it.copy(anchorParagraph = minOf(it.anchorParagraph, paras.size)) }
        return Result(null, emptyList(), emptyList(), paras, images, earlier = EarlierParagraphs.of(old.toIntArray()))
    }

    /** v25's heading-less rule, verbatim: `<p>` text (else div/section/blockquote own text > 20 chars). */
    private fun legacyHeadingless(body: Element): Result {
        val paras = mutableListOf<String>()
        val refs = mutableListOf<ImageRef>()
        for (el in body.select("p, img, image")) {
            if (el.tagName() == "p") {
                el.text().trim().takeIf { it.isNotBlank() }?.let(paras::add)
            } else {
                imageSrc(el)?.let { refs.add(ImageRef(it, paras.size)) }
            }
        }
        if (paras.isEmpty()) {
            paras += body.select("div, section, blockquote")
                .map { it.ownText().trim() }.filter { it.length > 20 }
        }
        return Result(null, emptyList(), emptyList(), paras, refs.map { it.copy(anchorParagraph = minOf(it.anchorParagraph, paras.size)) })
    }

    /** A file with a chapter heading: an optional lead-in chapter, then the chapter (see above). */
    private fun parseWithHeading(
        body: Element,
        headingEl: Element,
        contentsTables: Set<Element>,
        tocLists: Set<Element>,
        readRows: Boolean,
        budget: MarkupBudget?,
    ): Result {
        val headingTitle = headingEl.text().takeIf { it.isNotBlank() }
        val bare = BareText.mark(body, captionsOnly = false, budget)
        val elements = body.select(
            "h1, h2, h3, h4, h5, h6, blockquote, p, li, pre, dd, dt, div, section, img, image, ${BareText.TAG}" + if (readRows) ", tr" else "",
        )
        val legacy = legacyWithHeading(elements, headingTitle, contentsTables)
        val headingIdx = elements.indexOfFirst { it === headingEl }
        // The lead-in (before the heading) is read with the new block types only where v25 already
        // made it a chapter: Gutenberg's own "other editions of this ebook" notice is an h4 outside
        // the boilerplate containers right before the title heading (alice-illustrated, ebook
        // 28885) — reading it would add a chapter and renumber every chapter after it.
        val leadInIsChapter = legacy.preHeadingParagraphs.isNotEmpty()

        // What each element contributes, decided once (also used by the drop-cap lookahead, so a
        // drop cap only ever merges into text that is actually read).
        val rowsRead = identitySet()
        val quotes = Quotes(headingIdx, headingEl)
        val texts = arrayOfNulls<String>(elements.size)
        val isQuote = BooleanArray(elements.size)
        val inQuote = BooleanArray(elements.size) // of these, those in a blockquote or one themselves
        for ((i, el) in elements.withIndex()) {
            val tag = el.tagName()
            val after = i > headingIdx
            when {
                i == headingIdx || isImageTag(el) || (!after && !leadInIsChapter) || (tag == BareText.TAG && el !in bare) -> Unit
                el in bare -> {
                    val text = bare.getValue(el)
                    texts[i] = if (quotes.readWith(el, i, holdsList = false, parent = text.block) == null) text.text else null
                    inQuote[i] = isAround(text.block) { it.tagName() == "blockquote" }
                    isQuote[i] = inQuote[i]
                }
                tag == "blockquote" -> {
                    texts[i] = quotes.textOfQuote(el, i)
                    isQuote[i] = true
                    inQuote[i] = true
                }
                // What is in a blockquote is read block by block, as outside one, unless the
                // blockquote is read whole; an item inside it with its paragraphs, as any item is.
                hasAncestor(el, BLOCKQUOTE) -> {
                    texts[i] = when {
                        quotes.readWith(el, i) != null -> null
                        tag == "p" -> el.text().trim().takeIf { it.isNotBlank() }
                        tag == "tr" -> if (after && !hasAncestor(el, ITEM_TAGS)) rowText(el, contentsTables)?.also { rowsRead.add(el) } else null
                        else -> blockText(el, tocLists, rowsRead)
                    }
                    isQuote[i] = true
                    inQuote[i] = true
                }
                // A table in a list item is read with that item — never twice. Rows come before their
                // cells' blocks in document order, so rowsRead is complete for a cell's blocks by the
                // time they come.
                tag == "tr" -> if (after && !hasAncestor(el, ITEM_TAGS)) {
                    texts[i] = rowText(el, contentsTables)?.also { rowsRead.add(el) }
                }
                else -> {
                    texts[i] = blockText(el, tocLists, rowsRead)
                    // Only a <p> outside a blockquote is ever taken for a quote by its looks: verse set
                    // in divs (Gutenberg's div.poem > div.stanza, Dracula's "Denn die Todten reiten
                    // schnell") and every other block type is ordinary text of the chapter.
                    isQuote[i] = texts[i] != null && tag == "p" && looksLikeEpigraph(el)
                }
            }
            if (texts[i] != null && el !in bare) quotes.noteRead(el, i)
        }
        // An initial passes over what is new to the next block, as before: bare text, and before the
        // heading the quotes.
        val initialsGoTo = Array(elements.size) { j -> texts[j].takeUnless { elements[j] in bare || (inQuote[j] && j < headingIdx) } }
        val merge = mergeDropCaps(elements, initialsGoTo) { j ->
            j == headingIdx || elements[j].tagName().let { (it == "blockquote" && j > headingIdx) || (it == "tr" && texts[j] != null) }
        }

        val leadIn = Flow()
        val leadingImageRefs = mutableListOf<ImageRef>() // before the heading: they open the chapter
        val chapter = Flow()
        val places = IntArray(elements.size) // in the chapter, of the texts after the heading
        for ((i, el) in elements.withIndex()) {
            val after = i > headingIdx
            when {
                i == headingIdx || merge.skipImage[i] -> Unit
                isImageTag(el) -> imageSrc(el)?.let { if (after) chapter.image(it) else leadingImageRefs.add(ImageRef(it, 0)) }
                else -> texts[i]?.let { t ->
                    val text = (merge.prefix[i] ?: "") + t
                    if (after) places[i] = chapter.text(text, isQuote[i], el in bare) else leadIn.text(text, inQuote[i], el in bare)
                }
            }
        }

        // The quotes in either are new: whether the blocks have text is asked of the others.
        val earlierLeadIn = leadIn.earlier(OldQuotes())
        val leadInStands = earlierLeadIn.count > 0
        val pre = if (leadInStands) leadIn.all() else legacy.preHeadingParagraphs
        val earlierPre = if (leadInStands) earlierLeadIn else EarlierParagraphs(pre.size)
        // A heading without text (an image in an <h1>) makes the chapter exist only through its
        // paragraphs — so whether it has any is v25's call too.
        val legacyHasBody = legacy.epigraphParagraphs.isNotEmpty() || legacy.mainParagraphs.isNotEmpty()
        val earlier = chapter.earlier(if (inQuote.any { it }) quotes.asReadBefore(elements, isQuote, inQuote, texts, merge.prefix).at(places) else null)
        if (headingTitle == null && (earlier.count == 0 || !legacyHasBody)) {
            val old = legacyFlow(elements, headingIdx, contentsTables)
            return Result(null, pre, old.epigraph(), old.main(), leadingImageRefs + old.images, earlierPre, old.earlier())
        }
        return Result(headingTitle, pre, chapter.epigraph(), chapter.main(), leadingImageRefs + chapter.images, earlierPre, earlier)
    }

    /** A chapter's paragraphs and pictures as they come in the document. */
    private class Flow {
        private val paragraphs = mutableListOf<String>()
        private val quotes = java.util.BitSet()
        private val bare = java.util.BitSet()
        private var opening = 0
        val images = mutableListOf<ImageRef>()

        /** Returns the paragraph's number. */
        fun text(text: String, isQuote: Boolean, isBare: Boolean = false): Int {
            if (isQuote && opening == paragraphs.size) opening++
            if (isBare) bare.set(paragraphs.size)
            if (isQuote) quotes.set(paragraphs.size)
            paragraphs.add(text)
            return paragraphs.lastIndex
        }

        fun image(src: String) {
            images.add(ImageRef(src, paragraphs.size, isAfterHeading = true))
        }

        /** The quotes before the first other text; a picture does not end them. */
        fun epigraph(): List<String> = paragraphs.take(opening)
        fun main(): List<String> = paragraphs.drop(opening)
        fun all(): List<String> = paragraphs

        /**
         * versionCode 32 put every quote of the chapter first and the rest after them, without the bare
         * text. [oldQuotes]: the quotes it read, in its order, where that is not simply each of them once.
         */
        fun earlier(oldQuotes: OldQuotes? = null): EarlierParagraphs {
            if (oldQuotes == null && bare.isEmpty && quotes.cardinality() == opening) return EarlierParagraphs(paragraphs.size)
            val old = oldQuotes?.numbers ?: quotes.stream().toArray().asList()
            val rest = paragraphs.indices.filterNot { quotes.get(it) || bare.get(it) }
            return EarlierParagraphs.of((old + rest).toIntArray(), old.size, rest.firstOrNull() ?: paragraphs.size, oldQuotes?.parts)
        }
    }

    /** The quotes versionCode 32 read, in its order: where each is now, and which are [parts] of a bigger text there. */
    private class OldQuotes(val numbers: List<Int> = emptyList(), val parts: java.util.BitSet? = null) {
        fun at(places: IntArray) = OldQuotes(numbers.map { places[it] }, parts)
    }

    /**
     * The blockquotes of a file with a heading, each text read once. A blockquote is read by the blocks
     * in it, those of the blockquotes inside it included, or whole when no paragraph in it has text; so
     * a blockquote without paragraphs inside one that has some is still read, in its own place. What
     * stands in a block of the chapter that is read with it (an item, a paragraph, a quote read whole)
     * is read there. Elements are asked about in document order: what is around one is decided before it.
     */
    private class Quotes(private val headingIdx: Int, private val heading: Element) {
        private val quotes = identitySet() // after the heading
        private val read = java.util.IdentityHashMap<Element, Int>()

        /** [el], the [index]-th element, is read as a paragraph with all the text in it, nested lists apart for an item. */
        fun noteRead(el: Element, index: Int) { read[el] = index }

        /** The whole text of the [index]-th element, a blockquote; null when it is read by its blocks or with another. */
        fun textOfQuote(quote: Element, index: Int): String? {
            if (index > headingIdx) quotes.add(quote) else if (heading.parents().any { it === quote }) return null
            if (quote.select("p").any { it.text().isNotBlank() }) return null
            // In an item, one with a list was read once more, whole; before the heading none was, and the
            // items of its list are read by themselves.
            val leftOut = index > headingIdx && holdsList(quote)
            return quote.text().trim().takeIf { it.isNotBlank() && readWith(quote, index, leftOut) == null }
        }

        /**
         * The quotes of the chapter as versionCode 32 read them, each as the element it is read with now:
         * the paragraphs of every blockquote, so those of one in another once more for each around them.
         */
        fun asReadBefore(
            elements: List<Element>,
            isQuote: BooleanArray,
            inQuote: BooleanArray,
            texts: Array<String?>,
            initials: Array<String?>,
        ): OldQuotes {
            val old = mutableListOf<Int>()
            val parts = java.util.BitSet()
            fun add(el: Element) {
                val index = read[el] ?: readWith(el, elements.size) ?: return
                if (index != read[el] && (initials[index] != null || texts[index]!!.length > el.text().trim().length)) parts.set(old.size)
                old.add(index)
            }
            for (i in headingIdx + 1 until elements.size) {
                val el = elements[i]
                if (el in quotes) {
                    val paragraphs = el.select("p").filter { it in read || it.text().isNotBlank() }
                    if (paragraphs.isNotEmpty()) paragraphs.forEach(::add) else if (el.text().isNotBlank()) add(el)
                } else if (isQuote[i] && texts[i] != null && !inQuote[i]) {
                    old.add(i)
                }
            }
            return OldQuotes(old, parts)
        }

        /** The element around [el], the [elIndex]-th, whose text [el]'s is part of, by its index; on the same side of the heading. */
        fun readWith(el: Element, elIndex: Int, holdsList: Boolean = holdsList(el), parent: Element? = el.parent()): Int? {
            // An item leaves out the lists in it (itemOwnText): one around [el], or one that is in [el].
            var inList = holdsList
            var around = parent
            while (around != null) {
                val tag = around.tagName()
                val index = read[around]?.takeIf { it > headingIdx || elIndex < headingIdx }
                val leavesOut = when (tag) {
                    in ITEM_TAGS -> inList
                    // A number in its last cell (rowText), which only a quote ever showed.
                    "tr" -> index != null && el.tagName() == "blockquote" && el.text().trim().all { it.isDigit() }
                    else -> false
                }
                if (index != null && !leavesOut) return index
                if (tag in LIST_TAGS) inList = true
                around = around.parent()
            }
            return null
        }

        private fun holdsList(el: Element) = el.select("ul, ol, dl").any { it.text().isNotBlank() }
    }

    private fun identitySet(): MutableSet<Element> = java.util.Collections.newSetFromMap(java.util.IdentityHashMap())

    /**
     * The chapter by v25's rule ([legacyWithHeading], which decides that there is one) in document
     * order, for a file where v26's blocks have no text: so there is no blockquote with text either.
     */
    private fun legacyFlow(elements: List<Element>, headingIdx: Int, contentsTables: Set<Element>): Flow {
        val chapter = Flow()
        for (el in elements.subList(headingIdx + 1, elements.size)) {
            when {
                isImageTag(el) -> imageSrc(el)?.let(chapter::image)
                hasAncestor(el, BLOCKQUOTE) -> Unit
                el.tagName() == "tr" -> rowText(el, contentsTables)?.let { chapter.text(it, isQuote = false) }
                el.tagName() == "p" -> el.text().trim().takeIf { it.isNotBlank() }?.let { chapter.text(it, looksLikeEpigraph(el)) }
            }
        }
        return chapter
    }

    /** v25's rule for a file with a heading, verbatim, over the same element list (extra tags ignored). */
    private fun legacyWithHeading(elements: List<Element>, headingTitle: String?, contentsTables: Set<Element>): Result {
        val preHeading = mutableListOf<String>()
        val epigraph = mutableListOf<String>()
        val main = mutableListOf<String>()
        val imageRefs = mutableListOf<ImageRef>()
        val leadingImageRefs = mutableListOf<ImageRef>()
        var foundHeading = false
        for (el in elements) {
            val tag = el.tagName()
            when {
                tag == "h1" || tag == "h2" || tag == "h3" -> foundHeading = true
                tag == "tr" -> if (foundHeading && el.closest("blockquote") == null) rowText(el, contentsTables)?.let(main::add)
                (tag == "img" || tag == "image") && foundHeading -> {
                    imageSrc(el)?.let { imageRefs.add(ImageRef(it, main.size, isAfterHeading = true)) }
                }
                tag == "img" || tag == "image" -> imageSrc(el)?.let { leadingImageRefs.add(ImageRef(it, 0)) }
                !foundHeading && tag == "p" && el.closest("blockquote") == null -> {
                    val text = el.text().trim()
                    if (text.isNotBlank()) preHeading.add(text)
                }
                tag == "blockquote" && foundHeading -> epigraph.addAll(blockquoteTexts(el))
                tag == "p" && foundHeading && el.closest("blockquote") == null -> {
                    val text = el.text().trim()
                    if (text.isNotBlank()) {
                        if (looksLikeEpigraph(el)) epigraph.add(text) else main.add(text)
                    }
                }
            }
        }
        val finalImageRefs = leadingImageRefs + imageRefs.map { it.copy(anchorParagraph = epigraph.size + it.anchorParagraph) }
        return Result(headingTitle, preHeading, epigraph, main, finalImageRefs)
    }

    /** A blockquote's paragraphs (or its whole text when it has none), as v25 read every blockquote. */
    private fun blockquoteTexts(el: Element): List<String> =
        el.select("p").map { it.text().trim() }.filter { it.isNotBlank() }
            .ifEmpty { listOf(el.text().trim()).filter { it.isNotBlank() } }

    /**
     * Counts against [budget], in one walk over the tree, what [blockquoteTexts] will read more than
     * once: v25's rule calls it for every blockquote after the heading and it reads all the paragraphs
     * inside, so one at the n-th level is read n times (and a paragraph inside a paragraph with that one again).
     * The first reading is not counted: it is no more than any paragraph's.
     */
    private fun countRepeats(body: Element, headingEl: Element, budget: MarkupBudget) {
        /** An open blockquote or `<p>` in one: where its text starts, and the paragraphs with text before it. */
        class Open(val el: Element, val charsBefore: Long, val inkBefore: Long, val paragraphsBefore: Long)
        val open = ArrayDeque<Open>()
        var quotes = 0
        var paragraphs = 0
        var afterHeading = false
        var chars = 0L // read so far, blanks and all
        var ink = 0L // neither blank nor one of the two characters text() leaves out
        var withText = 0L // paragraphs closed so far that have text
        var items = 0L
        var repeated = 0L
        org.jsoup.select.NodeTraversor.traverse(object : org.jsoup.select.NodeVisitor {
            override fun head(node: org.jsoup.nodes.Node, depth: Int) {
                when {
                    node === headingEl -> afterHeading = true
                    !afterHeading -> Unit
                    node is org.jsoup.nodes.TextNode -> if (quotes > 0) {
                        val text = node.wholeText
                        chars += text.length
                        ink += text.count { !it.isWhitespace() && it != '\u200B' && it != '\u00AD' }
                    }
                    node is Element && (node.tagName() == "blockquote" || (quotes > 0 && node.tagName() == "p")) -> {
                        open.addLast(Open(node, chars, ink, withText))
                        if (node.tagName() == "p") paragraphs++ else quotes++
                    }
                }
            }

            override fun tail(node: org.jsoup.nodes.Node, depth: Int) {
                val top = open.lastOrNull()?.takeIf { it.el === node } ?: return
                open.removeLast()
                val isParagraph = top.el.tagName() == "p"
                if (isParagraph) paragraphs-- else quotes--
                if (ink == top.inkBefore) return
                val times = when {
                    isParagraph -> quotes - if (paragraphs == 0) 1 else 0
                    withText > top.paragraphsBefore -> 0 // read through its paragraphs
                    else -> if (quotes > 0) 1 else 0 // read whole, and maybe by the one around it
                }
                if (isParagraph) withText++
                items += times
                repeated += times * (chars - top.charsBefore)
            }
        }, body)
        budget.beforeRepeats(items, repeated)
    }

    /** Per element: the drop-cap letters to put in front of its text, and the drop-cap images dropped. */
    private class DropCaps(val prefix: Array<String?>, val skipImage: BooleanArray)

    /**
     * A drop cap standing alone in its own container (Alice's `<div class="figleft"><img
     * alt="A"/></div>`, no sibling text or element — an in-<p> glyph is handled in [parse] instead),
     * followed by the next block that is ACTUALLY READ ([texts] non-null), whose text starts with a
     * letter: merge the alt into that block instead of emitting an image ("A" + "LICE was…" =
     * "ALICE was…"). The search stops at a [boundary] — the chapter heading, a blockquote or a table
     * row — and then the image stays a picture, as before: an ornament initial before the heading
     * must not lose both its picture and its letter. A drop cap inside a block that is read whole (a
     * list item, pre, blockquote) also stays a picture. Whether a space belongs between the alt and
     * the block's text depends on the source (Chapter VIII's whole-word "A" is followed by spaces,
     * which Element.text() normalizes away), hence [startsWithRawWhitespace].
     */
    private fun mergeDropCaps(elements: List<Element>, texts: Array<String?>, boundary: (Int) -> Boolean): DropCaps {
        val prefix = arrayOfNulls<String>(elements.size)
        val skip = BooleanArray(elements.size)
        var j = 0 // never back: up to it nothing is read
        for ((i, el) in elements.withIndex()) {
            if (!isImageTag(el) || !looksLikeGlyph(el) || !isStandaloneGlyphContainer(el)) continue
            if (hasAncestor(el, READ_WHOLE_TAGS)) continue
            j = maxOf(j, i + 1)
            while (j < elements.size && !boundary(j) && texts[j] == null) j++
            if (j >= elements.size || boundary(j)) continue
            val nextText = texts[j]!!.trimStart()
            if (nextText.isEmpty() || !nextText[0].isLetter()) continue
            val sep = if (startsWithRawWhitespace(elements[j])) " " else ""
            prefix[j] = (prefix[j] ?: "") + el.attr("alt").trim() + sep
            skip[i] = true
        }
        return DropCaps(prefix, skip)
    }

    /**
     * One block's own readable text, or null if it contributes nothing. Each text is read once: an
     * element inside a `<pre>` is read through that pre; one inside a list/definition item (`li`,
     * `dd`, `dt`) through that item's own text — except a nested item, which is read by itself (see
     * [itemOwnText]); one inside a table row that is read as a row ([rowsRead]) through that row.
     */
    private fun blockText(el: Element, tocLists: Set<Element>, rowsRead: Set<Element>): String? {
        val tag = el.tagName()
        if (hasAncestor(el, PRE)) return null
        if (tag !in ITEM_TAGS && hasAncestor(el, ITEM_TAGS)) return null
        if (rowsRead.isNotEmpty() && nearestAncestor(el, "tr")?.let { it in rowsRead } == true) return null
        val text = when (tag) {
            "li" -> liText(el, tocLists)
            "dd", "dt" -> itemOwnText(el)
            "pre" -> preText(el)
            "div", "section", "blockquote" -> if (isLeafTextBlock(el)) el.text().trim() else null
            else -> el.text().trim() // p, h1–h6
        }
        return text?.takeIf { it.isNotBlank() }
    }

    private val PARAGRAPH = setOf("p")
    private val PRE = setOf("pre")
    private val BLOCKQUOTE = setOf("blockquote")
    private val ITEM_TAGS = setOf("li", "dd", "dt")
    private val LIST_TAGS = setOf("ul", "ol", "dl")
    private val READ_WHOLE_TAGS = setOf("li", "dd", "dt", "pre", "blockquote")

    private fun hasAncestor(el: Element, tags: Set<String>): Boolean = isAround(el.parent()) { it.tagName() in tags }

    /** Whether [innermost] or an element around it is one [wanted]. */
    private inline fun isAround(innermost: Element?, wanted: (Element) -> Boolean): Boolean {
        var p = innermost
        while (p != null) {
            if (wanted(p)) return true
            p = p.parent()
        }
        return false
    }

    private fun nearestAncestor(el: Element, tag: String): Element? {
        var p = el.parent()
        while (p != null) {
            if (p.tagName() == tag) return p
            p = p.parent()
        }
        return null
    }

    /**
     * Whether this document's text lives in tables: a play set as speaker | line rows (Gutenberg's
     * Czech R.U.R.), verse as line | number rows (the Greek Iliad). Their rows become paragraphs only
     * then — paragraph indices are saved (positions, bookmarks), so a table in an ordinary book
     * must add nothing; a book whose text is in tables showed (next to) nothing before, so its saved
     * positions have nothing to lose.
     */
    private fun readsTables(body: Element, contentsTables: Set<Element>): Boolean {
        // Leaf cells only (Jsoup's select includes the element itself, hence size == 1): a cell
        // holding paragraphs or a nested table is counted through those.
        val inTables = body.select("td, th")
            .filter { it.select("p").isEmpty() && it.select("td, th").size == 1 }
            .filter { it.closest("blockquote") == null && !isLinkCell(it) }
            .filter { cell -> cell.closest("table")?.let { it !in contentsTables } ?: true }
            .sumOf { it.text().length }
        if (inTables == 0) return false
        val inParagraphs = body.select("p").sumOf { it.text().length }
        // Clearly more: a table that merely outweighs the prose (an appendix, a chronology) would
        // put its rows between paragraphs that already read, and shift every saved position after.
        return inTables > TABLE_DOMINANCE * inParagraphs
    }

    /**
     * A table row as one paragraph: its cells joined by " — " (speaker — line), with empty cells and
     * line numbers dropped. Null for a row of nothing but punctuation (a stanza break), a row holding
     * paragraphs of its own (they are read as paragraphs), or one holding a nested table.
     */
    private fun rowText(tr: Element, contentsTables: Set<Element>): String? {
        if (tr.selectFirst("p, table") != null) return null
        // A table of contents or list of plates is never text to read, including its link-less
        // header row ("PAGE", "To face page") — see isContentsTable/findContentsTables.
        tr.closest("table")?.let { if (it in contentsTables) return null }
        val cellEls = tr.children().filter { it.tagName() == "td" || it.tagName() == "th" }
        // A header row ("Year | Event"), or a contents row of links, is not text to read.
        if (cellEls.isEmpty() || cellEls.all { it.tagName() == "th" } || tr.closest("thead") != null) return null
        if (cellEls.all { it.text().isBlank() || isLinkCell(it) }) return null
        val cells = cellEls.map { it.text().trim() }.filter { it.isNotEmpty() }.toMutableList()
        // A number in the last column is a line or page number; elsewhere (a year) it is content.
        if (cells.size > 1 && cells.last().all { it.isDigit() }) cells.removeAt(cells.lastIndex)
        val text = cells.joinToString(" — ")
        return text.takeIf { t -> t.any { it.isLetterOrDigit() } }
    }

    /** A cell that is nothing but a link: a table-of-contents or plate-list row. */
    private fun isLinkCell(cell: Element): Boolean {
        val text = cell.text().trim()
        return text.isNotEmpty() && cell.select("a").sumOf { it.text().trim().length } >= text.length
    }

    /**
     * A cell that is (almost) nothing but a hyperlink to elsewhere — like [isLinkCell], but counting
     * only `<a href>` elements, never a link-less `<a id>`/`<a name>` anchor. A verse or play table
     * that marks every line with such an anchor (for cross-references, not navigation) must not look
     * like a contents list just because every row "has an `<a>`". Used only by [isContentsTable];
     * [isLinkCell] itself, and the pre-v25 rules in [rowText]/[readsTables] that use it, are
     * unchanged.
     */
    private fun isLinkTargetCell(cell: Element): Boolean {
        val text = cell.text().trim()
        return text.isNotEmpty() && cell.select("a[href]").sumOf { it.text().trim().length } >= text.length
    }

    /**
     * Every table in the document that is a table of contents or a list of plates (see
     * [isContentsTable]), decided ONCE per document — not per row or per cell. [isContentsTable]
     * itself does an O(rows-in-that-table) scan, so calling it from inside [rowText] (once per row)
     * or [readsTables] (once per cell) made parsing quadratic in the row count: Gutenberg's Czech
     * R.U.R. (1,798 `<tr>`) went from 83 ms to 13.2 s, and the Greek Iliad (13,989 `<tr>`) from
     * 145 ms to just under 11 minutes, for identical output. Jsoup's `Node.equals`/`hashCode` are
     * already identity (not structural), so a plain `HashSet` would work too — an explicit
     * identity-based set is used anyway so membership here never depends on Jsoup's `equals`
     * contract at all, matching [isContentsTable]'s own `closest("table") == table` check.
     */
    private fun findContentsTables(body: Element): Set<Element> {
        val result = identitySet()
        for (table in body.select("table")) {
            if (isContentsTable(table)) result.add(table)
        }
        return result
    }

    /**
     * A table of contents or a list of plates: nearly every row is a link to a page, so none of it
     * is prose — not even its one link-less header row ("PAGE", "To face page" in Gutenberg's
     * illustrated "Alice", ebook 28885). Judged on this table's OWN rows only (`tr.closest("table")`
     * must be this table): a contents table nested inside an outer layout table — Alice's case — is
     * judged on its own rows, and an outer table wrapping it is unaffected (its own single row holds
     * a nested table, which [rowText] already never reads).
     *
     * Requires at least 2 rows with any text, and at least 80% of them to contain a real link cell
     * ([isLinkTargetCell] — `a[href]` only, so a line/page *anchor* without `href` never counts).
     * 80% tolerates exactly one link-less header row as long as 4 or more linked rows follow it
     * (4 of 5 = 80%); Alice's own contents (12 link rows + 1 header = 12/13 ≈ 92%) and plates
     * (13/14 ≈ 93%) tables clear it with room to spare. A table where only a minority of rows carry
     * a link — an ordinary dialogue/verse table with an occasional footnote reference — stays well
     * under 80% and is read exactly as before. Called once per table by [findContentsTables], never
     * from inside a per-row/per-cell loop.
     */
    private fun isContentsTable(table: Element): Boolean {
        val ownRows = table.select("tr").filter { it.closest("table") == table }
        val textRows = ownRows.filter { it.text().isNotBlank() }
        if (textRows.size < 2) return false
        val linkRows = textRows.count { row ->
            row.children().any { (it.tagName() == "td" || it.tagName() == "th") && isLinkTargetCell(it) }
        }
        return linkRows.toDouble() / textRows.size >= 0.8
    }

    /** How many times the prose a table's text must be before its rows are read (see readsTables). */
    private const val TABLE_DOMINANCE = 4

    /**
     * Every `<ul>`/`<ol>` in the document that is a table of contents or a list of plates — the same
     * spirit as [findContentsTables], decided ONCE per list (not per item, to stay linear: see that
     * function's own perf note). A nested sub-list (a hierarchical contents page) is judged
     * independently on its OWN `<li>` children, so a list of real prose items that merely contains one
     * link-heavy nested list inside one item is unaffected — only that nested list's own items are
     * skipped.
     */
    private fun findTocLists(body: Element): Set<Element> {
        val result = identitySet()
        for (list in body.select("ul, ol")) {
            if (isTocList(list)) result.add(list)
        }
        return result
    }

    /**
     * A list where (nearly) every item is a link to elsewhere: a table of contents or list of plates
     * (Don Quixote's `<ol class="toc">`), judged on this list's OWN `<li>` children only — a nested
     * sub-list's items don't count toward (or against) its parent's score, and are stripped out of
     * each item's own text first (see [itemOwnText]) so a "Chapter 3" entry that merely happens to have a
     * sub-list of sub-chapters is still judged purely on its own link text. Same 80%/≥2-items threshold
     * as [isContentsTable], for consistency.
     */
    private fun isTocList(list: Element): Boolean {
        val items = list.children().filter { it.tagName() == "li" }
        var textCount = 0
        var linkCount = 0
        for (li in items) {
            val clone = liOwnClone(li)
            val text = clone.text().trim()
            if (text.isEmpty()) continue
            textCount++
            if (clone.select("a[href]").sumOf { it.text().trim().length } >= text.length) linkCount++
        }
        if (textCount < 2) return false
        return linkCount.toDouble() / textCount >= 0.8
    }

    /** A list/definition item with any nested `<ul>`/`<ol>`/`<dl>` removed — its own text/links,
     * excluding any nested list's (whose items are read by themselves, see [blockText]). */
    private fun liOwnClone(li: Element): Element = li.clone().apply { select("ul, ol, dl").remove() }

    /** A `<li>`/`<dd>`/`<dt>`'s own text, excluding any nested list — the nested list's own items are
     * read separately (see [blockText]), never through their parent item too. Block children (a
     * `<p>` in a `<dd>`) are part of this text and are not read again. */
    private fun itemOwnText(item: Element): String = liOwnClone(item).text().trim()

    /** [li]'s own readable text, or null if it belongs to a table-of-contents/plate-list [tocLists]. */
    private fun liText(li: Element, tocLists: Set<Element>): String? {
        val list = li.closest("ul, ol") ?: return null
        if (list in tocLists) return null
        return itemOwnText(li).takeIf { it.isNotBlank() }
    }

    /**
     * A `<pre>` block's text, keeping its line breaks — Element.text() normalizes (collapses) all
     * whitespace, which would turn Moby-Dick's epigraph quotes, Alice's shaped verse or War & Peace's
     * ASCII diagram into one run-on line. `<br>` becomes a literal newline too. Only the wrapping blank
     * line(s) immediately after `<pre>` and before `</pre>` are trimmed (common in source markup); any
     * interior leading spaces (ASCII-art indentation) are kept exactly as written.
     */
    private fun preText(el: Element): String {
        val sb = StringBuilder()
        fun walk(n: org.jsoup.nodes.Node) {
            when (n) {
                is org.jsoup.nodes.TextNode -> sb.append(n.wholeText)
                is Element -> if (n.tagName() == "br") sb.append("\n") else n.childNodes().forEach(::walk)
                else -> Unit
            }
        }
        el.childNodes().forEach(::walk)
        return sb.toString().trim('\n', '\r')
    }

    /** Resolves the source of an <img> (src) or SVG <image> (any *href attribute), or null if absent. */
    private fun imageSrc(el: Element): String? {
        val raw = el.attr("src").ifBlank {
            el.attributes().firstOrNull { it.key.endsWith("href", ignoreCase = true) }?.value ?: ""
        }
        return raw.trim().takeIf { it.isNotBlank() }
    }

    private fun isImageTag(el: Element): Boolean = el.tagName() == "img" || el.tagName() == "image"

    /**
     * Whether [el]'s first real text, in document order, begins with whitespace in the SOURCE —
     * unlike `Element.text()`, which normalizes (and here, entirely discards) leading whitespace, so
     * a block-level element whose first child is a text node starting with spaces always reports
     * none when asked via `.text()`. Used only to decide whether a merged drop cap needs a separating
     * space before the next block's text (see [mergeDropCaps]): [TextNode.getWholeText]
     * returns that node's content exactly as parsed, spaces and all.
     */
    private fun startsWithRawWhitespace(el: Element): Boolean {
        fun firstTextNode(node: org.jsoup.nodes.Node): org.jsoup.nodes.TextNode? {
            for (child in node.childNodes()) {
                if (child is org.jsoup.nodes.TextNode) return child
                firstTextNode(child)?.let { return it }
            }
            return null
        }
        return firstTextNode(el)?.wholeText?.firstOrNull()?.isWhitespace() ?: false
    }

    /** The `<img>` in a `<p>`; asking each for the elements around it would take as long as they are deep. */
    private fun imagesInParagraphs(body: Element): List<Element> {
        val images = mutableListOf<Element>()
        var paragraphs = 0
        NodeTraversor.traverse(object : NodeVisitor {
            override fun head(node: org.jsoup.nodes.Node, depth: Int) {
                if (node !is Element) return
                if (node.tagName() == "p") paragraphs++ else if (node.tagName() == "img" && paragraphs > 0) images += node
            }

            override fun tail(node: org.jsoup.nodes.Node, depth: Int) {
                if (node is Element && node.tagName() == "p") paragraphs--
            }
        }, body)
        return images
    }

    /** A small image that is a letter, not an illustration: a Gutenberg drop cap ("C"), identified by
     * a short alt text or a drop-cap-ish class. Shared by the in-<p> glyph rule and
     * [isStandaloneGlyphContainer] (a drop cap in its own container). */
    private fun looksLikeGlyph(img: Element): Boolean {
        val alt = img.attr("alt").trim()
        return alt.length in 1..3 ||
            img.classNames().any { c -> listOf("drop", "initial", "cap").any { it in c.lowercase() } }
    }

    /**
     * An image whose own container holds nothing else — no other text, no other element — and which
     * is not inside a `<p>` (that case is the pre-existing in-<p> glyph rule, handled separately
     * before candidates are even gathered). Alice's `<div class="figleft"><img alt="A"/></div>` is
     * exactly this: the drop cap is the div's only child, with no sibling text.
     */
    private fun isStandaloneGlyphContainer(img: Element): Boolean {
        val container = img.parent() ?: return false
        return container.childrenSize() == 1 && container.text().isBlank() && !hasAncestor(img, PARAGRAPH)
    }

    /** Block-level tags that disqualify a div/section from being read as one stand-alone paragraph —
     * its text is read through that descendant instead (see [isLeafTextBlock]), never twice. */
    private val BLOCK_DESCENDANTS_AND_IMAGES = setOf(
        "p", "div", "section", "table", "blockquote", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "figure", "li", "pre", "dl", "dd", "dt",
        "img", "image",
    )
    private val READ_AS_ONE = setOf("p", "li", "pre")

    /**
     * A div/section that is itself one paragraph of real prose: some Gutenberg editions set a
     * chapter's text ("CHAPTER I", a subtitle, the body) in divs rather than `<p>` — in a heading-less
     * file (Gutenberg's illustrated "Alice", ebook 28885) and, just the same, in a file that DOES have
     * a heading (Alice's own chapters 12–13: div.unindent after a drop cap, div.poem). Leaf only:
     * no nested p/div/section/table/blockquote/ul/ol/heading/figure/li/pre/dl, so a wrapper div around
     * one of these is skipped in favour of reading through that descendant. Inline markup (`<i>`,
     * `<b>`, `<span>`) inside doesn't disqualify it, hence `.text()`, not `.ownText()`. Also never a
     * div inside a `<p>`, `<li>` or `<pre>` — each of those already reads its own text as a whole (a
     * nested div would otherwise double it), as a `<blockquote>` without paragraphs does ([Quotes]).
     *
     * Never a div holding an image: its caption is bare text ([BareText]), read only where there is a
     * chapter already — read as a paragraph like any, it would turn a plates-only spine file into a new
     * chapter and renumber every chapter after it.
     */
    private fun isLeafTextBlock(el: Element): Boolean =
        !holdsAny(el, BLOCK_DESCENDANTS_AND_IMAGES) && !hasAncestor(el, READ_AS_ONE) && el.text().isNotBlank()

    /** Whether an element in [el] is one of [tags]; read no further than to the first. */
    private fun holdsAny(el: Element, tags: Set<String>): Boolean {
        var found = false
        NodeTraversor.filter(object : NodeFilter {
            override fun head(node: org.jsoup.nodes.Node, depth: Int): NodeFilter.FilterResult {
                found = node !== el && node is Element && node.tagName() in tags
                return if (found) NodeFilter.FilterResult.STOP else NodeFilter.FilterResult.CONTINUE
            }

            override fun tail(node: org.jsoup.nodes.Node, depth: Int) = NodeFilter.FilterResult.CONTINUE
        }, el)
        return found
    }

    private fun looksLikeEpigraph(el: Element): Boolean {
        fun Element.hasEpigraphClass() =
            classNames().any { c -> EPIGRAPH_KEYWORDS.any { k -> c.lowercase().contains(k) } }

        if (el.hasEpigraphClass()) return true
        val style = el.attr("style").lowercase()
        if ("italic" in style) return true
        // Check ancestor containers up to but not including body
        for (parent in el.parents()) {
            if (parent.tagName() in listOf("body", "html")) break
            if (parent.hasEpigraphClass()) return true
        }
        return false
    }
}
