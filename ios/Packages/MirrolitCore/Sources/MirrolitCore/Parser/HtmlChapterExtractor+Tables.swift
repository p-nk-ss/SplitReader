import Foundation
import SwiftSoup

// Tables: `readsTables` … `TABLE_DOMINANCE` of HtmlChapterExtractor.kt, in its order.
extension HtmlChapterExtractor {

    /// Whether this document's text lives in tables: a play set as speaker | line rows (Gutenberg's
    /// Czech R.U.R.), verse as line | number rows (the Greek Iliad). Their rows become paragraphs only
    /// then — paragraph indices are saved (positions, bookmarks), so a table in an ordinary book
    /// must add nothing; a book whose text is in tables showed (next to) nothing before, so its saved
    /// positions have nothing to lose.
    static func readsTables(_ body: Element, _ contentsTables: ElementSet, _ tree: Tree) throws -> Bool {
        // Leaf cells only (select includes the element itself, hence count == 1): a cell holding
        // paragraphs or a nested table is counted through those. (A cell is neither a p nor below
        // itself: both selects are "no such strict descendant", `Tree.hasDescendant`.)
        let inTables = try body.select("td, th").array()
            .filter { !tree.hasDescendant($0, .paragraph) && !tree.hasDescendant($0, .cell) }
            .filter { try tree.closest($0, .blockquote) == nil && !isLinkCell($0, tree) }
            .filter { cell in tree.closest(cell, .table).map { !contentsTables.contains(ObjectIdentifier($0)) } ?? true }
            .reduce(0) { try $0 + tree.text($1).utf16Length }
        if inTables == 0 { return false }
        let inParagraphs = try body.select("p").array().reduce(0) { try $0 + tree.text($1).utf16Length }
        // Clearly more: a table that merely outweighs the prose (an appendix, a chronology) would
        // put its rows between paragraphs that already read, and shift every saved position after.
        return inTables > TABLE_DOMINANCE * inParagraphs
    }

    /// A table row as one paragraph: its cells joined by " — " (speaker — line), with empty cells and
    /// line numbers dropped. Nil for a row of nothing but punctuation (a stanza break), a row holding
    /// paragraphs of its own (they are read as paragraphs), or one holding a nested table.
    static func rowText(_ tr: Element, _ contentsTables: ElementSet, _ tree: Tree) throws -> String? {
        // `tr.select("p, table").first()`: a row is neither, so a p or table below it.
        if tree.hasDescendant(tr, .paragraphOrTable) { return nil }
        // A table of contents or list of plates is never text to read, including its link-less
        // header row ("PAGE", "To face page") — see isContentsTable/findContentsTables.
        if let table = tree.closest(tr, .table), contentsTables.contains(ObjectIdentifier(table)) { return nil }
        let cellEls = tr.children().array().filter { $0.tagName() == "td" || $0.tagName() == "th" }
        // A header row ("Year | Event"), or a contents row of links, is not text to read.
        if cellEls.isEmpty || cellEls.allSatisfy({ $0.tagName() == "th" }) || tree.closest(tr, .thead) != nil { return nil }
        if try cellEls.allSatisfy({ try tree.textIsBlank($0) || isLinkCell($0, tree) }) { return nil }
        var cells = try cellEls.map { try tree.text($0).kotlinTrim() }.filter { !$0.isEmpty }
        // A number in the last column is a line or page number; elsewhere (a year) it is content.
        if cells.count > 1 && cells[cells.count - 1].kotlinAllCharsAreDigits { cells.removeLast() }
        let text = cells.joined(separator: " — ")
        return text.kotlinAnyCharIsLetterOrDigit ? text : nil
    }

    /// A cell that is nothing but a link: a table-of-contents or plate-list row.
    static func isLinkCell(_ cell: Element, _ tree: Tree) throws -> Bool {
        // No link: the sum is 0, never >= a non-empty text's length (its text is not read).
        if !tree.hasDescendant(cell, .anchor) { return false }
        let text = try tree.text(cell).kotlinTrim()
        return try !text.isEmpty && links(cell, hrefOnly: false, tree).reduce(0) { try $0 + tree.text($1).kotlinTrim().utf16Length } >= text.utf16Length
    }

    /// `cell.select("a")` / `cell.select("a[href]")`: a cell is not an `a`, so the `a` elements
    /// below it in document order (without the tag index SwiftSoup keeps on a `select` root).
    private static func links(_ cell: Element, hrefOnly: Bool, _ tree: Tree) throws -> [Element] {
        try tree.descendants(cell) { $0.tagName() == "a" && (!hrefOnly || $0.hasAttr("href")) }
    }

    /// A cell that is (almost) nothing but a hyperlink to elsewhere — like `isLinkCell`, but counting
    /// only `<a href>` elements, never a link-less `<a id>`/`<a name>` anchor. A verse or play table
    /// that marks every line with such an anchor (for cross-references, not navigation) must not look
    /// like a contents list just because every row "has an `<a>`". Used only by `isContentsTable`;
    /// `isLinkCell` itself, and the pre-v25 rules in `rowText`/`readsTables` that use it, are
    /// unchanged.
    static func isLinkTargetCell(_ cell: Element, _ tree: Tree) throws -> Bool {
        if !tree.hasDescendant(cell, .link) { return false } // as in isLinkCell
        let text = try tree.text(cell).kotlinTrim()
        return try !text.isEmpty && links(cell, hrefOnly: true, tree).reduce(0) { try $0 + tree.text($1).kotlinTrim().utf16Length } >= text.utf16Length
    }

    /// Every table in the document that is a table of contents or a list of plates (see
    /// `isContentsTable`), decided ONCE per document — not per row or per cell: calling
    /// `isContentsTable` (an O(rows) scan) from `rowText` or `readsTables` made parsing quadratic in
    /// the row count (the Greek Iliad's 13,989 rows took ~11 minutes on Android). Membership is by
    /// identity, as Kotlin's identity set.
    static func findContentsTables(_ body: Element, _ tree: Tree) throws -> ElementSet {
        var result = ElementSet()
        for table in try body.select("table").array() {
            try Task.checkCancellation()
            if try isContentsTable(table, tree) { result.insert(ObjectIdentifier(table)) }
        }
        return result
    }

    /// A table of contents or a list of plates: nearly every row is a link to a page, so none of it
    /// is prose — not even its one link-less header row ("PAGE", "To face page" in Gutenberg's
    /// illustrated "Alice", ebook 28885). Judged on this table's OWN rows only (`tr.closest("table")`
    /// must be this table): a contents table nested inside an outer layout table — Alice's case — is
    /// judged on its own rows, and an outer table wrapping it is unaffected (its own single row holds
    /// a nested table, which `rowText` already never reads).
    ///
    /// Requires at least 2 rows with any text, and at least 80% of them to contain a real link cell
    /// (`isLinkTargetCell` — `a[href]` only, so a line/page *anchor* without `href` never counts).
    /// 80% tolerates exactly one link-less header row as long as 4 or more linked rows follow it.
    /// Called once per table by `findContentsTables`, never from inside a per-row/per-cell loop.
    static func isContentsTable(_ table: Element, _ tree: Tree) throws -> Bool {
        let ownRows = ownRows(table)
        // textRows is a subset of ownRows: with fewer than 2 rows no row's text needs reading.
        if ownRows.count < 2 { return false }
        let textRows = try ownRows.filter { try !tree.textIsBlank($0) }
        if textRows.count < 2 { return false }
        let linkRows = try textRows.filter { row in
            try row.children().array().contains { try ($0.tagName() == "td" || $0.tagName() == "th") && isLinkTargetCell($0, tree) }
        }.count
        return Double(linkRows) / Double(textRows.count) >= 0.8
    }

    /// `table.select("tr").filter { it.closest("table") === table }`: the rows below `table` in
    /// document order that no nested table holds — found without descending into nested tables, so
    /// every element is visited by one table only (and no tag index is kept on each table).
    private static func ownRows(_ table: Element) -> [Element] {
        var rows: [Element] = []
        var stack: [Element] = table.children().array().reversed()
        while let e = stack.popLast() {
            let tag = e.tagName()
            if tag == "table" { continue }
            if tag == "tr" { rows.append(e) }
            stack.append(contentsOf: e.children().array().reversed())
        }
        return rows
    }

    /// How many times the prose a table's text must be before its rows are read (see readsTables).
    static let TABLE_DOMINANCE = 4
}
