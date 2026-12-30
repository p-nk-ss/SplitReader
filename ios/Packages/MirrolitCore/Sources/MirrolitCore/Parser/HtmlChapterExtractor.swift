import Foundation
import SwiftSoup

/// Shared HTML → chapter-content extraction used by every HTML-based format (EPUB, MOBI).
///
/// Splits a single HTML document into a heading title plus three runs of paragraphs, each in document
/// order: what stands *before* the chapter heading (a headless lead-in chapter), the epigraph (the
/// quotes between the heading and the first other text) and the rest of the chapter — applying the
/// same heuristics across formats.
///
/// A port of `HtmlChapterExtractor.kt`, function by function in the Kotlin order, split over
/// `HtmlChapterExtractor+Quotes.swift`, `+Tables.swift`, `+Lists.swift` and `+Blocks.swift`. What Kotlin
/// notes of versionCode 32's paragraph numbers (`earlier…`) is not here: iOS never had that version. Only
/// the two questions it answers about the chapters are (`Flow.hasOld`, `Quotes.hasOld`). Jsoup calls go through
/// SwiftSoup, or through `JsoupCompat` where SwiftSoup behaves differently (`text()`, `ownText()`,
/// `classNames()`, `closest()`, `body()`, the `<image>` and `<pre>` tree rules). Every length is in
/// UTF-16 units and every trim is Kotlin's (`KotlinText`). SwiftSoup's `Element` is not
/// `Sendable`: documents live only inside the synchronous `parse` call.
enum HtmlChapterExtractor {

    /// Substring markers used to heuristically detect epigraph/verse blocks by CSS class name.
    static let EPIGRAPH_KEYWORDS = [
        "epigraph", "epigraf",
        "poem", "stih", "verse", "stanza",
        "quote", "cite", "citation",
        "litany", "poetry",
    ]

    /// h1–h6: the FIRST h1–h3 in a file is the chapter heading (unchanged); every other heading
    /// tag — later h1–h3, or h4–h6 anywhere — is read as an ordinary paragraph (see `blockText`).
    static let HEADING_TAGS: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    /// An inline image reference. `src` is the raw HTML src/href; `anchorParagraph` indexes into the
    /// chapter's paragraphs (epigraph + main), before which the image renders.
    struct ImageRef: Equatable, Sendable {
        var src: String
        var anchorParagraph: Int
        /// It stands after the file's chapter heading. (Not: before it, or in a file without one.)
        /// EpubParser keeps an SVG or markup picture only when this is set.
        var isAfterHeading: Bool

        init(src: String, anchorParagraph: Int, isAfterHeading: Bool = false) {
            self.src = src
            self.anchorParagraph = anchorParagraph
            self.isAfterHeading = isAfterHeading
        }

        /// Kotlin `copy(anchorParagraph = …)`.
        func withAnchor(_ anchor: Int) -> ImageRef {
            var copy = self
            copy.anchorParagraph = anchor
            return copy
        }
    }

    struct Result: Equatable, Sendable {
        var headingTitle: String?
        var preHeadingParagraphs: [String]
        /// The quotes and verse the chapter opens with; `mainParagraphs` follow, later quotes among them.
        var epigraphParagraphs: [String]
        var mainParagraphs: [String]
        var imageRefs: [ImageRef]

        init(
            headingTitle: String?,
            preHeadingParagraphs: [String],
            epigraphParagraphs: [String],
            mainParagraphs: [String],
            imageRefs: [ImageRef] = []
        ) {
            self.headingTitle = headingTitle
            self.preHeadingParagraphs = preHeadingParagraphs
            self.epigraphParagraphs = epigraphParagraphs
            self.mainParagraphs = mainParagraphs
            self.imageRefs = imageRefs
        }

        var isEmpty: Bool {
            headingTitle == nil &&
                preHeadingParagraphs.isEmpty &&
                epigraphParagraphs.isEmpty &&
                mainParagraphs.isEmpty
        }

        /// The paragraphs and image references held, for the memory budget (`MarkupBudget.keep`).
        var itemCount: Int { preHeadingParagraphs.count + epigraphParagraphs.count + mainParagraphs.count + imageRefs.count }

        /// No heading and no text, only images: a plate, cover or title page.
        var isImageOnly: Bool { isEmpty && !imageRefs.isEmpty }
    }

    /// Elements compared by identity, as Kotlin's identity sets (`IdentityHashMap`) do.
    typealias ElementSet = Set<ObjectIdentifier>

    /// Parses raw HTML bytes the way `Jsoup.parse(stream, "UTF-8", "")` does: a byte-order mark
    /// picks UTF-8, UTF-16 or UTF-32, otherwise UTF-8 — never a `<meta charset>` — with malformed
    /// bytes replaced as the JDK's decoder does (`JsoupCompat.decode`). What it repeats counts against `budget`.
    static func parse(_ content: Data, budget: MarkupBudget? = nil) throws -> Result {
        let html = JsoupCompat.decode(content)
        return try parse(parsed: JsoupCompat.parseWithNamespaces(html), inputUnits: html.utf16Length, budget)
    }

    /// Parses an HTML/XHTML fragment or document supplied as a string.
    static func parse(_ html: String, budget: MarkupBudget? = nil) throws -> Result {
        try parse(parsed: JsoupCompat.parseWithNamespaces(html), inputUnits: html.utf16Length, budget)
    }

    private static func parse(parsed: (document: Document, namespaces: JsoupNamespaces), inputUnits: Int, _ budget: MarkupBudget?) throws -> Result {
        // The parse asks nobody whether it is still wanted, and takes the longest.
        try Task.checkCancellation()
        let doc = parsed.document
        // Project Gutenberg boilerplate/license is wrapped in stable containers; remove it so only
        // the actual book text remains (no-op for non-Gutenberg HTML — selectors won't match).
        try doc.select(
            "div.pg-boilerplate, #pg-header, #pg-footer, #project-gutenberg-license, " +
                "#pg-start-separator, #pg-end-separator"
        ).remove()
        guard let body = JsoupCompat.body(doc) else { return Result(headingTitle: nil, preHeadingParagraphs: [], epigraphParagraphs: [], mainParagraphs: []) }
        let tree = try Tree(doc, parsed.namespaces, inputUnits: inputUnits)
        try Task.checkCancellation()
        let headingEl = JsoupCompat.firstDescendant(body) { ["h1", "h2", "h3"].contains($0.tagName()) }
        // Before anything is gathered: only a file with a heading reads its quotes by level.
        if let headingEl, let budget { try countRepeats(body, headingEl, budget) }
        // Decided ONCE per document (not per row/cell — see findContentsTables): which tables are
        // tables of contents or plate lists, so none of their rows is text to read.
        let contentsTables = headingEl != nil ? try findContentsTables(body, tree) : ElementSet()
        // Decided ONCE per document, same spirit, for <ul>/<ol>: a list where (nearly) every item is
        // a link elsewhere (Don Quixote's list-formatted tables of contents) is never text to read.
        let tocLists = try findTocLists(body, tree)
        // Rows join the paragraphs only where the text lives in tables (see readsTables), and only
        // after a heading: a file with a heading was always one chapter, so the book's chapters stay
        // as they were. A headless table file, or rows before the heading, would add a chapter and
        // renumber every chapter after it — and chapter indices are saved too.
        let readRows = try headingEl != nil && readsTables(body, contentsTables, tree)

        // A small image inside a paragraph of text is a glyph (a Gutenberg drop cap "C"), not an
        // illustration: keep its letter in the text instead of a full-width image after it. Applies
        // everywhere (heading or heading-less file) since it only ever touches text already inside a
        // <p> with other content — it never turns an empty <p> into text.
        // Whether a <p> is blank is read once per <p> (final review M3), the same answer as reading
        // it again at each glyph: a blank <p> gets no replacement (nor does a <p> inside it, which
        // is blank too), and a replacement only adds text to a <p> that already has some.
        var blankParagraph: [ObjectIdentifier: Bool] = [:]
        var replaced = false
        // `body.select("p img")`: every img below body with a p ancestor, in document order
        // (SwiftSoup's descendant combinator walks every img's ancestors: quadratic in depth).
        for glyph in JsoupCompat.descendants(body, where: { $0.tagName() == "img" && tree.hasAncestor($0, .p) }) {
            try Task.checkCancellation()
            guard let p = tree.closest(glyph, .p) else { continue }
            let blank = try blankParagraph[ObjectIdentifier(p)] ?? tree.textIsBlank(p)
            blankParagraph[ObjectIdentifier(p)] = blank
            if blank { continue }
            if try looksLikeGlyph(glyph) {
                // SwiftSoup's replaceWith walks every ancestor of the image.
                try tree.charge(tree.depth(of: glyph))
                try glyph.replaceWith(TextNode(try glyph.attr("alt").kotlinTrim(), nil))
                replaced = true
            }
        }
        if replaced { try tree.refreshBelow() }

        return if let headingEl {
            try parseWithHeading(body, headingEl, contentsTables, tocLists, readRows, tree, budget)
        } else {
            try parseHeadingless(body, tocLists, tree, budget)
        }
    }

    /*
     * CHAPTER STRUCTURE IS v25's (12e9c6f), ALWAYS. Chapter indices are saved (positions, bookmarks,
     * excerpts), so whether a file yields a chapter, an image-only page (whose pictures open the next
     * chapter), or an untitled lead-in chapter before its heading must never change. v26 reads more
     * kinds of block (later headings, lists, pre, dd/dt, text divs), so each of those three decisions
     * is gated on "did v25 find text here", computed by v25's own rule (`legacyHeadingless`,
     * `legacyLeadIn`, `legacyHasBody`) — never on the block type:
     *  - v25 found no text → v25's result stands (empty, or image-only with every image);
     *  - v25 found text but v26 finds none (a contents list of `<li><p><a>` that v26 skips) → v25's
     *    paragraphs stand;
     *  - otherwise v26's richer paragraphs (only paragraph indices inside the chapter shift).
     */

    /// A block of the document that may hold a paragraph or a picture, or a bare text (`BareText`).
    /// (Android marks a bare text with an element of its own, which stands in the list instead.)
    struct Block {
        /// Nil for a bare text.
        let el: Element?
        let bare: BareText.Bare?

        var isImage: Bool { el.map(isImageTag) ?? false }
    }

    /// The elements named one of `tags` below `body` and the `bare` texts, each before the text node it
    /// begins with, in document order.
    private static func blocks(_ body: Element, _ tags: Set<String>, _ bare: [BareText.Bare]) -> [Block] {
        let bareAt = Dictionary(uniqueKeysWithValues: bare.map { (ObjectIdentifier($0.start), $0) })
        var blocks: [Block] = []
        var stack: [Node] = body.getChildNodes().reversed()
        while let node = stack.popLast() {
            if let el = node as? Element {
                if tags.contains(el.tagName()) { blocks.append(Block(el: el, bare: nil)) }
                stack.append(contentsOf: el.getChildNodes().reversed())
            } else if !bareAt.isEmpty, let text = bareAt[ObjectIdentifier(node)] {
                blocks.append(Block(el: nil, bare: text))
            }
        }
        return blocks
    }

    /// Candidates in document order: headings, <p>, <li>, <pre>, <dd>/<dt> and leaf div/section text
    /// blocks (some Gutenberg editions set a chapter's text in divs, not <p> — the illustrated
    /// "Alice", ebook 28885). A blockquote is read by the blocks in it too, or as a leaf itself.
    private static let BLOCK_TAGS: Set<String> = [
        "h1", "h2", "h3", "h4", "h5", "h6", "p", "li", "pre", "dd", "dt", "div", "section", "blockquote", "img", "image",
    ]

    /// A file without an h1–h3: one chapter of paragraphs, or nothing / an image page (see above).
    private static func parseHeadingless(_ body: Element, _ tocLists: ElementSet, _ tree: Tree, _ budget: MarkupBudget?) throws -> Result {
        let legacy = try legacyHeadingless(body, tree)
        if legacy.mainParagraphs.isEmpty { return legacy }
        let captions = try BareText.find(body, captionsOnly: true, tree, budget)

        let blocks = blocks(body, BLOCK_TAGS, captions)
        var texts = [String?](repeating: nil, count: blocks.count)
        // versionCode 32 did not read a leaf blockquote, nor a leaf div in one, nor bare text.
        var isNew = [Bool](repeating: false, count: blocks.count)
        var readWhole = [Bool](repeating: false, count: tree.count)
        var way = WayUp(tree)
        for (i, block) in blocks.enumerated() {
            try Task.checkCancellation()
            if let bare = block.bare {
                if way.next(tree.place(of: bare.block) ?? -1, { readWhole[$0] }) >= 0 { continue }
                texts[i] = try tree.produceV26(bare.text)
                isNew[i] = true
            } else if let el = block.el, !block.isImage {
                texts[i] = try blockText(el, tocLists, ElementSet(), tree).map(tree.produceV26)
                if texts[i] == nil { continue }
                if let place = tree.place(of: el) { readWhole[place] = true }
                let tag = el.tagName()
                isNew[i] = tag == "blockquote" || ((tag == "div" || tag == "section") && tree.hasAncestor(el, .blockquote))
            }
        }
        let merge = try mergeDropCaps(blocks, zip(texts, isNew).map { $1 ? nil : $0 }, tree) { _ in false }

        var paras: [String] = []
        var refs: [ImageRef] = []
        var hasOld = false
        for (i, block) in blocks.enumerated() {
            if merge.skipImage[i] {
                continue
            } else if let el = block.el, block.isImage {
                if let src = try imageSrc(el) { refs.append(ImageRef(src: src, anchorParagraph: paras.count)) }
            } else if let t = texts[i] {
                if !isNew[i] { hasOld = true }
                paras.append((merge.prefix[i] ?? "") + t)
            }
        }
        if !hasOld { return legacy }
        return Result(headingTitle: nil, preHeadingParagraphs: [], epigraphParagraphs: [], mainParagraphs: paras, imageRefs: refs)
    }

    /// v25's heading-less rule, verbatim: `<p>` text (else div/section/blockquote own text > 20 chars).
    private static func legacyHeadingless(_ body: Element, _ tree: Tree) throws -> Result {
        var paras: [String] = []
        var refs: [ImageRef] = []
        for el in try body.select("p, img, image").array() {
            try Task.checkCancellation()
            if el.tagName() == "p" {
                let text = try tree.produce(tree.text(el).kotlinTrim(), .v25)
                if !text.kotlinIsBlank { paras.append(text) }
            } else {
                if let src = try imageSrc(el) { refs.append(ImageRef(src: src, anchorParagraph: paras.count)) }
            }
        }
        if paras.isEmpty {
            paras += try body.select("div, section, blockquote").array()
                .map { tree.ownText($0).kotlinTrim() }.filter { $0.utf16Length > 20 }.map(tree.produceV25)
        }
        let count = paras.count
        return Result(headingTitle: nil, preHeadingParagraphs: [], epigraphParagraphs: [], mainParagraphs: paras,
                      imageRefs: refs.map { $0.withAnchor(min($0.anchorParagraph, count)) })
    }

    /// A file with a chapter heading: an optional lead-in chapter, then the chapter (see above).
    private static func parseWithHeading(
        _ body: Element,
        _ headingEl: Element,
        _ contentsTables: ElementSet,
        _ tocLists: ElementSet,
        _ readRows: Bool,
        _ tree: Tree,
        _ budget: MarkupBudget?
    ) throws -> Result {
        let headingText = try tree.text(headingEl)
        let headingTitle: String? = headingText.kotlinIsBlank ? nil : headingText
        let bareTexts = try BareText.find(body, captionsOnly: false, tree, budget)
        let blocks = blocks(body, readRows ? BLOCK_TAGS.union(["tr"]) : BLOCK_TAGS, bareTexts)
        let headingIdx = blocks.firstIndex { $0.el === headingEl } ?? -1
        // The lead-in (before the heading) is read with the new block types only where v25 already
        // made it a chapter: Gutenberg's own "other editions of this ebook" notice is an h4 outside
        // the boilerplate containers right before the title heading (alice-illustrated, ebook
        // 28885) — reading it would add a chapter and renumber every chapter after it.
        let legacyLeadIn = try legacyLeadIn(blocks[..<max(headingIdx, 0)], tree)

        // What each block contributes, decided once (also used by the drop-cap lookahead, so a
        // drop cap only ever merges into text that is actually read).
        var rowsRead = ElementSet()
        let quotes = Quotes(headingIdx, headingEl, tree)
        var texts = [String?](repeating: nil, count: blocks.count)
        var isQuote = [Bool](repeating: false, count: blocks.count)
        var inQuote = [Bool](repeating: false, count: blocks.count) // of these, those in a blockquote or one themselves
        for (i, block) in blocks.enumerated() {
            try Task.checkCancellation()
            let after = i > headingIdx
            if i == headingIdx || block.isImage || (!after && legacyLeadIn.isEmpty) { continue }
            guard let el = block.el else {
                guard let bare = block.bare else { continue }
                if !quotes.isRead(with: bare.block, i) { texts[i] = try tree.produceV26(bare.text) }
                inQuote[i] = tree.closest(bare.block, .blockquote) != nil
                isQuote[i] = inQuote[i]
                continue
            }
            let tag = el.tagName()
            // A table in a list item is read with that item — never twice. Rows come before their
            // cells' blocks in document order, so rowsRead is complete for a cell's blocks by the
            // time they come.
            func row() throws -> String? {
                if !after || tree.hasAncestor(el, .items) { return nil }
                let text = try rowText(el, contentsTables, tree)
                if text != nil { rowsRead.insert(ObjectIdentifier(el)) }
                return text
            }
            let text: String?
            if tag == "blockquote" {
                text = try quotes.textOfQuote(el, i)
                isQuote[i] = true
                inQuote[i] = true
            } else if tree.hasAncestor(el, .blockquote) {
                // What is in a blockquote is read block by block, as outside one, unless the
                // blockquote is read whole; an item inside it with its paragraphs, as any item is.
                if try quotes.readWith(el, i) != nil {
                    text = nil
                } else if tag == "p" {
                    text = try tree.textIsBlank(el) ? nil : tree.text(el).kotlinTrim()
                } else {
                    text = try tag == "tr" ? row() : blockText(el, tocLists, rowsRead, tree)
                }
                isQuote[i] = true
                inQuote[i] = true
            } else if tag == "tr" {
                text = try row()
            } else {
                text = try blockText(el, tocLists, rowsRead, tree)
                // Only a <p> outside a blockquote is ever taken for a quote by its looks: verse set
                // in divs (Gutenberg's div.poem > div.stanza, Dracula's "Denn die Todten reiten
                // schnell") and every other block type is ordinary text of the chapter.
                isQuote[i] = try text != nil && tag == "p" && looksLikeEpigraph(el, tree)
            }
            if let text {
                texts[i] = try tree.produceV26(text)
                quotes.noteRead(el, i)
            }
        }
        // An initial passes over what is new to the next block, as before: bare text, and before the
        // heading the quotes.
        let initialsGoTo = blocks.indices.map { j in blocks[j].el == nil || (inQuote[j] && j < headingIdx) ? nil : texts[j] }
        let merge = try mergeDropCaps(blocks, initialsGoTo, tree) { j in
            let tag = blocks[j].el?.tagName()
            return j == headingIdx || (tag == "blockquote" && j > headingIdx) || (tag == "tr" && texts[j] != nil)
        }

        var leadIn: [String] = []
        // The quotes and the bare text in it are new: whether there is a lead-in is asked of the others.
        var leadInStands = false
        var leadingImageRefs: [ImageRef] = [] // before the heading: they open the chapter
        var chapter = Flow()
        for (i, block) in blocks.enumerated() {
            let after = i > headingIdx
            if i == headingIdx || merge.skipImage[i] {
                continue
            } else if let el = block.el, block.isImage {
                guard let src = try imageSrc(el) else { continue }
                if after { chapter.image(src) } else { leadingImageRefs.append(ImageRef(src: src, anchorParagraph: 0)) }
            } else if let t = texts[i] {
                let text = (merge.prefix[i] ?? "") + t
                if after {
                    chapter.text(text, isQuote: isQuote[i])
                } else {
                    leadIn.append(text)
                    if !inQuote[i] && block.el != nil { leadInStands = true }
                }
            }
        }

        let pre = leadInStands ? leadIn : legacyLeadIn
        // A heading without text (an image in an <h1>) makes the chapter exist only through its
        // paragraphs — so whether it has any is v25's call too, and versionCode 32's.
        if headingTitle == nil {
            let hasOld = try blocks.indices.contains { $0 > headingIdx && texts[$0] != nil && blocks[$0].el != nil && !inQuote[$0] }
                || quotes.hasOld(blocks)
            if try !hasOld || !legacyHasBody(blocks[(headingIdx + 1)...], contentsTables, tree) {
                chapter = try legacyFlow(blocks[(headingIdx + 1)...], contentsTables, tree)
            }
        }
        return Result(headingTitle: headingTitle, preHeadingParagraphs: pre, epigraphParagraphs: chapter.epigraph,
                      mainParagraphs: chapter.main, imageRefs: leadingImageRefs + chapter.images)
    }

    /// A chapter's paragraphs and pictures as they come in the document.
    private struct Flow {
        private var paragraphs: [String] = []
        private var opening = 0
        private(set) var images: [ImageRef] = []

        mutating func text(_ text: String, isQuote: Bool) {
            if isQuote && opening == paragraphs.count { opening += 1 }
            paragraphs.append(text)
        }

        mutating func image(_ src: String) {
            images.append(ImageRef(src: src, anchorParagraph: paragraphs.count, isAfterHeading: true))
        }

        /// The quotes before the first other text; a picture does not end them.
        var epigraph: [String] { Array(paragraphs[..<opening]) }
        var main: [String] { Array(paragraphs[opening...]) }
    }

    /// The chapter by v25's rule (`legacyHasBody`, which decides that there is one) in document order,
    /// for a file where v26's blocks have no text: so there is no blockquote with text either.
    private static func legacyFlow(_ blocks: ArraySlice<Block>, _ contentsTables: ElementSet, _ tree: Tree) throws -> Flow {
        var chapter = Flow()
        for block in blocks {
            try Task.checkCancellation()
            guard let el = block.el else { continue }
            if block.isImage {
                if let src = try imageSrc(el) { chapter.image(src) }
            } else if tree.hasAncestor(el, .blockquote) {
                continue
            } else if el.tagName() == "tr" {
                if let row = try rowText(el, contentsTables, tree) { chapter.text(try tree.produceV25(row), isQuote: false) }
            } else if try el.tagName() == "p" && !tree.textIsBlank(el) {
                chapter.text(try tree.produceV25(tree.text(el).kotlinTrim()), isQuote: try looksLikeEpigraph(el, tree))
            }
        }
        return chapter
    }

    // v25's rule for a file with a heading (Kotlin's `legacyWithHeading`, verbatim there), by the two
    // things asked of it: the lead-in, and whether there is any text after the heading. The quotes it
    // read again at every level are not gathered for that.

    /// The paragraphs v25 read before the heading.
    private static func legacyLeadIn(_ blocks: ArraySlice<Block>, _ tree: Tree) throws -> [String] {
        var paragraphs: [String] = []
        for block in blocks {
            try Task.checkCancellation()
            guard let el = block.el, el.tagName() == "p", !tree.hasAncestor(el, .blockquote), try !tree.textIsBlank(el) else { continue }
            paragraphs.append(try tree.produceV25(tree.text(el).kotlinTrim()))
        }
        return paragraphs
    }

    /// Whether v25 read any text among `blocks`, those after the heading.
    private static func legacyHasBody(_ blocks: ArraySlice<Block>, _ contentsTables: ElementSet, _ tree: Tree) throws -> Bool {
        try blocks.contains { block in
            guard let el = block.el else { return false }
            switch el.tagName() {
            case "blockquote": return try !tree.textIsBlank(el)
            case "p": return try !tree.hasAncestor(el, .blockquote) && !tree.textIsBlank(el)
            case "tr": return try !tree.hasAncestor(el, .blockquote) && rowText(el, contentsTables, tree) != nil
            default: return false
            }
        }
    }

    /// Per element: the drop-cap letters to put in front of its text, and the drop-cap images dropped.
    private struct DropCaps {
        var prefix: [String?]
        var skipImage: [Bool]
    }

    /// A drop cap standing alone in its own container (Alice's `<div class="figleft"><img
    /// alt="A"/></div>`, no sibling text or element — an in-<p> glyph is handled in `parse` instead),
    /// followed by the next block that is ACTUALLY READ (`texts` non-nil), whose text starts with a
    /// letter: merge the alt into that block instead of emitting an image ("A" + "LICE was…" =
    /// "ALICE was…"). The search stops at a `boundary` — the chapter heading, a blockquote or a table
    /// row — and then the image stays a picture, as before: an ornament initial before the heading
    /// must not lose both its picture and its letter. A drop cap inside a block that is read whole (a
    /// list item, pre, blockquote) also stays a picture. Whether a space belongs between the alt and
    /// the block's text depends on the source (Chapter VIII's whole-word "A" is followed by spaces,
    /// which Element.text() normalizes away), hence `startsWithRawWhitespace`.
    private static func mergeDropCaps(_ blocks: [Block], _ texts: [String?], _ tree: Tree, _ boundary: (Int) -> Bool) throws -> DropCaps {
        var prefix = [String?](repeating: nil, count: blocks.count)
        var skip = [Bool](repeating: false, count: blocks.count)
        // stop[i]: the first j >= i where the search below stops (a boundary, or a block that is
        // read), else blocks.count. Computed once from the end, so a run of drop caps is not
        // scanned again for each of them; the same j as scanning forward from i.
        var stop = [Int](repeating: blocks.count, count: blocks.count + 1)
        for j in stride(from: blocks.count - 1, through: 0, by: -1) {
            stop[j] = boundary(j) || texts[j] != nil ? j : stop[j + 1]
        }
        for (i, block) in blocks.enumerated() {
            try Task.checkCancellation()
            guard let el = block.el, block.isImage, try looksLikeGlyph(el), try isStandaloneGlyphContainer(el, tree) else { continue }
            if tree.hasAncestor(el, .readWhole) { continue }
            let j = stop[i + 1]
            if j >= blocks.count || boundary(j) { continue }
            let nextText = texts[j]!.kotlinTrimStart()
            if nextText.isEmpty || !nextText.kotlinFirstCharIsLetter { continue }
            let sep = blocks[j].el.map(startsWithRawWhitespace) == true ? " " : ""
            let letters = try tree.produce(try el.attr("alt").kotlinTrim() + sep, .v26)
            if prefix[j] == nil { prefix[j] = letters } else { prefix[j]!.append(letters) }
            skip[i] = true
        }
        return DropCaps(prefix: prefix, skipImage: skip)
    }

    /// One block's own readable text, or nil if it contributes nothing. Each text is read once: an
    /// element inside a `<pre>` is read through that pre; one inside a list/definition item (`li`,
    /// `dd`, `dt`) through that item's own text — except a nested item, which is read by itself (see
    /// `itemOwnText`); one inside a table row that is read as a row (`rowsRead`) through that row.
    private static func blockText(_ el: Element, _ tocLists: ElementSet, _ rowsRead: ElementSet, _ tree: Tree) throws -> String? {
        let tag = el.tagName()
        if tree.hasAncestor(el, .pre) { return nil }
        if !ITEM_TAGS.contains(tag) && tree.hasAncestor(el, .items) { return nil }
        if !rowsRead.isEmpty, let tr = tree.nearestAncestor(el, .tr), rowsRead.contains(ObjectIdentifier(tr)) { return nil }
        let text: String? = switch tag {
        case "li": try liText(el, tocLists, tree)
        case "dd", "dt": try itemOwnText(el, tree)
        case "pre": try preText(el, tree)
        case "div", "section", "blockquote": try isLeafTextBlock(el, tree) ? tree.text(el).kotlinTrim() : nil
        default: try tree.text(el).kotlinTrim() // p, h1–h6
        }
        guard let text, !text.kotlinIsBlank else { return nil }
        return text
    }

    static let ITEM_TAGS: Set<String> = ["li", "dd", "dt"]

    // Kotlin's PRE, BLOCKQUOTE, ITEM_TAGS and READ_WHOLE_TAGS ancestor sets, `hasAncestor` and
    // `nearestAncestor`: `Tree.Tags` (`.pre`, `.blockquote`, `.items`, `.readWhole`) and
    // `Tree.hasAncestor` / `Tree.nearestAncestor`, answered once per document.
}
