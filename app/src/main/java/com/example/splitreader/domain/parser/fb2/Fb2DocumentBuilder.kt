package com.example.splitreader.domain.parser.fb2

import com.example.splitreader.domain.model.EarlierChapter
import com.example.splitreader.domain.model.EarlierLayout
import com.example.splitreader.domain.model.ParagraphMoves
import com.example.splitreader.domain.parser.util.BookTooLargeException
import com.example.splitreader.domain.parser.util.effectiveMaxBinaryBytes
import com.example.splitreader.domain.parser.util.effectiveMaxDecompressed
import java.util.BitSet

/**
 * Pure FB2 event -> [Fb2Document] builder. Replaces Fb2Parser's ~20 boolean flags with an element-name
 * stack (context = "am I inside <epigraph>/<coverpage>/<binary>…") plus a section-frame stack. No
 * Android dependencies (only java.io/java.util), so it is unit-testable on the JVM.
 *
 * A `<section>` is a chapter when it has a `<p>`, `<v>`, `<subtitle>` or inner title of its own, outside
 * its epigraph and annotation: that was the rule before anything else was read, and chapter numbers are
 * saved, so nothing else ever makes or unmakes one. What a section without such text holds (a part's
 * epigraph, a plate, a table) waits as a [Passage] and opens the next chapter that ends in the same
 * `<body>`, or closes that body's last one.
 *
 * [maxBytes] bounds the total TEXT this builder will ever accumulate — summed across every
 * paragraph, title and the annotation, for the whole book, not per element. It is counted in BYTES
 * of heap, like the rest of the budget ([effectiveMaxDecompressed] is a fraction of the heap): text
 * is held as UTF-16, so each char counts 2 bytes. Android's XmlPullParser (KXmlParser) hands over a
 * whole text node as one [Fb2Event.Text] (it buffers the node itself), so one gigantic `<p>` is one
 * big event and many medium paragraphs are many events; without this running total the builders and
 * their final `toString()` copies would add up past a constrained heap. Throws [BookTooLargeException]
 * the moment the total is crossed, before appending the text that crossed it. (The parser's own
 * buffer for a single huge text node is outside this bound; the file size bounds that.)
 *
 * `<binary>` images (base64) do NOT count against [maxBytes]: an illustrated FB2 can carry many
 * megabytes of embedded images, and counting them against the text total refused books v25 opened.
 * This applies to EVERY `<binary>`, wanted or not (unreferenced, or referenced from outside any
 * section -- body-level, annotation, src-title-info coverpage): a `<binary>` end tag always clears
 * [insideBinary] of the per-binary cap, never adding its text to [totalBytes], even when its id is
 * never looked up. Each binary has its own cap, [maxBinaryBytes] (also a heap fraction, like
 * [maxBytes]'s default, but tighter -- see [com.example.splitreader.domain.parser.util.effectiveMaxBinaryBytes])
 * -- the guard for the same KXmlParser-hands-the-whole-node-over behaviour, now per image instead of
 * per book. Only a WANTED binary (the cover and/or referenced by an `<image>`) accumulates its
 * base64 at all; as soon as its `</binary>` end tag is seen, that text is decoded and handed to
 * [writeBinary] (id, decoded bytes, whether this call is for the cover role) so the Android side can
 * write it straight to a file. When one id is both the cover and an inline reference, [writeBinary]
 * is called once per role, so the cover and the inline image land in two different files; only
 * [writeBinary]'s returned key (a saved path, or null on failure) is kept here, in [coverPath] /
 * [Fb2Document.binaries] -- never the base64 or decoded bytes for the whole book at once.
 */
class Fb2DocumentBuilder(
    private val maxBytes: Long = effectiveMaxDecompressed(),
    private val maxBinaryBytes: Long = effectiveMaxBinaryBytes(),
    private val writeBinary: (id: String, bytes: ByteArray, isCover: Boolean) -> String? = { _, _, _ -> null },
) {

    private var title = "Unknown Title"
    private var firstName = ""
    private var lastName = ""
    private val annotation = StringBuilder()

    private val chapters = mutableListOf<ChapterParts>()
    /** What waits for the next chapter, in the order of the book. */
    private val waiting = mutableListOf<Passage>()
    /** How many chapters there were when the current `<body>` began. */
    private var chaptersBeforeBody = 0

    private val elementStack = ArrayDeque<String>()
    private val sectionStack = ArrayDeque<SectionFrame>()
    private var text = StringBuilder()
    /** The [text] that became the last paragraph. */
    private var lastRead: StringBuilder? = null
    /** The finished cells of the current table row, and the one being read. */
    private val cells = mutableListOf<String>()
    private var cell: StringBuilder? = null

    private var preamble = Texts()
    private var preambleFlushed = false

    private var coverBinaryId: String? = null
    private var coverPath: String? = null
    private val referencedImageIds = mutableSetOf<String>()
    private val binaryText = mutableMapOf<String, StringBuilder>()  // accumulates one binary's base64 at a time
    private val savedBinaries = mutableMapOf<String, String>()       // inline-image id -> writeBinary's returned key
    private var insideBinary = false   // true for EVERY <binary>, wanted or not -- its per-binary cap always applies
    private var currentBinaryId: String? = null  // non-null only for a WANTED binary (cover and/or referenced)
    private var currentBinaryBytes = 0L

    private var totalBytes = 0L

    fun accept(event: Fb2Event) {
        when (event) {
            is Fb2Event.Start -> onStart(event)
            is Fb2Event.Text -> onText(event.text)
            is Fb2Event.End -> onEnd(event.name)
        }
    }

    private fun onStart(e: Fb2Event.Start) {
        val name = e.name
        // A <p>/<v> inside a <title> is transparent — its text feeds the title, so don't reset here.
        if (name in TEXT_LEAVES && !elementStack.contains("title")) {
            endRow() // paragraphs in a cell are read by themselves, after what stands before them
            text = StringBuilder()
        }
        when (name) {
            "image" -> {
                val id = e.href
                if (id.isNullOrEmpty()) {
                    // no-op
                } else if (elementStack.contains("coverpage")) {
                    if (coverBinaryId == null) coverBinaryId = id
                } else {
                    top()?.let { frame ->
                        takeIn(frame)
                        frame.passage.addImage(id)
                        referencedImageIds.add(id)
                    }
                }
            }
            "binary" -> {
                insideBinary = true
                currentBinaryBytes = 0L
                val id = e.id
                currentBinaryId = if (id != null && (id == coverBinaryId || id in referencedImageIds)) {
                    binaryText.getOrPut(id) { StringBuilder() }
                    id
                } else {
                    null
                }
            }
            "body" -> chaptersBeforeBody = chapters.size
            "section" -> if (elementStack.contains("body")) {
                top()?.let(::handOver)
                sectionStack.addLast(SectionFrame(chapters.size, waiting.size))
            }
            "tr" -> endRow()
            "td", "th" -> {
                endCell()
                cell = StringBuilder()
            }
        }
        elementStack.addLast(name)
    }

    private fun onText(t: String) {
        if (insideBinary) {
            // Binary (base64 image) text has its own, separate cap -- it never counts against the
            // book's text budget, whether this binary is wanted (cover/referenced) or not: an
            // unreferenced binary's base64 must still bypass totalBytes, or a large unused image
            // refuses the whole book. This is also the guard for KXmlParser handing a whole
            // <binary> text node over as one event: the check runs right after it lands in memory.
            currentBinaryBytes += t.length * 2L // UTF-16 in memory
            if (currentBinaryBytes > maxBinaryBytes) throw BookTooLargeException("Book is too large to open safely.")
            currentBinaryId?.let { binaryText[it]?.append(t) } // only a wanted binary accumulates its base64
            return
        }
        count(t.length)
        when {
            // The book's own annotation is its description; a section's is text of the section.
            sectionStack.isEmpty() && elementStack.contains("annotation") -> annotation.append(t).append(' ')
            elementStack.any { it in TEXT_LEAVES } -> text.append(t)
            else -> cell?.append(t)
        }
    }

    /** Counts [chars] more characters of text; UTF-16 in memory. */
    private fun count(chars: Int) {
        totalBytes += chars * 2L
        if (totalBytes > maxBytes) throw BookTooLargeException("Book is too large to open safely.")
    }

    private fun onEnd(name: String) {
        if (elementStack.lastOrNull() == name) elementStack.removeLast()
        when (name) {
            "book-title" -> title = flush()
            "first-name" -> firstName = flush()
            "last-name" -> lastName = flush()
            "text-author" -> {
                val v = flush()
                when {
                    v.isBlank() -> Unit
                    // Routed like the epigraph's text, so a body-level epigraph keeps its author too.
                    elementStack.contains("epigraph") -> addParagraph(v)
                    // The line under a letter or a poem; a <p> in it has been read already.
                    text !== lastRead -> addParagraph(v, isNew = true)
                }
            }
            "title" -> {
                val v = flush()
                if (elementStack.lastOrNull() == "section") {
                    if (v.isNotBlank()) top()?.let { it.ownTitle = v }
                } else if (v.isNotBlank() && top() != null) {
                    addParagraph(v)   // poem/other title -> paragraph (don't lose it)
                }
            }
            "p", "v", "subtitle" -> {
                // Inside a <title> these are transparent: their text already fed the title buffer.
                if (!elementStack.contains("title")) {
                    val v = flush()
                    if (v.isNotBlank()) addParagraph(v)
                    lastRead = text
                }
            }
            "td", "th" -> endCell()
            "tr", "table" -> endRow()
            "binary" -> finishBinary()
            "section" -> endSection()
            // The next body (the notes) is another text: what is left does not open it.
            "body" -> if (chapters.size > chaptersBeforeBody) closeLastChapter()
        }
    }

    private fun endCell() {
        cell?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let(cells::add)
        cell = null
    }

    /** The cells read so far become one paragraph, joined as [HtmlChapterExtractor]'s rows are. */
    private fun endRow() {
        val inCell = cell != null
        endCell()
        if (inCell) cell = StringBuilder()
        if (cells.isEmpty()) return
        count((cells.size - 1) * CELL_SEPARATOR.length)
        addParagraph(cells.joinToString(CELL_SEPARATOR), isNew = true)
        cells.clear()
    }

    /**
     * Decodes the just-finished `<binary>`'s accumulated base64 and hands the bytes to
     * [writeBinary] immediately -- so only one binary's bytes are ever in memory at a time, not
     * every referenced image for the whole book. When the same id is both the cover AND referenced
     * inline, [writeBinary] is called twice (once per role): the cover gets its own file
     * ([coverPath]), the inline image its own ([savedBinaries]), so a chapter's image never ends up
     * pointing at the cover file (or vice versa) -- restores the pre-refactor behaviour.
     */
    private fun finishBinary() {
        insideBinary = false
        val id = currentBinaryId ?: return
        currentBinaryId = null
        val base64 = binaryText.remove(id)?.toString().orEmpty()
        val bytes = decodeBase64(base64) ?: return
        if (id == coverBinaryId) writeBinary(id, bytes, true)?.let { coverPath = it }
        if (id in referencedImageIds) writeBinary(id, bytes, false)?.let { savedBinaries[id] = it }
    }

    private fun decodeBase64(raw: String): ByteArray? {
        val cleaned = raw.replace(WHITESPACE, "")
        if (cleaned.isEmpty()) return null
        return try { java.util.Base64.getDecoder().decode(cleaned) } catch (_: Exception) { null }
    }

    private fun flush(): String = text.toString().trim()

    /**
     * Routes a paragraph to preamble / section epigraph / section body by current context. In a body
     * it makes the section a chapter, unless versionCode 32 did not read it: a kind of text that
     * [isNew], or anything in a section's annotation.
     */
    private fun addParagraph(value: String, isNew: Boolean = false) {
        val frame = top()
        val inAnnotation = elementStack.contains("annotation")
        val inEpigraph = !inAnnotation && elementStack.contains("epigraph")
        if (frame == null) {
            // Preamble epigraph: FB2 places <epigraph> only in <body>/<section>, so "no open section" => body-level.
            if (inEpigraph) preamble.add(value, isNew)
            return
        }
        if (!isNew && !inAnnotation && !inEpigraph) becomeChapter(frame)
        takeIn(frame)
        (if (inEpigraph) frame.passage.epigraph else frame.passage.body).add(value, isNew || inAnnotation)
    }

    /** Before a section inside [frame] begins: what a wrapper holds so far opens the first chapter in there. */
    private fun handOver(frame: SectionFrame) {
        if (frame.isChapter || frame.passage.isEmpty()) return
        waiting.add(frame.passage)
        frame.passage = Passage(frame)
    }

    /**
     * Before anything more is read straight in [frame]: what the sections inside it left waiting stands
     * between what it holds and that, in [frame] itself. (What it handed over is among the waiting.)
     */
    private fun takeIn(frame: SectionFrame) {
        if (waiting.size == frame.waitingBefore) return
        val inside = waiting.subList(frame.waitingBefore, waiting.size)
        inside.forEach(frame.passage::append)
        inside.clear()
    }

    /** [frame] turns out to have text of its own: it takes back what it gave to the chapters inside it. */
    private fun becomeChapter(frame: SectionFrame) {
        if (frame.isChapter) return
        frame.isChapter = true
        val given = chapters.subList(frame.chaptersBefore, chapters.size).flatMap { chapter ->
            chapter.opening.filter { it.owner === frame }.also { mine -> if (mine.isNotEmpty()) chapter.opening = chapter.opening - mine.toSet() }
        }
        if (given.isNotEmpty()) frame.passage = Passage(frame).apply { (given + frame.passage).forEach(::append) }
    }

    /** The passages that wait, which now have their chapter. */
    private fun takeWaiting(): List<Passage> {
        val all = waiting.toList()
        waiting.clear()
        sectionStack.forEach { it.waitingBefore = 0 }
        return all
    }

    private fun endSection() {
        val frame = sectionStack.removeLastOrNull() ?: return
        if (!frame.isChapter) {
            if (!frame.passage.isEmpty()) waiting.add(frame.passage)
            // With a chapter inside, the title is in that chapter's; with nothing at all inside, it goes.
            val title = frame.ownTitle
            if (title != null && chapters.size == frame.chaptersBefore && waiting.size > frame.waitingBefore) {
                waiting.add(frame.waitingBefore, Passage(owner = null).apply { body.add(title, isNew = true) })
            }
            return
        }
        takeIn(frame)
        val prefix = sectionStack.mapNotNull { it.ownTitle?.takeIf { t -> t != defaultTitle(it.chaptersBefore) } }
            .joinToString("") { "$it · " }
        chapters.add(ChapterParts(prefix + (frame.ownTitle ?: defaultTitle(frame.chaptersBefore)), takeWaiting(), frame.passage))
        // The body-level (preamble) epigraph opens the first chapter.
        if (!preambleFlushed && !preamble.isEmpty()) {
            preambleFlushed = !preamble.isAllNew() // else a later body's is still the first that was read
            chapters.last().preamble = preamble
            preamble = Texts()
        }
    }

    private fun closeLastChapter() {
        chapters.last().closing += takeWaiting()
    }

    fun finish(): Fb2Document {
        val earlier = EarlierLayout(chapters.mapIndexed { index, parts -> parts.earlier(index) })
        if (chapters.isNotEmpty()) {
            closeLastChapter()
        } else if (waiting.isNotEmpty()) {
            // A book of pictures and tables: one chapter, as of an EPUB of pictures.
            chapters.add(ChapterParts(defaultTitle(0), takeWaiting(), Passage(owner = null)).also { it.preamble = preamble })
        }
        val author = "$firstName $lastName".trim().ifBlank { "Unknown Author" }
        return Fb2Document(
            title = title,
            author = author,
            annotation = annotation.toString(),
            chapters = chapters.mapIndexed { index, parts -> parts.assembled(index) },
            coverBinaryId = coverBinaryId,
            coverPath = coverPath,
            binaries = savedBinaries.toMap(),
            earlier = earlier,
        )
    }

    private fun top() = sectionStack.lastOrNull()

    private fun defaultTitle(index: Int) = "Chapter ${index + 1}"

    /** Paragraphs in reading order, those that versionCode 32 did not read marked. */
    private class Texts {
        private val texts = mutableListOf<String>()
        private var new: BitSet? = null // most books have none

        val all: List<String> get() = texts
        val size get() = texts.size
        val oldCount get() = size - (new?.cardinality() ?: 0)
        fun isEmpty() = texts.isEmpty()
        fun isAllNew() = oldCount == 0
        fun isNew(i: Int) = new?.get(i) == true

        fun add(text: String, isNew: Boolean) {
            if (isNew) (new ?: BitSet().also { new = it }).set(texts.size)
            texts.add(text)
        }

        fun addAll(other: Texts, allNew: Boolean) = other.texts.forEachIndexed { i, text -> add(text, allNew || other.isNew(i)) }
    }

    /** What stands straight in a section, or in a stretch of it: an epigraph, then text with pictures. */
    private class Passage(val owner: SectionFrame?) {
        val epigraph = Texts()
        val body = Texts()
        /** Each before the paragraph of [body] it is numbered by. */
        val images = mutableListOf<Pair<Int, String>>()

        fun addImage(id: String) { images.add(body.size to id) }

        /** [other] follows: one of the same section keeps its epigraph, any other is all body, and all new here. */
        fun append(other: Passage) {
            val isOwn = other.owner === owner
            (if (isOwn) epigraph else body).addAll(other.epigraph, allNew = !isOwn)
            other.images.mapTo(images) { (anchor, id) -> (body.size + anchor) to id }
            body.addAll(other.body, allNew = !isOwn)
        }

        val size get() = epigraph.size + body.size
        fun isEmpty() = size == 0 && images.isEmpty()
    }

    /** An open `<section>`; [waitingBefore] of the passages waiting now, and [chaptersBefore], came before it. */
    private class SectionFrame(val chaptersBefore: Int, var waitingBefore: Int) {
        var ownTitle: String? = null
        var isChapter = false
        var passage = Passage(this)
    }

    /**
     * A chapter: the book's epigraph (in the first one), what waited for it, its section, and what no
     * later chapter took. A part that proves to be a chapter itself may still take back its share of
     * the [opening], so the chapter is put together only at the end.
     */
    private class ChapterParts(val title: String, var opening: List<Passage>, val section: Passage) {
        var preamble = Texts()
        var closing: List<Passage> = emptyList()

        fun assembled(index: Int): Fb2ChapterData {
            val paragraphs = preamble.all.toMutableList()
            var epigraphCount = paragraphs.size // the epigraphs before the first other text
            val images = mutableListOf<Pair<Int, String>>()
            for (passage in opening + section + closing) {
                if (epigraphCount == paragraphs.size) epigraphCount += passage.epigraph.size
                paragraphs += passage.epigraph.all
                passage.images.mapTo(images) { (anchor, id) -> (paragraphs.size + anchor) to id }
                paragraphs += passage.body.all
            }
            return Fb2ChapterData(index, title, paragraphs, epigraphCount, images)
        }

        /** The chapter had the same number; only what is new in it, and before its section, counts now. */
        fun earlier(index: Int): EarlierChapter {
            val before = opening.sumOf { it.size }
            val parts = listOf(preamble, section.epigraph, section.body)
            val count = parts.sumOf { it.oldCount }
            if (before == 0 && count == parts.sumOf { it.size }) return EarlierChapter(index, count)
            val now = IntArray(count)
            var old = 0
            var at = 0
            for (texts in parts) {
                for (i in 0 until texts.size) {
                    if (!texts.isNew(i)) now[old++] = at
                    at++
                }
                if (texts === preamble) at += before
            }
            val moved = now.indices.any { now[it] != it } // not when all that is new follows
            return EarlierChapter(index, count, if (moved) ParagraphMoves(now) else null)
        }
    }

    private companion object {
        val TEXT_LEAVES = setOf(
            "p", "v", "subtitle", "title", "text-author", "book-title", "first-name", "last-name",
        )
        val WHITESPACE = Regex("\\s")
        const val CELL_SEPARATOR = " — "
    }
}
