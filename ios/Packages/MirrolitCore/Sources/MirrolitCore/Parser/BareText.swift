import Foundation
import SwiftSoup

/// Text that stands straight in a container of an HTML document, in no paragraph: prose split by `<br>`,
/// a line beside a `<p>`, a caption beside its picture. Android's versionCode 32 did not read it.
///
/// `find` gives each run of it (text and inline markup up to the next block or two `<br>` in a row) with the
/// text node it begins with, so that it can be read with the blocks in document order. A run longer than
/// `LONG` is prose with a `<br>` after each paragraph: each of its lines is one. A shorter one stays whole,
/// as a verse should.
///
/// Left out, by general signs only: a run without a letter (a page number, stars), a run whose letters are
/// all in links (navigation), and what is marked as a page number. A paragraph, an item, a heading, a
/// `<pre>`, a table and a `<nav>` have rules of their own, for all that is in them.
///
/// A port of `BareText.kt`, but for one thing: Android puts an empty element before each run, for its
/// `select` to find; here the tree stays as it is.
enum BareText {
    /// The most characters (UTF-16) of a run that is one paragraph with all its `<br>`.
    private static let LONG = 1000

    private static let CONTAINERS: Set<String> = [
        "body", "div", "section", "article", "aside", "main", "header", "footer", "hgroup", "center", "address",
        "figure", "figcaption", "blockquote", "form", "fieldset", "details",
    ]
    /// Blocks with rules of their own.
    private static let CLOSED: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "dl", "li", "dd", "dt", "pre", "table", "nav",
    ]
    private static let BLOCKS = CONTAINERS.union(CLOSED).union(["hr", "caption", "thead", "tbody", "tfoot", "tr", "td", "th", "summary"])
    private static let CAPTIONED: Set<String> = ["figure", "figcaption"]
    private static let PICTURES: Set<String> = ["img", "image", "svg"]

    /// A paragraph of bare text.
    struct Bare {
        let text: String
        /// The block it stands in, however deep in inline markup.
        let block: Element
        /// The node its text begins with.
        let start: TextNode
    }

    /// The bare text in `body`, without the page numbers in it. With `captionsOnly` just what is in a
    /// figure or beside a picture in a container without blocks: in a file without a heading other bare
    /// text is what tools put on every page.
    static func find(_ body: Element, captionsOnly: Bool, _ tree: HtmlChapterExtractor.Tree, _ budget: MarkupBudget?) throws -> [Bare] {
        var texts: [Bare] = []
        var open: [Open] = []
        try JsoupCompat.traverse(body, head: { node in
            if let el = node as? Element { open.append(Open(el, around: open.last)) }
        }, tail: { node in
            // At the end of an element all that is in it is known.
            guard node is Element else { return }
            try Task.checkCancellation()
            let el = open.removeLast()
            if let around = open.last {
                if el.isBlock || el.isSplit || ((!captionsOnly || el.inFigure) && isSecondBreak(node)) { around.isSplit = true }
                if el.isBlock || el.holdsBlock { around.holdsBlock = true }
                if PICTURES.contains(el.tag) || el.holdsPicture { around.holdsPicture = true }
                if !el.isBlock && el.isSplit { around.splitInline.insert(ObjectIdentifier(node)) }
            }
            let isContainer = CONTAINERS.contains(el.tag)
            if el.isClosed || !(isContainer || (!el.isBlock && el.isSplit)) { return }
            let isCaptioned = el.inFigure || (isContainer && el.holdsPicture && !el.holdsBlock)
            if !captionsOnly || isCaptioned { try findRuns(el, &texts, tree, budget) }
        })
        return texts
    }

    /// An element that has begun.
    private final class Open {
        let el: Element
        let tag: String
        let isBlock: Bool
        let block: Element
        let isClosed: Bool
        let isLink: Bool
        let inFigure: Bool
        var holdsBlock = false
        var holdsPicture = false
        /// A block or two `<br>` in a row are in it: its text is no single run.
        var isSplit = false
        /// Its inline children that are split.
        var splitInline: Set<ObjectIdentifier> = []

        init(_ el: Element, around: Open?) {
            self.el = el
            tag = el.tagName()
            isBlock = BLOCKS.contains(tag)
            block = isBlock ? el : around?.block ?? el
            isClosed = around?.isClosed == true || CLOSED.contains(tag) || isPageMark(el)
            isLink = around?.isLink == true || BareText.isLink(el)
            inFigure = around?.inFigure == true || CAPTIONED.contains(tag)
        }
    }

    private static func findRuns(_ container: Open, _ texts: inout [Bare], _ tree: HtmlChapterExtractor.Tree, _ budget: MarkupBudget?) throws {
        var run: [Node] = []
        func end() throws {
            defer { run.removeAll(keepingCapacity: true) }
            if container.isLink || !run.contains(where: hasLetterOutsideLinks) { return }
            for piece in paragraphs(of: run, tree) {
                try budget?.beforeBareText(texts.count + 1)
                texts.append(Bare(text: piece.text, block: container.block, start: piece.start))
            }
        }
        for child in container.el.getChildNodes() {
            if let el = child as? Element,
               BLOCKS.contains(el.tagName()) || container.splitInline.contains(ObjectIdentifier(el)) || isSecondBreak(el) {
                try end()
            } else {
                run.append(child)
            }
        }
        try end()
    }

    private static func paragraphs(of run: [Node], _ tree: HtmlChapterExtractor.Tree) -> [PieceReader.Piece] {
        let whole = pieces(of: run, atBreaks: false, tree)
        return whole.contains { $0.text.utf16Length > LONG } ? pieces(of: run, atBreaks: true, tree) : whole
    }

    /// What is in `run` but for page numbers: one text, or one for each line of it.
    private static func pieces(of run: [Node], atBreaks: Bool, _ tree: HtmlChapterExtractor.Tree) -> [PieceReader.Piece] {
        var reader = PieceReader(atBreaks: atBreaks, tree: tree)
        for node in run { JsoupCompat.filter(node, head: { reader.head($0) }, tail: { reader.tail($0) }) }
        reader.end()
        return reader.pieces
    }

    /// Reads texts with the spaces `Element.text` gives them, in one pass. A text of its own for each line
    /// would need a copy of all the elements around it, and a page may leave every tag open, so that these
    /// are as many as the lines.
    private struct PieceReader {
        /// A paragraph of bare text, and the node its text begins with.
        struct Piece { let start: TextNode; let text: String }

        let atBreaks: Bool
        let tree: HtmlChapterExtractor.Tree
        var pieces: [Piece] = []
        private var text = String.UnicodeScalarView()
        private var start: TextNode?
        /// What has just ended is a block to Jsoup: a text or an inline element right after it needs a space.
        private var isAfterBlock = false

        init(atBreaks: Bool, tree: HtmlChapterExtractor.Tree) {
            self.atBreaks = atBreaks
            self.tree = tree
        }

        mutating func end() {
            // As text() trims, then the no-break spaces.
            if let start { pieces.append(Piece(start: start, text: String(text).javaTrim().kotlinTrim())) }
            start = nil
            text = String.UnicodeScalarView()
            isAfterBlock = false
        }

        /// False: neither what is in `node` nor its tail.
        mutating func head(_ node: Node) -> Bool {
            let el = node as? Element
            if let el, isPageMark(el) { return false }
            if let el, atBreaks, el.tagName() == "br" {
                end()
                return false
            }
            let info = el.map(tree.info)
            if isAfterBlock, node is TextNode || info?.formatAsBlock == false { space() }
            isAfterBlock = false
            if let node = node as? TextNode {
                let whole = node.getWholeText()
                if start == nil && !whole.kotlinIsBlank { start = node }
                if let parent = node.parent() as? Element, tree.info(parent).preserveDistance <= 5 {
                    text.append(contentsOf: whole.unicodeScalars)
                } else {
                    JsoupCompat.appendNormalisedWhitespace(&text, whole, stripLeading: JsoupCompat.lastCharIsWhitespace(text))
                }
            } else if let el, let info {
                if !text.isEmpty && (info.isBlock || el.tagName() == "br") { space() }
                if PICTURES.contains(el.tagName()) {
                    // Only its place: words in a drawing are part of the drawing.
                    isAfterBlock = info.isBlock
                    return false
                }
            }
            return true
        }

        mutating func tail(_ node: Node) {
            // After a text or a comment nothing has ended; after the last child of an element that element has.
            isAfterBlock = (node as? Element).map { tree.info($0).isBlock } ?? false
        }

        private mutating func space() {
            if !JsoupCompat.lastCharIsWhitespace(text) { text.append(" ") }
        }
    }

    private static func isLink(_ el: Element) -> Bool { el.tagName() == "a" && el.hasAttr("href") }

    /// Marked as the number of a printed page, as EPUB, ARIA or the usual class names have it.
    private static func isPageMark(_ el: Element) -> Bool {
        // By name, never through `getAttributes()`: that turns every attribute of the element into an
        // object that stays as long as the tree, more than the tree itself weighs.
        func attr(_ name: String) -> String { (try? el.attr(name)) ?? "" }
        return attr("epub:type").kotlinContainsIgnoringCase("pagebreak") || scalarsEqual(attr("role"), "doc-pagebreak") ||
            JsoupCompat.classNames(el).contains { name in
                let lower = name.kotlinLowercased()
                return PAGE_CLASSES.contains { lower.kotlinContains($0) }
            }
    }

    private static let PAGE_CLASSES = ["pagenum", "page-num", "pageno"]

    /// A `<br>` with nothing but blanks and comments between it and the one before.
    private static func isSecondBreak(_ node: Node) -> Bool {
        guard (node as? Element)?.tagName() == "br" else { return false }
        var before = node.previousSibling()
        while let node = before, node is Comment || (node as? TextNode)?.getWholeText().kotlinIsBlank == true { before = node.previousSibling() }
        return (before as? Element)?.tagName() == "br"
    }

    /// Whether a text in `node`, but for page numbers and drawings, has a letter in no link.
    private static func hasLetterOutsideLinks(_ node: Node) -> Bool {
        var rest: [(node: Node, inLink: Bool)] = [(node, false)]
        while let (next, inLink) = rest.popLast() {
            if let text = next as? TextNode {
                if !inLink && text.getWholeText().utf16.contains(where: utf16UnitIsLetter) { return true }
            } else if let el = next as? Element, !PICTURES.contains(el.tagName()), !isPageMark(el) {
                let isLink = inLink || isLink(el)
                for child in el.getChildNodes() { rest.append((child, isLink)) }
            }
        }
        return false
    }
}
