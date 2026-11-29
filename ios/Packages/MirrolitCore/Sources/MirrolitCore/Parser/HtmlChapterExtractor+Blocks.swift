import Foundation
import SwiftSoup

// Blocks and images: `preText` … `looksLikeEpigraph` of HtmlChapterExtractor.kt, in its order.
extension HtmlChapterExtractor {

    /// A `<pre>` block's text, keeping its line breaks — Element.text() normalizes (collapses) all
    /// whitespace, which would turn Moby-Dick's epigraph quotes, Alice's shaped verse or War & Peace's
    /// ASCII diagram into one run-on line. `<br>` becomes a literal newline too. Only the wrapping blank
    /// line(s) immediately after `<pre>` and before `</pre>` are trimmed (common in source markup); any
    /// interior leading spaces (ASCII-art indentation) are kept exactly as written.
    static func preText(_ el: Element) -> String {
        var sb = ""
        func walk(_ n: Node) {
            if let text = n as? TextNode {
                sb += text.getWholeText()
            } else if let e = n as? Element {
                if e.tagName() == "br" { sb += "\n" } else { e.getChildNodes().forEach(walk) }
            }
        }
        el.getChildNodes().forEach(walk)
        return sb.kotlinTrim(["\n", "\r"])
    }

    /// Resolves the source of an <img> (src) or SVG <image> (any *href attribute), or nil if absent.
    static func imageSrc(_ el: Element) throws -> String? {
        var raw = try el.attr("src")
        if raw.kotlinIsBlank {
            raw = el.getAttributes()?.asList().first { $0.getKey().kotlinHasSuffixIgnoringCase("href") }?.getValue() ?? ""
        }
        let trimmed = raw.kotlinTrim()
        return trimmed.kotlinIsBlank ? nil : trimmed
    }

    static func isImageTag(_ el: Element) -> Bool { el.tagName() == "img" || el.tagName() == "image" }

    /// Whether `el`'s first real text, in document order, begins with whitespace in the SOURCE —
    /// unlike `Element.text()`, which normalizes (and here, entirely discards) leading whitespace, so
    /// a block-level element whose first child is a text node starting with spaces always reports
    /// none when asked via `.text()`. Used only to decide whether a merged drop cap needs a separating
    /// space before the next block's text (see `mergeDropCaps`): `getWholeText()` returns that node's
    /// content exactly as parsed, spaces and all.
    static func startsWithRawWhitespace(_ el: Element) -> Bool {
        func firstTextNode(_ node: Node) -> TextNode? {
            for child in node.getChildNodes() {
                if let text = child as? TextNode { return text }
                if let found = firstTextNode(child) { return found }
            }
            return nil
        }
        // The first Char's isWhitespace: every Kotlin whitespace Char is in the BMP, so the first
        // scalar answers the same.
        return firstTextNode(el)?.getWholeText().unicodeScalars.first?.isKotlinWhitespace ?? false
    }

    /// A small image that is a letter, not an illustration: a Gutenberg drop cap ("C"), identified by
    /// a short alt text or a drop-cap-ish class. Shared by the in-<p> glyph rule and
    /// `isStandaloneGlyphContainer` (a drop cap in its own container).
    static func looksLikeGlyph(_ img: Element) throws -> Bool {
        let alt = try img.attr("alt").kotlinTrim()
        return (1...3).contains(alt.utf16Length) ||
            JsoupCompat.classNames(img).contains { c in ["drop", "initial", "cap"].contains { c.kotlinLowercased().kotlinContains($0) } }
    }

    /// An image whose own container holds nothing else — no other text, no other element — and which
    /// is not inside a `<p>` (that case is the pre-existing in-<p> glyph rule, handled separately
    /// before candidates are even gathered). Alice's `<div class="figleft"><img alt="A"/></div>` is
    /// exactly this: the drop cap is the div's only child, with no sibling text.
    static func isStandaloneGlyphContainer(_ img: Element) throws -> Bool {
        if JsoupCompat.closest(img, ["p"]) != nil { return false }
        guard let container = img.parent() else { return false }
        return container.children().size() == 1 && JsoupCompat.text(container).kotlinTrim().kotlinIsBlank
    }

    /// Block-level tags that disqualify a div/section from being read as one stand-alone paragraph —
    /// its text is read through that descendant instead (see `isLeafTextBlock`), never twice.
    static let BLOCK_DESCENDANT_SELECTOR =
        "p, div, section, table, blockquote, ul, ol, h1, h2, h3, h4, h5, h6, figure, li, pre, dl, dd, dt"

    /// A div/section that is itself one paragraph of real prose: some Gutenberg editions set a
    /// chapter's text ("CHAPTER I", a subtitle, the body) in divs rather than `<p>` — in a heading-less
    /// file (Gutenberg's illustrated "Alice", ebook 28885) and, just the same, in a file that DOES have
    /// a heading (Alice's own chapters 12–13: div.unindent after a drop cap, div.poem). Leaf only:
    /// `select` includes the element itself when it matches the selector, so
    /// `el.select(BLOCK_DESCENDANT_SELECTOR).size() == 1` means "only itself matched". Inline markup
    /// (`<i>`, `<b>`, `<span>`) inside doesn't disqualify it, hence `.text()`, not `.ownText()`. Also
    /// never a div inside a `<p>`, `<li>`, `<blockquote>` or `<pre>` — each of those already reads its
    /// own text as a whole (a nested div would otherwise double it).
    ///
    /// Never a div holding an image, caption or not: reading a plate's caption as a paragraph would
    /// turn a plates-only spine file into a new chapter and renumber every chapter after it.
    static func isLeafTextBlock(_ el: Element) throws -> Bool {
        try JsoupCompat.closest(el, ["p"]) == nil &&
            JsoupCompat.closest(el, ["li"]) == nil &&
            JsoupCompat.closest(el, ["blockquote"]) == nil &&
            JsoupCompat.closest(el, ["pre"]) == nil &&
            el.select(BLOCK_DESCENDANT_SELECTOR).size() == 1 &&
            el.select("img, image").isEmpty() &&
            !JsoupCompat.text(el).kotlinTrim().kotlinIsBlank
    }

    static func looksLikeEpigraph(_ el: Element) throws -> Bool {
        func hasEpigraphClass(_ e: Element) -> Bool {
            JsoupCompat.classNames(e).contains { c in EPIGRAPH_KEYWORDS.contains { k in c.kotlinLowercased().kotlinContains(k) } }
        }

        if hasEpigraphClass(el) { return true }
        let style = try el.attr("style").kotlinLowercased()
        if style.kotlinContains("italic") { return true }
        // Check ancestor containers up to but not including body
        for parent in el.parents().array() {
            if ["body", "html"].contains(parent.tagName()) { break }
            if hasEpigraphClass(parent) { return true }
        }
        return false
    }
}
