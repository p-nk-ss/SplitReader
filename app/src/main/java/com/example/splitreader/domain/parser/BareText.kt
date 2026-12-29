package com.example.splitreader.domain.parser

import com.example.splitreader.domain.parser.util.MarkupBudget
import org.jsoup.nodes.Comment
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode
import org.jsoup.select.NodeFilter
import org.jsoup.select.NodeTraversor
import org.jsoup.select.NodeVisitor

/**
 * Text that stands straight in a container of an HTML document, in no paragraph: prose split by `<br>`,
 * a line beside a `<p>`, a caption beside its picture. versionCode 32 did not read it.
 *
 * [mark] puts an empty element, [TAG], before each run of it (text and inline markup up to the next block
 * or two `<br>` in a row), so that it can be read with the other blocks in document order; the text of what
 * is around it stays the same to the letter. A run longer than [LONG] is prose with a `<br>` after each
 * paragraph: each of its lines is one. A shorter one stays whole, as a verse should.
 *
 * Left out, by general signs only: a run without a letter (a page number, stars), a run whose letters are
 * all in links (navigation), and what is marked as a page number. A paragraph, an item, a heading, a
 * `<pre>`, a table and a `<nav>` have rules of their own, for all that is in them.
 */
internal object BareText {
    /**
     * A tag no book uses. It always stands right before a text, and has to be one that jsoup knows as
     * inline: between a block and what follows it text() has a space only before a text or such a tag.
     */
    const val TAG = "keygen"

    /** The most characters (UTF-16) of a run that is one paragraph with all its `<br>`. */
    private const val LONG = 1000

    private val CONTAINERS = setOf(
        "body", "div", "section", "article", "aside", "main", "header", "footer", "hgroup", "center", "address",
        "figure", "figcaption", "blockquote", "form", "fieldset", "details",
    )
    /** Blocks with rules of their own. */
    private val CLOSED = setOf("p", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "dl", "li", "dd", "dt", "pre", "table", "nav")
    private val BLOCKS = CONTAINERS + CLOSED + setOf("hr", "caption", "thead", "tbody", "tfoot", "tr", "td", "th", "summary")
    private val CAPTIONED = setOf("figure", "figcaption")
    private val PICTURES = setOf("img", "image", "svg")

    /**
     * Marks the bare text in [body] and returns it by its marks, without the page numbers in it. With
     * [captionsOnly] just what is in a figure or beside a picture in a container without blocks: in a file
     * without a heading other bare text is what tools put on every page.
     */
    fun mark(body: Element, captionsOnly: Boolean, budget: MarkupBudget?): Map<Element, String> {
        val texts = java.util.IdentityHashMap<Element, String>()
        val open = ArrayDeque<Open>()
        NodeTraversor.traverse(object : NodeVisitor {
            override fun head(node: Node, depth: Int) {
                if (node is Element) open.addLast(Open(node, open.lastOrNull()))
            }

            // At the end of an element all that is in it is known; only its own children change.
            override fun tail(node: Node, depth: Int) {
                if (node !is Element) return
                val el = open.removeLast()
                val isBlock = node.tagName() in BLOCKS
                open.lastOrNull()?.let { around ->
                    val splits = isBlock || el.isSplit || ((!captionsOnly || el.inFigure) && isSecondBreak(node))
                    if (splits) around.isSplit = true
                    if (isBlock || el.holdsBlock) around.holdsBlock = true
                    if (node.tagName() in PICTURES || el.holdsPicture) around.holdsPicture = true
                    if (!isBlock && el.isSplit) (around.splitInline ?: identitySet().also { around.splitInline = it }).add(node)
                }
                if (el.isClosed || !(node.tagName() in CONTAINERS || (!isBlock && el.isSplit))) return
                val isCaptioned = el.inFigure || (node.tagName() in CONTAINERS && el.holdsPicture && !el.holdsBlock)
                if (!captionsOnly || isCaptioned) markRuns(el, texts, budget)
            }
        }, body)
        return texts
    }

    /** An element that has begun. */
    private class Open(val el: Element, around: Open?) {
        val isClosed: Boolean = around?.isClosed == true || el.tagName() in CLOSED || isPageMark(el)
        val isLink: Boolean = around?.isLink == true || isLink(el)
        val inFigure: Boolean = around?.inFigure == true || el.tagName() in CAPTIONED
        var holdsBlock = false
        var holdsPicture = false
        /** A block or two `<br>` in a row are in it: its text is no single run. */
        var isSplit = false
        /** Its inline children that are split. */
        var splitInline: MutableSet<Element>? = null
    }

    private fun markRuns(container: Open, texts: MutableMap<Element, String>, budget: MarkupBudget?) {
        val marks = java.util.IdentityHashMap<Node, Element>()
        val run = ArrayList<Node>()
        fun end() {
            val isRead = !container.isLink && run.any(::hasLetterOutsideLinks)
            for (piece in if (isRead) paragraphsOf(run) else emptyList()) {
                budget?.beforeBareText(texts.size + 1)
                val mark = Element(TAG)
                texts[mark] = piece.text
                marks[piece.start] = mark
            }
            run.clear()
        }
        for (child in container.el.childNodes()) {
            val isPart = child !is Element ||
                !(child.tagName() in BLOCKS || container.splitInline?.contains(child) == true || isSecondBreak(child))
            if (isPart) run += child else end()
        }
        end()
        // All of a parent at once: each one put between its nodes would renumber the rest.
        for (parent in marks.keys.mapTo(identitySet()) { it.parent() as Element }) {
            val children = parent.childNodes().toList()
            parent.empty()
            for (node in children) {
                marks[node]?.let(parent::appendChild)
                parent.appendChild(node)
            }
        }
    }

    /** A paragraph of bare text, and the node its text begins with. */
    private class Piece(val start: TextNode, val text: String)

    private fun paragraphsOf(run: List<Node>): List<Piece> {
        val whole = piecesOf(run, atBreaks = false)
        return if (whole.single().text.length > LONG) piecesOf(run, atBreaks = true) else whole
    }

    /** What is in [run] but for page numbers: one text, or one for each line of it. */
    private fun piecesOf(run: List<Node>, atBreaks: Boolean): List<Piece> {
        val pieces = ArrayList<Piece>()
        // The elements begun, each with its copy in the text being read.
        val open = ArrayList<Element>()
        var copy = Element(TAG)
        var into = copy
        var start: TextNode? = null
        fun end() {
            start?.let { pieces += Piece(it, copy.text().trim()) }
            start = null
            copy = Element(TAG)
            into = copy
            for (el in open) into = el.shallowClone().also(into::appendChild)
        }
        val reader = object : NodeFilter {
            override fun head(node: Node, depth: Int): NodeFilter.FilterResult {
                when {
                    node !is Element -> {
                        if (start == null && node is TextNode && !isBlank(node)) start = node
                        into.appendChild(node.clone())
                    }
                    isPageMark(node) -> return NodeFilter.FilterResult.SKIP_ENTIRELY
                    node.tagName() in PICTURES -> {
                        // Only its place: words in a drawing are part of the drawing.
                        into.appendChild(node.shallowClone())
                        return NodeFilter.FilterResult.SKIP_ENTIRELY
                    }
                    atBreaks && node.tagName() == "br" -> end()
                    else -> {
                        open += node
                        into = node.shallowClone().also(into::appendChild)
                    }
                }
                return NodeFilter.FilterResult.CONTINUE
            }

            override fun tail(node: Node, depth: Int): NodeFilter.FilterResult {
                if (open.lastOrNull() === node) {
                    open.removeAt(open.lastIndex)
                    into = into.parent()!!
                }
                return NodeFilter.FilterResult.CONTINUE
            }
        }
        for (node in run) NodeTraversor.filter(reader, node)
        end()
        return pieces
    }

    private fun identitySet(): MutableSet<Element> = java.util.Collections.newSetFromMap(java.util.IdentityHashMap())

    private fun isLink(el: Element) = el.tagName() == "a" && el.hasAttr("href")

    /** Marked as the number of a printed page, as EPUB, ARIA or the usual class names have it. */
    private fun isPageMark(el: Element): Boolean =
        el.attributesSize() > 0 && (
            el.attr("epub:type").contains("pagebreak", ignoreCase = true) || el.attr("role") == "doc-pagebreak" ||
                el.classNames().any { c -> PAGE_CLASSES.any { it in c.lowercase() } }
            )

    private val PAGE_CLASSES = listOf("pagenum", "page-num", "pageno")

    /** A `<br>` with nothing but blanks and comments between it and the one before. */
    private fun isSecondBreak(node: Node): Boolean {
        if ((node as? Element)?.tagName() != "br") return false
        var before = node.previousSibling()
        while (before is Comment || (before is TextNode && isBlank(before))) before = before.previousSibling()
        return (before as? Element)?.tagName() == "br"
    }

    /** No-break spaces are blank too; for [TextNode.isBlank] they are not. */
    private fun isBlank(text: TextNode): Boolean = text.wholeText.isBlank()

    /** Whether a text in [node], but for page numbers and drawings, has a letter in no link. */
    private fun hasLetterOutsideLinks(node: Node): Boolean {
        val rest = ArrayDeque<Pair<Node, Boolean>>()
        rest.addLast(node to false)
        while (rest.isNotEmpty()) {
            val (next, inLink) = rest.removeLast()
            if (next is TextNode) {
                if (!inLink && next.wholeText.any(Char::isLetter)) return true
            } else if (next is Element && next.tagName() !in PICTURES && !isPageMark(next)) {
                next.childNodes().forEach { rest.addLast(it to (inLink || isLink(next))) }
            }
        }
        return false
    }
}
