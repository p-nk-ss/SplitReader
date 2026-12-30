import Foundation
import SwiftSoup

// Quotes: the `Quotes` class and `countRepeats` of HtmlChapterExtractor.kt.
extension HtmlChapterExtractor {

    /// The way from a place in the tree up to the nearest one, itself included, that holds something. Places
    /// passed over once are not asked again, so that all the ways of a deeply nested page are not quadratic.
    /// Blocks are asked about in document order: what is around one no longer changes.
    struct WayUp {
        private let tree: Tree
        private var nearest: [Int32]

        init(_ tree: Tree) {
            self.tree = tree
            nearest = (0..<Int32(tree.count)).map { $0 }
        }

        mutating func next(_ from: Int, _ holds: (Int) -> Bool) -> Int {
            var end = from
            while end >= 0 {
                let known = Int(nearest[end])
                if known != end { end = known } else if holds(end) { break } else { end = tree.parentPlace(end) }
            }
            var place = from
            while place >= 0 && place != end {
                let known = Int(nearest[place])
                nearest[place] = Int32(end)
                place = known != place ? known : tree.parentPlace(place)
            }
            return end
        }
    }

    /// The blockquotes of a file with a heading, each text read once. A blockquote is read by the blocks
    /// in it, those of the blockquotes inside it included, or whole when no paragraph in it has text; so
    /// a blockquote without paragraphs inside one that has some is still read, in its own place. What
    /// stands in a block of the chapter that is read with it (an item, a paragraph, a quote read whole)
    /// is read there. Blocks are asked about in document order: what is around one is decided before it.
    final class Quotes {
        private let headingIdx: Int
        private let headingPlace: Int
        private let aroundHeading: ElementSet
        private let tree: Tree
        /// By its place in the tree: the index of the block that is read as a paragraph with all the
        /// text in it, nested lists apart for an item; -1 for the others.
        private var read: [Int32]
        /// The ways up over what holds no answer: outside a list, and in one, where items hold none either.
        private var way: WayUp
        private var wayInList: WayUp

        init(_ headingIdx: Int, _ heading: Element, _ tree: Tree) {
            self.headingIdx = headingIdx
            headingPlace = tree.place(of: heading) ?? -1
            aroundHeading = Set(JsoupCompat.ancestors(heading).map(ObjectIdentifier.init))
            self.tree = tree
            read = [Int32](repeating: -1, count: tree.count)
            way = WayUp(tree)
            wayInList = WayUp(tree)
        }

        /// `el`, the `index`-th block, is read.
        func noteRead(_ el: Element, _ index: Int) {
            if let place = tree.place(of: el) { read[place] = Int32(index) }
        }

        /// The whole text of the `index`-th block, a blockquote; nil when it is read by its blocks or with another.
        func textOfQuote(_ quote: Element, _ index: Int) throws -> String? {
            if index < headingIdx && aroundHeading.contains(ObjectIdentifier(quote)) { return nil }
            if try tree.hasDescendant(quote, .paragraphWithText) || tree.textIsBlank(quote) { return nil }
            // In an item, one with a list was read once more, whole; before the heading none was, and the
            // items of its list are read by themselves.
            let leftOut = index > headingIdx && tree.hasDescendant(quote, .listWithText)
            if try readWith(quote, index, holdsList: leftOut) != nil { return nil }
            return try tree.text(quote).kotlinTrim()
        }

        /// The block around `el`, the `index`-th, whose text `el`'s is part of, by its index; on the same side of the heading.
        func readWith(_ el: Element, _ index: Int) throws -> Int? {
            try readWith(el, index, holdsList: tree.hasDescendant(el, .listWithText))
        }

        private func readWith(_ el: Element, _ index: Int, holdsList: Bool) throws -> Int? {
            guard let place = tree.place(of: el) else { return nil }
            return try around(tree.parentPlace(place), index, holdsList: holdsList) {
                // A number in its last cell (rowText), which only a quote ever showed.
                try el.tagName() == "blockquote" && self.tree.text(el).kotlinTrim().kotlinAllCharsAreDigits
            }
        }

        /// Whether a bare text in `block`, the `index`-th block, is read with one around it.
        func isRead(with block: Element, _ index: Int) -> Bool {
            around(tree.place(of: block) ?? -1, index, holdsList: false, isNumber: { false }) != nil
        }

        private func around(_ innermost: Int, _ index: Int, holdsList: Bool, isNumber: () throws -> Bool) rethrows -> Int? {
            // An item leaves out the lists in it (itemOwnText): one around the text, or one that is in it.
            var inList = holdsList
            var place = innermost
            while true {
                place = inList
                    ? wayInList.next(place) { read[$0] >= 0 && !ITEM_TAGS.contains(tree.element(at: $0).tagName()) }
                    : way.next(place) { read[$0] >= 0 || tree.isList(at: $0) }
                if place < 0 { return nil }
                let i = Int(read[place])
                if i >= 0 && (i > headingIdx || index < headingIdx) {
                    let tag = tree.element(at: place).tagName()
                    let leavesOut = ITEM_TAGS.contains(tag) ? inList : try tag == "tr" && isNumber()
                    if !leavesOut { return i }
                }
                if !inList && tree.isList(at: place) { inList = true }
                place = tree.parentPlace(place)
            }
        }

        /// Whether versionCode 32 read a quote of the chapter that is still read somewhere: a paragraph
        /// of a blockquote after the heading, or such a blockquote without one.
        func hasOld(_ blocks: [Block]) throws -> Bool {
            for i in blocks.indices where i > headingIdx {
                guard let el = blocks[i].el else { continue }
                let tag = el.tagName()
                if tag == "blockquote" {
                    if try tree.hasDescendant(el, .paragraphWithText) || tree.textIsBlank(el) { continue }
                } else {
                    guard tag == "p", let quote = tree.nearestAncestor(el, .blockquote), let place = tree.place(of: quote),
                          place > headingPlace, try !tree.textIsBlank(el) else { continue }
                }
                if try tree.place(of: el).map({ read[$0] >= 0 }) ?? false || readWith(el, blocks.count) != nil { return true }
            }
            return false
        }
    }

    /// Counts against `budget`, in one walk over the tree, what v25's rule read more than once on
    /// Android, where it still decides whether there is a chapter: it reads every blockquote after the
    /// heading, and in each all the paragraphs inside, so one at the n-th level is read n times (and a
    /// paragraph inside a paragraph with that one again). Nothing is read twice here (`legacyHasBody`), but
    /// the same books must be refused. The first reading is not counted: it is no more than any paragraph's.
    static func countRepeats(_ body: Element, _ headingEl: Element, _ budget: MarkupBudget) throws {
        /// An open blockquote or `<p>` in one: where its text starts, and the paragraphs with text before it.
        struct Open { let el: Element; let isParagraph: Bool; let charsBefore: Int64; let inkBefore: Int64; let paragraphsBefore: Int64 }
        var open: [Open] = []
        var quotes: Int64 = 0
        var paragraphs: Int64 = 0
        var afterHeading = false
        var chars: Int64 = 0 // read so far, blanks and all
        var ink: Int64 = 0 // neither blank nor one of the two characters text() leaves out
        var withText: Int64 = 0 // paragraphs closed so far that have text
        var items: Int64 = 0
        var repeated: Int64 = 0
        JsoupCompat.traverse(body, head: { node in
            if node === headingEl {
                afterHeading = true
            } else if !afterHeading {
                return
            } else if let text = (node as? TextNode)?.getWholeText() {
                if quotes == 0 { return }
                chars += Int64(text.utf16Length)
                for c in text.unicodeScalars where !c.isKotlinWhitespace && c.value != 0x200B && c.value != 0xAD { ink += 1 }
            } else if let el = node as? Element {
                let tag = el.tagName()
                guard tag == "blockquote" || (quotes > 0 && tag == "p") else { return }
                open.append(Open(el: el, isParagraph: tag == "p", charsBefore: chars, inkBefore: ink, paragraphsBefore: withText))
                if tag == "p" { paragraphs += 1 } else { quotes += 1 }
            }
        }, tail: { node in
            guard let top = open.last, top.el === node else { return }
            open.removeLast()
            if top.isParagraph { paragraphs -= 1 } else { quotes -= 1 }
            if ink == top.inkBefore { return }
            let times: Int64 = if top.isParagraph {
                quotes - (paragraphs == 0 ? 1 : 0)
            } else if withText > top.paragraphsBefore {
                0 // read through its paragraphs
            } else {
                quotes > 0 ? 1 : 0 // read whole, and maybe by the one around it
            }
            if top.isParagraph { withText += 1 }
            items += times
            let (more, overflow) = times.multipliedReportingOverflow(by: chars - top.charsBefore)
            let (sum, overflow2) = repeated.addingReportingOverflow(more)
            repeated = overflow || overflow2 ? .max : sum // refused, as any such number is
        })
        try budget.beforeRepeats(items: items, chars: repeated)
    }
}
