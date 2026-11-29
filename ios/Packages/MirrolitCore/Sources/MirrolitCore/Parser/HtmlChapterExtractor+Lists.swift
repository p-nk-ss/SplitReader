import Foundation
import SwiftSoup

// Lists: `findTocLists` … `liText` of HtmlChapterExtractor.kt, in its order.
extension HtmlChapterExtractor {

    /// Every `<ul>`/`<ol>` in the document that is a table of contents or a list of plates — the same
    /// spirit as `findContentsTables`, decided ONCE per list (not per item, to stay linear). A nested
    /// sub-list (a hierarchical contents page) is judged independently on its OWN `<li>` children, so
    /// a list of real prose items that merely contains one link-heavy nested list inside one item is
    /// unaffected — only that nested list's own items are skipped.
    static func findTocLists(_ body: Element) throws -> ElementSet {
        var result = ElementSet()
        for list in try body.select("ul, ol").array() {
            if try isTocList(list) { result.insert(ObjectIdentifier(list)) }
        }
        return result
    }

    /// A list where (nearly) every item is a link to elsewhere: a table of contents or list of plates
    /// (Don Quixote's `<ol class="toc">`), judged on this list's OWN `<li>` children only — a nested
    /// sub-list's items don't count toward (or against) its parent's score, and are stripped out of
    /// each item's own text first (see `itemOwnText`). Same 80%/≥2-items threshold as
    /// `isContentsTable`, for consistency.
    static func isTocList(_ list: Element) throws -> Bool {
        let items = list.children().array().filter { $0.tagName() == "li" }
        var textCount = 0
        var linkCount = 0
        for li in items {
            let clone = try liOwnClone(li)
            let text = JsoupCompat.text(clone).kotlinTrim()
            if text.isEmpty { continue }
            textCount += 1
            if try clone.select("a[href]").array().reduce(0, { $0 + JsoupCompat.text($1).kotlinTrim().utf16Length }) >= text.utf16Length { linkCount += 1 }
        }
        if textCount < 2 { return false }
        return Double(linkCount) / Double(textCount) >= 0.8
    }

    /// A list/definition item with any nested `<ul>`/`<ol>`/`<dl>` removed — its own text/links,
    /// excluding any nested list's (whose items are read by themselves, see `blockText`). Like
    /// Jsoup's `clone()`, the copy has no parent.
    static func liOwnClone(_ li: Element) throws -> Element {
        let clone = li.copy() as! Element
        try clone.select("ul, ol, dl").remove()
        return clone
    }

    /// A `<li>`/`<dd>`/`<dt>`'s own text, excluding any nested list — the nested list's own items are
    /// read separately (see `blockText`), never through their parent item too. Block children (a
    /// `<p>` in a `<dd>`) are part of this text and are not read again.
    static func itemOwnText(_ item: Element) throws -> String {
        JsoupCompat.text(try liOwnClone(item)).kotlinTrim()
    }

    /// `li`'s own readable text, or nil if it belongs to a table-of-contents/plate-list `tocLists`.
    static func liText(_ li: Element, _ tocLists: ElementSet) throws -> String? {
        guard let list = JsoupCompat.closest(li, ["ul", "ol"]) else { return nil }
        if tocLists.contains(ObjectIdentifier(list)) { return nil }
        let text = try itemOwnText(li)
        return text.kotlinIsBlank ? nil : text
    }
}
