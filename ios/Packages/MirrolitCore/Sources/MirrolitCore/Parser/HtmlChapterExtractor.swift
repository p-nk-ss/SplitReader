import Foundation
import SwiftSoup

/// Shared HTML → chapter-content extraction used by every HTML-based format (EPUB, MOBI).
///
/// Splits a single HTML document into a heading title plus three paragraph buckets:
/// content that appears *before* the chapter heading (a headless lead-in chapter),
/// epigraph/verse paragraphs, and the main body — applying the same heuristics across formats.
///
/// A port of `HtmlChapterExtractor.kt`, function by function in the Kotlin order, split over
/// `HtmlChapterExtractor+Tables.swift`, `+Lists.swift` and `+Blocks.swift`. Jsoup calls go through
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
    /// FINAL chapter paragraph list (epigraph + main), before which the image renders.
    struct ImageRef: Equatable, Sendable {
        var src: String
        var anchorParagraph: Int
        /// Produced before 2026-10 too (an image after the heading). EpubParser keeps an SVG or
        /// markup picture only when this is set; it is not carried into `ChapterImage`.
        var inLegacyLayout: Bool

        init(src: String, anchorParagraph: Int, inLegacyLayout: Bool = false) {
            self.src = src
            self.anchorParagraph = anchorParagraph
            self.inLegacyLayout = inLegacyLayout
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

        /// No heading and no text, only images: a plate, cover or title page.
        var isImageOnly: Bool { isEmpty && !imageRefs.isEmpty }
    }

    /// Elements compared by identity, as Kotlin's identity sets (`IdentityHashMap`) do.
    typealias ElementSet = Set<ObjectIdentifier>

    /// Parses raw HTML bytes the way `Jsoup.parse(stream, "UTF-8", "")` does: a byte-order mark
    /// picks UTF-8, UTF-16 or UTF-32, otherwise UTF-8 — never a `<meta charset>` — with malformed
    /// bytes replaced as the JDK's decoder does (`JsoupCompat.decode`).
    static func parse(_ content: Data) throws -> Result {
        let html = JsoupCompat.decode(content)
        return try parse(parsed: JsoupCompat.parseWithNamespaces(html), inputUnits: html.utf16Length)
    }

    /// Parses an HTML/XHTML fragment or document supplied as a string.
    static func parse(_ html: String) throws -> Result {
        try parse(parsed: JsoupCompat.parseWithNamespaces(html), inputUnits: html.utf16Length)
    }

    private static func parse(parsed: (document: Document, namespaces: JsoupNamespaces), inputUnits: Int) throws -> Result {
        let doc = parsed.document
        // Project Gutenberg boilerplate/license is wrapped in stable containers; remove it so only
        // the actual book text remains (no-op for non-Gutenberg HTML — selectors won't match).
        try doc.select(
            "div.pg-boilerplate, #pg-header, #pg-footer, #project-gutenberg-license, " +
                "#pg-start-separator, #pg-end-separator"
        ).remove()
        guard let body = JsoupCompat.body(doc) else { return Result(headingTitle: nil, preHeadingParagraphs: [], epigraphParagraphs: [], mainParagraphs: []) }
        let tree = Tree(doc, parsed.namespaces, inputUnits: inputUnits)
        let headingEl = try body.select("h1, h2, h3").first()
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
        if replaced { tree.refreshBelow() }

        return if let headingEl {
            try parseWithHeading(body, headingEl, contentsTables, tocLists, readRows, tree)
        } else {
            try parseHeadingless(body, tocLists, tree)
        }
    }

    /*
     * CHAPTER STRUCTURE IS v25's (12e9c6f), ALWAYS. Chapter indices are saved (positions, bookmarks,
     * excerpts), so whether a file yields a chapter, an image-only page (whose pictures open the next
     * chapter), or an untitled lead-in chapter before its heading must never change. v26 reads more
     * kinds of block (later headings, lists, pre, dd/dt, text divs), so each of those three decisions
     * is gated on "did v25 find text here", computed by v25's own rule (`legacyHeadingless`,
     * `legacyWithHeading`) — never on the block type:
     *  - v25 found no text → v25's result stands (empty, or image-only with every image);
     *  - v25 found text but v26 finds none (a contents list of `<li><p><a>` that v26 skips) → v25's
     *    paragraphs stand;
     *  - otherwise v26's richer paragraphs (only paragraph indices inside the chapter shift).
     */

    /// A file without an h1–h3: one chapter of paragraphs, or nothing / an image page (see above).
    private static func parseHeadingless(_ body: Element, _ tocLists: ElementSet, _ tree: Tree) throws -> Result {
        let legacy = try legacyHeadingless(body, tree)
        if legacy.mainParagraphs.isEmpty { return legacy }

        // Candidates in document order: headings, <p>, <li>, <pre>, <dd>/<dt> and leaf div/section text
        // blocks (some Gutenberg editions set a chapter's text in divs, not <p> — the illustrated
        // "Alice", ebook 28885).
        let elements = try body.select("h1, h2, h3, h4, h5, h6, p, li, pre, dd, dt, div, section, img, image").array()
        let noRows = ElementSet()
        let texts: [String?] = try elements.map { el in
            try Task.checkCancellation()
            return isImageTag(el) ? nil : try blockText(el, tocLists, noRows, tree).map(tree.produceV26)
        }
        let merge = try mergeDropCaps(elements, texts, tree) { _ in false }

        var paras: [String] = []
        var refs: [ImageRef] = []
        for (i, el) in elements.enumerated() {
            if merge.skipImage[i] {
                continue
            } else if isImageTag(el) {
                if let src = try imageSrc(el) { refs.append(ImageRef(src: src, anchorParagraph: paras.count)) }
            } else if let t = texts[i] {
                paras.append((merge.prefix[i] ?? "") + t)
            }
        }
        if paras.isEmpty { return legacy }
        let count = paras.count
        return Result(headingTitle: nil, preHeadingParagraphs: [], epigraphParagraphs: [], mainParagraphs: paras,
                      imageRefs: refs.map { $0.withAnchor(min($0.anchorParagraph, count)) })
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
        _ tree: Tree
    ) throws -> Result {
        let headingText = try tree.text(headingEl)
        let headingTitle: String? = headingText.kotlinIsBlank ? nil : headingText
        let elements = try body.select(
            "h1, h2, h3, h4, h5, h6, blockquote, p, li, pre, dd, dt, div, section, img, image" + (readRows ? ", tr" : "")
        ).array()
        let legacy = try legacyWithHeading(elements, headingTitle, contentsTables, tree)
        let headingIdx = elements.firstIndex { $0 === headingEl } ?? -1
        // The lead-in (before the heading) is read with the new block types only where v25 already
        // made it a chapter: Gutenberg's own "other editions of this ebook" notice is an h4 outside
        // the boilerplate containers right before the title heading (alice-illustrated, ebook
        // 28885) — reading it would add a chapter and renumber every chapter after it.
        let leadInIsChapter = !legacy.preHeadingParagraphs.isEmpty

        // What each element contributes, decided once (also used by the drop-cap lookahead, so a
        // drop cap only ever merges into text that is actually read).
        var rowsRead = ElementSet()
        var texts = [String?](repeating: nil, count: elements.count)
        var quotes = [[String]?](repeating: nil, count: elements.count)
        for (i, el) in elements.enumerated() {
            try Task.checkCancellation()
            let tag = el.tagName()
            let after = i > headingIdx
            if i == headingIdx || isImageTag(el) {
                continue
            } else if tag == "tr" {
                // A table in a blockquote is read with the blockquote (as an epigraph), and one in a
                // list item with that item — never twice. Rows come before their cells' blocks in
                // document order, so rowsRead is complete for a cell's blocks by the time they come.
                if after && !tree.hasAncestor(el, .blockquote) && !tree.hasAncestor(el, .items) {
                    texts[i] = try rowText(el, contentsTables, tree).map(tree.produceV26)
                    if texts[i] != nil { rowsRead.insert(ObjectIdentifier(el)) }
                }
            } else if tag == "blockquote" {
                // Blockquotes are read as before v26 (as epigraph, after the heading only); anything
                // inside one is read through it, or (before the heading) not at all.
                if after { quotes[i] = try blockquoteTexts(el, .v26, tree) }
            } else if tree.hasAncestor(el, .blockquote) {
                continue
            } else if !after && !leadInIsChapter {
                continue
            } else {
                texts[i] = try blockText(el, tocLists, rowsRead, tree).map(tree.produceV26)
            }
        }
        let merge = try mergeDropCaps(elements, texts, tree) { j in
            j == headingIdx || quotes[j] != nil || (texts[j] != nil && elements[j].tagName() == "tr")
        }

        var preHeading: [String] = []
        var epigraph: [String] = []
        var main: [String] = []
        // Anchors recorded in MAIN-relative space (count of main paragraphs so far); offset by
        // epigraph.count below since the final list is epigraph + main. Images before the heading
        // open the chapter (final anchor 0, ahead of any epigraph).
        var imageRefs: [ImageRef] = []
        var leadingImageRefs: [ImageRef] = []
        for (i, el) in elements.enumerated() {
            let after = i > headingIdx
            if i == headingIdx || merge.skipImage[i] {
                continue
            } else if isImageTag(el) {
                if let src = try imageSrc(el) {
                    if after {
                        imageRefs.append(ImageRef(src: src, anchorParagraph: main.count, inLegacyLayout: true))
                    } else {
                        leadingImageRefs.append(ImageRef(src: src, anchorParagraph: 0))
                    }
                }
            } else if let quote = quotes[i] {
                epigraph.append(contentsOf: quote)
            } else if let t = texts[i] {
                let text = (merge.prefix[i] ?? "") + t
                if !after {
                    preHeading.append(text)
                } else if try el.tagName() == "p" && looksLikeEpigraph(el, tree) {
                    // Only a <p> is ever an epigraph, as before v26: verse set in divs (Gutenberg's
                    // div.poem > div.stanza, Dracula's "Denn die Todten reiten schnell") and every
                    // other new block type stays where it is in the chapter.
                    epigraph.append(text)
                } else {
                    main.append(text)
                }
            }
        }

        let pre = preHeading.isEmpty != legacy.preHeadingParagraphs.isEmpty ? legacy.preHeadingParagraphs : preHeading
        // A heading without text (an image in an <h1>) makes the chapter exist only through its
        // paragraphs — so whether it has any is v25's call too.
        let hasBody = !epigraph.isEmpty || !main.isEmpty
        let legacyHasBody = !legacy.epigraphParagraphs.isEmpty || !legacy.mainParagraphs.isEmpty
        if headingTitle == nil && hasBody != legacyHasBody {
            var result = legacy
            result.preHeadingParagraphs = pre
            return result
        }

        let epigraphCount = epigraph.count
        let finalImageRefs = leadingImageRefs + imageRefs.map { $0.withAnchor(epigraphCount + $0.anchorParagraph) }
        return Result(headingTitle: headingTitle, preHeadingParagraphs: pre, epigraphParagraphs: epigraph, mainParagraphs: main, imageRefs: finalImageRefs)
    }

    /// v25's rule for a file with a heading, verbatim, over the same element list (extra tags ignored).
    private static func legacyWithHeading(_ elements: [Element], _ headingTitle: String?, _ contentsTables: ElementSet, _ tree: Tree) throws -> Result {
        var preHeading: [String] = []
        var epigraph: [String] = []
        var main: [String] = []
        var imageRefs: [ImageRef] = []
        var leadingImageRefs: [ImageRef] = []
        var foundHeading = false
        for el in elements {
            try Task.checkCancellation()
            let tag = el.tagName()
            if tag == "h1" || tag == "h2" || tag == "h3" {
                foundHeading = true
            } else if tag == "tr" {
                if foundHeading && tree.closest(el, .blockquote) == nil, let row = try rowText(el, contentsTables, tree) { main.append(try tree.produce(row, .v25)) }
            } else if (tag == "img" || tag == "image") && foundHeading {
                if let src = try imageSrc(el) { imageRefs.append(ImageRef(src: src, anchorParagraph: main.count, inLegacyLayout: true)) }
            } else if tag == "img" || tag == "image" {
                if let src = try imageSrc(el) { leadingImageRefs.append(ImageRef(src: src, anchorParagraph: 0)) }
            } else if !foundHeading && tag == "p" && tree.closest(el, .blockquote) == nil {
                let text = try tree.produce(tree.text(el).kotlinTrim(), .v25)
                if !text.kotlinIsBlank { preHeading.append(text) }
            } else if tag == "blockquote" && foundHeading {
                epigraph.append(contentsOf: try blockquoteTexts(el, .v25, tree))
            } else if tag == "p" && foundHeading && tree.closest(el, .blockquote) == nil {
                let text = try tree.produce(tree.text(el).kotlinTrim(), .v25)
                if !text.kotlinIsBlank {
                    if try looksLikeEpigraph(el, tree) { epigraph.append(text) } else { main.append(text) }
                }
            }
        }
        let epigraphCount = epigraph.count
        let finalImageRefs = leadingImageRefs + imageRefs.map { $0.withAnchor(epigraphCount + $0.anchorParagraph) }
        return Result(headingTitle: headingTitle, preHeadingParagraphs: preHeading, epigraphParagraphs: epigraph, mainParagraphs: main, imageRefs: finalImageRefs)
    }

    /// A blockquote's paragraphs (or its whole text when it has none), as read since before v26.
    /// (`el.select("p")`: a blockquote is not a `p`, so its `p` descendants, in document order.)
    /// Nested blockquotes re-read everything below them (quadratic, as on Android): each paragraph
    /// is counted against the output budget (`rules`' list) and every walk against the work
    /// budget as it is read, so the first budget reached stops them — the work budget where the
    /// levels hold no text.
    private static func blockquoteTexts(_ el: Element, _ rules: Tree.Rules, _ tree: Tree) throws -> [String] {
        var paragraphs: [String] = []
        if tree.hasDescendant(el, .paragraph) {
            for p in try tree.descendants(el, where: { $0.tagName() == "p" }) {
                try Task.checkCancellation()
                let text = try tree.produce(tree.text(p).kotlinTrim(), rules)
                if !text.kotlinIsBlank { paragraphs.append(text) }
            }
        }
        if !paragraphs.isEmpty { return paragraphs }
        return try [tree.produce(tree.text(el).kotlinTrim(), rules)].filter { !$0.kotlinIsBlank }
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
    private static func mergeDropCaps(_ elements: [Element], _ texts: [String?], _ tree: Tree, _ boundary: (Int) -> Bool) throws -> DropCaps {
        var prefix = [String?](repeating: nil, count: elements.count)
        var skip = [Bool](repeating: false, count: elements.count)
        // stop[i]: the first j >= i where the search below stops (a boundary, or a block that is
        // read), else elements.count. Computed once from the end, so a run of drop caps is not
        // scanned again for each of them; the same j as scanning forward from i.
        var stop = [Int](repeating: elements.count, count: elements.count + 1)
        for j in stride(from: elements.count - 1, through: 0, by: -1) {
            stop[j] = boundary(j) || texts[j] != nil ? j : stop[j + 1]
        }
        for (i, el) in elements.enumerated() {
            try Task.checkCancellation()
            if try !isImageTag(el) || !isStandaloneGlyphContainer(el, tree) || !looksLikeGlyph(el) { continue }
            if tree.hasAncestor(el, .readWhole) { continue }
            let j = stop[i + 1]
            if j >= elements.count || boundary(j) { continue }
            let nextText = texts[j]!.kotlinTrimStart()
            if nextText.isEmpty || !nextText.kotlinFirstCharIsLetter { continue }
            let sep = startsWithRawWhitespace(elements[j]) ? " " : ""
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
        case "div", "section": try isLeafTextBlock(el, tree) ? tree.text(el).kotlinTrim() : nil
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
