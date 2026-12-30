import Foundation
import SwiftSoup

// Lists: `findTocLists` … `liText` of HtmlChapterExtractor.kt, in its order.
extension HtmlChapterExtractor {

    /// Every `<ul>`/`<ol>` in the document that is a table of contents or a list of plates — the same
    /// spirit as `findContentsTables`, decided ONCE per list (not per item, to stay linear). A nested
    /// sub-list (a hierarchical contents page) is judged independently on its OWN `<li>` children, so
    /// a list of real prose items that merely contains one link-heavy nested list inside one item is
    /// unaffected — only that nested list's own items are skipped.
    static func findTocLists(_ body: Element, _ tree: Tree) throws -> ElementSet {
        var result = ElementSet()
        for list in try body.select("ul, ol").array() {
            try Task.checkCancellation()
            if try isTocList(list, tree) { result.insert(ObjectIdentifier(list)) }
        }
        return result
    }

    /// A list where (nearly) every item is a link to elsewhere: a table of contents or list of plates
    /// (Don Quixote's `<ol class="toc">`), judged on this list's OWN `<li>` children only — a nested
    /// sub-list's items don't count toward (or against) its parent's score, and are stripped out of
    /// each item's own text first (see `itemOwnText`). Same 80%/≥2-items threshold as
    /// `isContentsTable`, for consistency.
    static func isTocList(_ list: Element, _ tree: Tree) throws -> Bool {
        let items = list.children().array().filter { $0.tagName() == "li" }
        // textCount <= items.count: fewer than 2 items can never reach the 2 needed below, so no
        // item is read (a chain of one-item nested lists is otherwise read once per level).
        if items.count < 2 { return false }
        var textCount = 0
        var linkCount = 0
        for li in items {
            let clone = try liOwnClone(li, tree)
            let cloneNamespaces = JsoupNamespaces(clone)
            var visited = 0
            let text = JsoupCompat.text(clone, cloneNamespaces, visited: &visited).kotlinTrim()
            try tree.charge(visited)
            if text.isEmpty { continue }
            textCount += 1
            visited = 0
            let links = JsoupCompat.descendants(clone, visited: &visited) { $0.tagName() == "a" && $0.hasAttr("href") }
            let linkUnits = links.reduce(0) { $0 + JsoupCompat.text($1, cloneNamespaces, visited: &visited).kotlinTrim().utf16Length }
            try tree.charge(visited)
            if linkUnits >= text.utf16Length { linkCount += 1 }
        }
        if textCount < 2 { return false }
        return Double(linkCount) / Double(textCount) >= 0.8
    }

    /// A list/definition item with any nested `<ul>`/`<ol>`/`<dl>` removed — its own text/links,
    /// excluding any nested list's (whose items are read by themselves, see `blockText`). Like
    /// Jsoup's `clone()`, the copy has no parent.
    ///
    /// Built without ever copying a nested list (Kotlin copies the whole item, then removes them;
    /// for nested lists that made every level copy every level below it): each node is copied
    /// alone, bottom-up with an explicit stack, and a `ul`/`ol`/`dl` below the item is skipped with
    /// everything inside it. The same tree as `copy()` + `select("ul, ol, dl").remove()`: the
    /// select matches every such element below the item (the item itself is an li, dd or dt), and
    /// removing one removes the ones inside it. The nodes copied are charged to the work budget. Of the
    /// attributes the copy has only that a link has an `href`, which is all that is asked about it:
    /// copying them would keep an object for each in the item's own tree (`MarkupBudget`).
    static func liOwnClone(_ li: Element, _ tree: Tree) throws -> Element {
        // Post-order: a node's copy is made once its children's are, so each append is into an
        // element that has no parent yet (SwiftSoup walks up to the root on every append).
        var copies: [[Node]] = [[]]   // per open element: the copies of its children so far
        var stack: [(node: Node, entered: Bool)] = [(li, false)]
        var copied = 0
        while let (node, entered) = stack.popLast() {
            if !entered { copied += 1 }
            guard let el = node as? Element else {
                copies[copies.count - 1].append(node.copy() as! Node)   // a leaf: text, data, comment
                continue
            }
            if !entered {
                if el !== li && Self.NESTED_LISTS.contains(el.tagName()) { continue }
                stack.append((el, true))
                copies.append([])
                for child in el.getChildNodes().reversed() { stack.append((child, false)) }
            } else {
                let children = copies.removeLast()
                let copy = Element(el.tag(), el.getBaseUri())
                if el.tagName() == "a", el.hasAttr("href") { try copy.attr("href", "") }
                for child in children { try copy.appendChild(child) }
                copies[copies.count - 1].append(copy)
            }
        }
        try tree.charge(copied)
        return copies[0][0] as! Element
    }

    /// `LIST_TAGS`.
    static let NESTED_LISTS: Set<String> = ["ul", "ol", "dl"]

    /// A `<li>`/`<dd>`/`<dt>`'s own text, excluding any nested list — the nested list's own items are
    /// read separately (see `blockText`), never through their parent item too. Block children (a
    /// `<p>` in a `<dd>`) are part of this text and are not read again.
    static func itemOwnText(_ item: Element, _ tree: Tree) throws -> String {
        // The copy has no parent: its namespace is its own (O(1)), the rest follows on the way down.
        var visited = 0
        let text = JsoupCompat.text(try liOwnClone(item, tree), nil, visited: &visited).kotlinTrim()
        try tree.charge(visited)
        return text
    }

    /// `li`'s own readable text, or nil if it belongs to a table-of-contents/plate-list `tocLists`.
    static func liText(_ li: Element, _ tocLists: ElementSet, _ tree: Tree) throws -> String? {
        guard let list = tree.closest(li, [.ul, .ol]) else { return nil }
        if tocLists.contains(ObjectIdentifier(list)) { return nil }
        let text = try itemOwnText(li, tree)
        return text.kotlinIsBlank ? nil : text
    }
}
