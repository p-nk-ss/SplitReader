package com.example.splitreader.domain.parser

import com.example.splitreader.domain.parser.util.MarkupBudget
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode
import org.jsoup.select.NodeTraversor
import org.jsoup.select.NodeVisitor

/**
 * Text that stands straight in a container of an HTML document, in no paragraph: prose split by `<br>`,
 * a line beside a `<p>`, a caption beside its picture. versionCode 32 did not read it.
 *
 * [mark] puts an empty element, [TAG], at the start of each run of it (text and inline markup up to the
 * next block or two `<br>` in a row), so that it can be read with the other blocks in document order; the
 * text of what is around it stays the same to the letter. Left out, by general signs only: a run without a letter (a page number, stars), a run whose
 * letters are all in links (navigation), and what is marked as a page number. A paragraph, an item, a
 * heading, a `<pre>`, a table and a `<nav>` have rules of their own, for all that is in them.
 */
internal object BareText {
    /**
     * A tag no book uses. It has to be one that jsoup knows as inline: between a block and what follows it
     * text() has a space only before a text or such a tag.
     */
    const val TAG = "keygen"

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
     * Marks the runs in [body] and returns them by their marks. With [captionsOnly] just those in a figure or beside a
     * picture in a container without blocks: in a file without a heading other bare text is what tools
     * put on every page.
     */
    fun mark(body: Element, captionsOnly: Boolean, budget: MarkupBudget?): Map<Element, List<Node>> {
        val runs = java.util.IdentityHashMap<Element, List<Node>>()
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
                    val splits = isBlock || el.isSplit || (!captionsOnly && isSecondBreak(node))
                    if (splits) around.isSplit = true
                    if (isBlock || el.holdsBlock) around.holdsBlock = true
                    if (node.tagName() in PICTURES || el.holdsPicture) around.holdsPicture = true
                    if (!isBlock && el.isSplit) (around.splitInline ?: identitySet().also { around.splitInline = it }).add(node)
                }
                if (el.isClosed || !(node.tagName() in CONTAINERS || (!isBlock && el.isSplit))) return
                val isCaptioned = el.inFigure || (node.tagName() in CONTAINERS && el.holdsPicture && !el.holdsBlock)
                if (!captionsOnly || isCaptioned) markRuns(el, runs, budget)
            }
        }, body)
        return runs
    }

    /** The text of a run, without the page numbers in it. */
    fun textOf(run: List<Node>): String {
        val copy = Element(TAG)
        for (node in run) copy.appendChild(node.clone())
        copy.allElements.filter(::isPageMark).forEach(Node::remove)
        return copy.text().trim()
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

    private fun markRuns(container: Open, runs: MutableMap<Element, List<Node>>, budget: MarkupBudget?) {
        val children = container.el.childNodes().toList()
        val marked = ArrayList<Node>(children.size)
        val run = ArrayList<Node>()
        val before = runs.size
        fun end() {
            // Pictures, breaks and blanks around a text are not part of it.
            val first = run.indexOfFirst(::hasText)
            if (first < 0 || container.isLink || run.none(::hasLetterOutsideLinks)) {
                marked += run
            } else {
                budget?.beforeBareText(runs.size + 1)
                val mark = Element(TAG)
                runs[mark] = run.subList(first, run.indexOfLast(::hasText) + 1).toList()
                marked += run.subList(0, first)
                marked += mark
                marked += run.subList(first, run.size)
            }
            run.clear()
        }
        for (child in children) {
            when {
                child is Element && (child.tagName() in BLOCKS || container.splitInline?.contains(child) == true) -> {
                    end()
                    marked += child
                }
                child is Element && isSecondBreak(child) -> {
                    end()
                    marked += child
                }
                else -> run += child
            }
        }
        end()
        if (runs.size == before) return
        // All at once: each one put between them would renumber the rest.
        container.el.empty()
        for (node in marked) container.el.appendChild(node)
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

    /** A `<br>` with nothing but blanks between it and the one before. */
    private fun isSecondBreak(node: Node): Boolean {
        if ((node as? Element)?.tagName() != "br") return false
        var before = node.previousSibling()
        while (before is TextNode && before.isBlank) before = before.previousSibling()
        return (before as? Element)?.tagName() == "br"
    }

    private fun hasText(node: Node): Boolean = anyText(node) { text, _ -> !text.isBlank }

    private fun hasLetterOutsideLinks(node: Node): Boolean = anyText(node) { text, inLink -> !inLink && text.wholeText.any(Char::isLetter) }

    /** Whether a text in [node], but for page numbers, is [wanted]. */
    private fun anyText(node: Node, wanted: (text: TextNode, inLink: Boolean) -> Boolean): Boolean {
        val rest = ArrayDeque<Pair<Node, Boolean>>()
        rest.addLast(node to false)
        while (rest.isNotEmpty()) {
            val (next, inLink) = rest.removeLast()
            if (next is TextNode) {
                if (wanted(next, inLink)) return true
            } else if (next is Element && next.tagName() !in PICTURES && !isPageMark(next)) {
                next.childNodes().forEach { rest.addLast(it to (inLink || isLink(next))) }
            }
        }
        return false
    }
}
