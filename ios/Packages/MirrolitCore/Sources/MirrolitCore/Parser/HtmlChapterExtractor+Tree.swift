import Foundation
import SwiftSoup

// Swift only (no Kotlin counterpart): what the extractor's rules ask of the tree, answered from
// facts computed once per document, so no rule costs more than O(1) per element on top of the
// text it reads, whatever the book's nesting depth (final review C1, C2, I1).
extension HtmlChapterExtractor {

    /// One parsed document as the extractor reads it. Built once per `parse`, after the
    /// boilerplate is removed, from one iterative top-down pass (each element's depth and nearest
    /// ancestor of every tag the rules look up, whether an ancestor below `body` carries an
    /// epigraph class) and one bottom-up pass (which tags occur below each element). Never shared,
    /// never static; it lives as long as that one `parse` call.
    ///
    /// The answers are exactly those of the walks they replace — Jsoup's `closest`, `parents()`,
    /// `select(…).isEmpty()` on that element. Every element of the document is held in `elements`,
    /// so none can be freed and its address reused while the tree lives, and a lookup checks
    /// identity; an element the tree does not know (a copy made later) is answered by the walk.
    ///
    /// It also keeps the extractor's two budgets: the output budget (ruling R24), the UTF-16 units
    /// and the count of the paragraphs produced for this document (`produce`), and the work budget,
    /// the nodes the per-element helpers visit, copy or move under (`charge`).
    final class Tree {
        let namespaces: JsoupNamespaces

        private var elements: [Element] = []
        private var index: [ObjectIdentifier: Int32] = [:]
        private var parentIndex: [Int32] = []
        private var depth: [Int32] = []
        /// `nearest[i * Tags.NAMES.count + t]`: index of element i's nearest strict ancestor named
        /// `Tags.NAMES[t]`, or -1.
        private var nearest: [Int32] = []
        /// Per element, filled on demand: 1 when an ancestor below the first body/html has an
        /// epigraph class, 0 when none has, -1 not known yet.
        private var epigraphAbove: [Int8] = []
        /// Bits of `Below`: the tags among element i's strict descendants.
        private var below: [UInt16] = []
        /// Bits of `Ink`: the characters of element i's text.
        private var ink: [UInt8] = []
        /// What Jsoup's `text()` knows of element i.
        private var lists: [Bool] = []
        private var infos: [JsoupCompat.ElementInfo] = []

        /// The tags whose nearest ancestor the rules look up.
        struct Tags: OptionSet {
            let rawValue: UInt16
            static let NAMES = ["p", "li", "blockquote", "pre", "ul", "ol", "table", "tr", "thead", "dd", "dt"]
            static let p = Tags(rawValue: 1 << 0), li = Tags(rawValue: 1 << 1), blockquote = Tags(rawValue: 1 << 2)
            static let pre = Tags(rawValue: 1 << 3), ul = Tags(rawValue: 1 << 4), ol = Tags(rawValue: 1 << 5)
            static let table = Tags(rawValue: 1 << 6), tr = Tags(rawValue: 1 << 7), thead = Tags(rawValue: 1 << 8)
            static let dd = Tags(rawValue: 1 << 9), dt = Tags(rawValue: 1 << 10)
            /// `ITEM_TAGS`.
            static let items: Tags = [.li, .dd, .dt]
            /// `READ_WHOLE_TAGS`.
            static let readWhole: Tags = [.li, .dd, .dt, .pre, .blockquote]
            private static let SLOT: [String: Int] = Dictionary(uniqueKeysWithValues: NAMES.enumerated().map { ($1, $0) })

            /// The slot of a tracked tag name, or nil.
            static func slot(_ name: String) -> Int? { SLOT[name] }

            func contains(name: String) -> Bool { Tags.slot(name).map { contains(Tags(rawValue: 1 << $0)) } ?? false }

            var slots: [Int] { (0..<Tags.NAMES.count).filter { contains(Tags(rawValue: 1 << $0)) } }
        }

        /// Groups of tags the rules ask "is any of these below this element" about.
        struct Below: OptionSet {
            let rawValue: UInt16
            /// `BLOCK_DESCENDANT_SELECTOR`.
            static let block = Below(rawValue: 1)
            static let image = Below(rawValue: 2)
            static let paragraph = Below(rawValue: 4)
            static let paragraphOrTable = Below(rawValue: 8)
            static let cell = Below(rawValue: 16)
            /// `a` (`select("a")`).
            static let anchor = Below(rawValue: 32)
            /// `a[href]`.
            static let link = Below(rawValue: 64)
            /// A `p` whose text is not blank.
            static let paragraphWithText = Below(rawValue: 128)
            /// A `ul`, `ol` or `dl` whose text is not blank.
            static let listWithText = Below(rawValue: 256)
        }

        /// What decides whether a text is blank without reading it again at every level.
        private struct Ink: OptionSet {
            let rawValue: UInt8
            /// A char `text()` keeps and that is neither trimmed nor blank: the text is not blank.
            static let ink = Ink(rawValue: 1)
            /// A control character: blank at the ends of a text, not inside it.
            static let control = Ink(rawValue: 2)
        }

        private static let BLOCK_TAGS = Set(BLOCK_DESCENDANT_SELECTOR.components(separatedBy: ", "))

        private static func bits(of el: Element) -> Below {
            let tag = el.tagName()
            var b: Below = []
            if BLOCK_TAGS.contains(tag) { b.insert(.block) }
            if tag == "img" || tag == "image" { b.insert(.image) }
            if tag == "p" { b.formUnion([.paragraph, .paragraphOrTable]) }
            if tag == "table" { b.insert(.paragraphOrTable) }
            if tag == "td" || tag == "th" { b.insert(.cell) }
            if tag == "a" {
                b.insert(.anchor)
                if el.hasAttr("href") { b.insert(.link) }
            }
            return b
        }

        /// Which rules produced a paragraph: v25's (`legacyHeadingless`, `legacyLeadIn`, `legacyFlow`) or
        /// v26's. Both read the same text; each list is counted against the output budget alone.
        enum Rules: Int { case v25 = 0, v26 = 1 }

        private let maxUnits: Int64
        private let maxParagraphs: Int64
        private var producedUnits: [Int64] = [0, 0]
        private var producedParagraphs: [Int64] = [0, 0]

        /// The nodes of the document (elements, text and other nodes; the document itself too).
        private(set) var nodeCount = 1
        private var maxWork: Int64 = 0
        private var work: Int64 = 0

        init(_ doc: Document, _ namespaces: JsoupNamespaces, inputUnits: Int) throws {
            self.namespaces = namespaces
            maxUnits = Int64(OUTPUT_UNITS_PER_INPUT_UNIT) * Int64(inputUnits) + Int64(OUTPUT_UNITS_SLACK)
            maxParagraphs = Int64(inputUnits) + Int64(OUTPUT_PARAGRAPHS_SLACK)
            let width = Tags.NAMES.count
            // Pre-order: a parent's index is smaller than its children's.
            var stack: [(element: Element, parent: Int32)] = [(doc, -1)]
            while let (el, parent) = stack.popLast() {
                let i = Int32(elements.count)
                elements.append(el)
                index[ObjectIdentifier(el)] = i
                parentIndex.append(parent)
                lists.append(NESTED_LISTS.contains(el.tagName()))
                if parent < 0 {
                    infos.append(JsoupCompat.ElementInfo(el.tagName(), namespace: .html, parentPreserveDistance: nil))
                    depth.append(0)
                    nearest.append(contentsOf: repeatElement(-1, count: width))
                } else {
                    let p = Int(parent)
                    infos.append(JsoupCompat.ElementInfo(el.tagName(), parent: infos[p]))
                    depth.append(depth[p] + 1)
                    // One element at a time: appending a slice of `nearest` to itself copies it all.
                    for k in 0..<width { nearest.append(nearest[p * width + k]) }
                    if let slot = Tags.slot(elements[p].tagName()) { nearest[Int(i) * width + slot] = parent }
                }
                let children = el.getChildNodes()
                nodeCount += children.count
                for case let child as Element in children.reversed() { stack.append((child, i)) }
            }
            maxWork = Int64(WORK_PER_NODE) * Int64(nodeCount) + Int64(WORK_SLACK)
            epigraphAbove = [Int8](repeating: -1, count: elements.count)
            try refreshBelow()
        }

        /// Recomputes `below` and `ink` from the tree as it is now (the glyph rule replaces images with
        /// text): an element no longer attached to its parent passes nothing up.
        func refreshBelow() throws {
            below = [UInt16](repeating: 0, count: elements.count)
            ink = [UInt8](repeating: 0, count: elements.count)
            for i in stride(from: elements.count - 1, to: 0, by: -1) {
                let el = elements[i]
                // Its own text nodes; what is below it has been added already.
                for case let text as TextNode in el.getChildNodes() where ink[i] & Ink.ink.rawValue == 0 {
                    ink[i] |= Self.ink(of: text.getWholeText(), preserve: infos[i].preserveDistance <= 5).rawValue
                }
                let p = Int(parentIndex[i])
                guard p >= 0, el.parent() === elements[p] else { continue }
                var bits = Self.bits(of: el)
                let tag = el.tagName()
                if tag == "p" || NESTED_LISTS.contains(tag), try !textIsBlank(el) {
                    bits.insert(tag == "p" ? .paragraphWithText : .listWithText)
                }
                below[p] |= below[i] | bits.rawValue
                ink[p] |= ink[i]
            }
        }

        private static func ink(of text: String, preserve: Bool) -> Ink {
            var found: Ink = []
            for c in text.unicodeScalars {
                if c.value <= 0x20 {
                    if !c.isKotlinWhitespace { found.insert(.control) }
                } else if !c.isKotlinWhitespace && (preserve || !JsoupCompat.isLeftOutOfText(c)) {
                    return .ink
                }
            }
            return found
        }

        private func slot(_ el: Element) -> Int? {
            guard let i = index[ObjectIdentifier(el)], elements[Int(i)] === el else { return nil }
            return Int(i)
        }

        // ── Text ──

        /// `JsoupCompat.text`, charged to the work budget.
        func text(_ el: Element) throws -> String {
            var visited = 0
            let text = JsoupCompat.text(el, namespaces, visited: &visited)
            try charge(visited)
            return text
        }

        func ownText(_ el: Element) -> String { JsoupCompat.ownText(el, namespaces) }

        /// `text(el).kotlinIsBlank`, from the characters noted per element; only a text of nothing but
        /// blanks and control characters has to be read (`JsoupCompat.textIsBlank`, charged to the work budget).
        func textIsBlank(_ el: Element) throws -> Bool {
            if let i = slot(el) {
                let known = Ink(rawValue: ink[i])
                if known.contains(.ink) { return false }
                if !known.contains(.control) { return true }
            }
            var visited = 0
            let blank = JsoupCompat.textIsBlank(el, namespaces, visited: &visited)
            try charge(visited)
            return blank
        }

        /// `JsoupCompat.descendants`, charged to the work budget.
        func descendants(_ el: Element, where matches: (Element) -> Bool) throws -> [Element] {
            var visited = 0
            let found = JsoupCompat.descendants(el, visited: &visited, where: matches)
            try charge(visited)
            return found
        }

        /// What Jsoup's `text()` knows of `el`.
        func info(_ el: Element) -> JsoupCompat.ElementInfo {
            if let i = slot(el) { return infos[i] }
            let parent = el.parent().map(info)
            return parent.map { JsoupCompat.ElementInfo(el.tagName(), parent: $0) }
                ?? JsoupCompat.ElementInfo(el.tagName(), namespace: .html, parentPreserveDistance: nil)
        }

        // ── Places ──

        /// How many elements there are. Each has a place: its number in document order.
        var count: Int { elements.count }

        /// `el`'s place; every element of the document has one.
        func place(of el: Element) -> Int? { slot(el) }

        func element(at place: Int) -> Element { elements[place] }

        /// The place of the parent of the element at `place`; -1 for the document.
        func parentPlace(_ place: Int) -> Int { Int(parentIndex[place]) }

        /// Whether the element at `place` is a `ul`, `ol` or `dl`.
        func isList(at place: Int) -> Bool { lists[place] }

        // ── Ancestors ──

        /// Jsoup `el.closest(tags)`: `el` itself or its nearest ancestor named one of `tags`.
        func closest(_ el: Element, _ tags: Tags) -> Element? {
            if tags.contains(name: el.tagName()) { return el }
            return nearestAncestor(el, tags)
        }

        /// The nearest strict ancestor named one of `tags`.
        func nearestAncestor(_ el: Element, _ tags: Tags) -> Element? {
            guard let i = slot(el) else { return walkUp(el, tags) }
            var best: Int32 = -1
            var bits = tags.rawValue
            var s = 0
            while bits != 0 {
                if bits & 1 != 0 {
                    let a = nearest[i * Tags.NAMES.count + s]
                    if a >= 0 && (best < 0 || depth[Int(a)] > depth[Int(best)]) { best = a }
                }
                bits >>= 1
                s += 1
            }
            return best < 0 ? nil : elements[Int(best)]
        }

        func hasAncestor(_ el: Element, _ tags: Tags) -> Bool { nearestAncestor(el, tags) != nil }

        /// How many ancestors `el` has (SwiftSoup's mutators walk them all).
        func depth(of el: Element) -> Int {
            if let i = slot(el) { return Int(depth[i]) }
            var n = 0
            var p = el.parent()
            while let e = p { n += 1; p = e.parent() }
            return n
        }

        private func walkUp(_ el: Element, _ tags: Tags) -> Element? {
            var p = el.parent()
            while let e = p {
                if tags.contains(name: e.tagName()) { return e }
                p = e.parent()
            }
            return nil
        }

        /// The ancestor part of `looksLikeEpigraph`: walking `parents()` (closest first, without
        /// the document root), an ancestor before the first body/html has an epigraph class.
        /// Answered from the nearest ancestor already known, then remembered for every element on
        /// the way (each element's class is read at most once per document).
        func hasEpigraphAncestor(_ el: Element) -> Bool {
            guard let start = slot(el) else {
                for parent in JsoupCompat.ancestors(el) {
                    if ["body", "html"].contains(parent.tagName()) { break }
                    if hasEpigraphClass(parent) { return true }
                }
                return false
            }
            // epigraphAbove[i] for i on the path, from el up to the first one known or decided.
            var path: [Int] = []
            var i = start
            var answer: Int8 = 0
            while true {
                if epigraphAbove[i] >= 0 { answer = epigraphAbove[i]; break }
                path.append(i)
                let p = Int(parentIndex[i])
                // No parent, or the parent is the document root: parents() ends there.
                guard p >= 0, parentIndex[p] >= 0 else { answer = 0; break }
                let tag = elements[p].tagName()
                if tag == "body" || tag == "html" { answer = 0; break }
                if hasEpigraphClass(elements[p]) { answer = 1; break }
                i = p
            }
            for j in path { epigraphAbove[j] = answer }
            return answer == 1
        }

        // ── Descendants ──

        /// Whether a strict descendant of `el` is named one of the tags of `kinds` (`select` on
        /// `el`, minus `el` itself).
        func hasDescendant(_ el: Element, _ kinds: Below) -> Bool {
            if let i = slot(el) { return !Below(rawValue: below[i]).isDisjoint(with: kinds) }
            // (A copy: never asked for the bits that take a text to be read.)
            return JsoupCompat.firstDescendant(el) { Self.bits(of: $0).intersection(kinds).isEmpty == false } != nil
        }

        // ── Output budget (R24) ──

        /// Counts one paragraph produced by `rules` against the document's output budget and
        /// returns it. v25's and v26's lists are each held to the budget (the larger of their
        /// totals counts, not their sum: both read the same text). Over budget:
        /// `BookTooLargeException`, before anything more is produced.
        func produce(_ paragraph: String, _ rules: Rules) throws -> String {
            producedUnits[rules.rawValue] += Int64(paragraph.utf16Length)
            producedParagraphs[rules.rawValue] += 1
            if producedUnits[rules.rawValue] > maxUnits || producedParagraphs[rules.rawValue] > maxParagraphs {
                throw BookTooLargeException(message: "Book is too large to open safely.")
            }
            return paragraph
        }

        /// `produce` by v25's rules, for `map`.
        func produceV25(_ paragraph: String) throws -> String { try produce(paragraph, .v25) }

        /// `produce` by v26's rules, for `map`.
        func produceV26(_ paragraph: String) throws -> String { try produce(paragraph, .v26) }

        // ── Work budget ──

        /// Counts `nodes` visited, copied or walked over against the document's work budget.
        /// Over budget: `BookTooLargeException`.
        func charge(_ nodes: Int) throws {
            work += Int64(nodes)
            if work > maxWork { throw BookTooLargeException(message: "Book is too large to open safely.") }
        }
    }

    /// Ruling R24: the paragraphs produced for one document may hold at most
    /// `64 × (input UTF-16 units) + 1,048,576` UTF-16 units. A real chapter never produces more
    /// text than its source except by small duplication (v25's rule and v26's are both computed,
    /// and each list is held to the budget alone, Plan 1B Task 1): over the golden's and the
    /// corpus's 163 HTML documents the most was 1.98 × the input's units and 0.087 paragraphs
    /// per input unit. 64, not 32 (ruling R4): 150 nested `<blockquote>`s around 300-unit
    /// paragraphs (48 KB, 3.4 M units per list), a file Android opens, open here too.
    static let OUTPUT_UNITS_PER_INPUT_UNIT = 64
    static let OUTPUT_UNITS_SLACK = 1_048_576
    /// And at most `(input UTF-16 units) + 65,536` paragraphs: every paragraph comes from a
    /// source element of at least three units (`<p>`), so a real chapter stays far below; without
    /// it, nested blockquotes of one-letter paragraphs fit the unit budget with millions of them.
    static let OUTPUT_PARAGRAPHS_SLACK = 65_536

    /// The work budget (Swift only; Android has none): per document, the per-element helpers may
    /// visit, copy or move under at most `WORK_PER_NODE × (nodes of the document) + WORK_SLACK`
    /// nodes — a block's text and blank check (`Tree.text`, `Tree.textIsBlank`), a list item's
    /// copy and its text (`liOwnClone`, `isTocList`, `itemOwnText`), a cell's walks
    /// (`isLinkCell`, `isLinkTargetCell`), a pre's text (`preText`), and
    /// the glyph rule's replacement (as many as the image has ancestors). Each is linear in what it
    /// reads, but a book decides how many levels read each node again: list items nested through
    /// tables, `p`s nested through `button`s, links in every nested row are
    /// quadratic and produce nothing for the output budget to count. Over the golden's and the
    /// corpus's 163 HTML documents the most was 1.99 units per node (0.99 in the golden).
    static let WORK_PER_NODE = 32
    static let WORK_SLACK = 100_000

    /// `hasEpigraphClass` of `looksLikeEpigraph`.
    static func hasEpigraphClass(_ e: Element) -> Bool {
        JsoupCompat.classNames(e).contains { c in EPIGRAPH_KEYWORDS.contains { k in c.kotlinLowercased().kotlinContains(k) } }
    }
}
