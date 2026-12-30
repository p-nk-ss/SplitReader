import Foundation

/// What SwiftSoup puts into a tree beyond the tags of the document: a formatting element (`<i>`, `<font …>`)
/// that is still open when the paragraph around it ends is opened again, with its attributes, in the next
/// one. Jsoup reopens the last twelve at most. SwiftSoup reopens them all, so `<p><i x1>a<p><i x2>a…` is
/// quadratic: 6 KB of it took 130 MB. Nothing in the size of the document shows that, so they are counted
/// before the tree is built.
///
/// The count follows the tree builder as far as it decides what is open, and where it does not know, it
/// takes an element for open: too many rather than too few. In a book whose formatting is closed where it was
/// opened it is 0.
enum ReopenedFormatting {

    /// The weight (`MarkupBudget.markupWeight`) of the formatting elements of `html` opened again, or, when
    /// it is more than `limit`, something above that.
    static func weight(_ html: String, upTo limit: Int64 = .max) -> Int64 {
        var html = html
        return html.withUTF8 { bytes in
            var open = OpenElements(trustsEnds: !mayIgnoreTags(bytes), limit: limit)
            func tag(_ range: Range<Int>, _ name: String, _ isEnd: Bool) {
                if isEnd { open.end(name) } else { open.start(name, UnsafeBufferPointer(rebasing: bytes[range])) }
            }
            if open.trustsEnds { JsoupCompat.forEachTag(bytes, endsUnendedText: true, tag) } else { everyTag(bytes, tag) }
            return open.reopened
        }
    }

    /// In a `select` and in a `noscript` of the head the tree builder ignores most tags, `</i>` as well
    /// as `<title>`, whose text is then no text. In a document with one, no end tag of a formatting
    /// element is believed, and whatever looks like a tag is one.
    private static func mayIgnoreTags(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var found = false
        everyTag(bytes) { _, name, _ in found = found || name == "select" || name == "noscript" }
        return found
    }

    /// Every `<` or `</` with a letter after it, to the next angle bracket.
    private static func everyTag(_ bytes: UnsafeBufferPointer<UInt8>, _ body: (Range<Int>, String, Bool) -> Void) {
        func isLetter(_ c: UInt8) -> Bool { (0x61...0x7A).contains(c | 0x20) }
        for start in bytes.indices where bytes[start] == UInt8(ascii: "<") {
            let isEnd = start + 1 < bytes.count && bytes[start + 1] == UInt8(ascii: "/")
            let nameStart = start + (isEnd ? 2 : 1)
            var nameEnd = nameStart
            while nameEnd < bytes.count, bytes[nameEnd] > 0x20, bytes[nameEnd] != UInt8(ascii: "/"), bytes[nameEnd] != UInt8(ascii: ">"),
                  bytes[nameEnd] != UInt8(ascii: "<") { nameEnd += 1 }
            guard nameEnd > nameStart, isLetter(bytes[nameStart]) else { continue }
            var end = nameEnd
            while end < bytes.count, bytes[end] != UInt8(ascii: ">"), bytes[end] != UInt8(ascii: "<") { end += 1 }
            body(start..<end, String(decoding: bytes[nameStart..<nameEnd], as: UTF8.self).asciiLowercased(), isEnd)
        }
    }

    private struct OpenElements {
        let trustsEnds: Bool
        let limit: Int64
        private(set) var reopened: Int64 = 0

        /// A formatting element without its end tag, `order` in the document. `depth` is that of `stack`
        /// where it was opened, or for one that is `closed` the least it has been since.
        private struct Formatting {
            let name: String
            let source: Int
            let weight: Int64
            let order: Int
            var depth: Int
        }
        /// Those still open where they were written, none deeper than the next.
        private var written: [Formatting] = []
        /// Those closed with an element around them: opened again at the next text, wherever that is, and
        /// taken to be closed again with every element that ends.
        private var closed: [Formatting] = []
        private var count = 0
        /// How many were written the same (by hash).
        private var alike: [Int: Int] = [:]
        /// The open elements but the formatting ones.
        private var stack: [String] = []

        init(trustsEnds: Bool, limit: Int64) {
            self.trustsEnds = trustsEnds
            self.limit = limit
        }

        mutating func start(_ name: String, _ source: UnsafeBufferPointer<UInt8>) {
            if reopened > limit { return }
            if JsoupCompat.formattingTags.contains(name) {
                if name == "a" || name == "nobr" { endFormatting(name) }
                var hasher = Hasher()
                hasher.combine(bytes: UnsafeRawBufferPointer(source))
                let hash = hasher.finalize()
                // Of more than three alike the tree builder forgets the first.
                guard alike[hash, default: 0] < 3 else { return }
                alike[hash, default: 0] += 1
                count += 1
                written.append(Formatting(name: name, source: hash, weight: MarkupBudget.markupWeight(source), order: count, depth: stack.count))
                return
            }
            if Self.IN_TABLE.contains(name) {
                guard let table = innermost(["table"], within: Self.SCOPES.subtracting(Self.CELLS)) else { return }
                close(downTo: table + 1)
            }
            if Self.CLOSES_P.contains(name) { close(["p"], within: Self.BUTTON_SCOPES) }
            if let (ended, within) = Self.ENDED_BY[name] { close(ended, within: within) }
            if !Self.VOID.contains(name) { stack.append(name) }
        }

        mutating func end(_ name: String) {
            if reopened > limit { return }
            if !JsoupCompat.formattingTags.contains(name) {
                close([name], within: Self.TABLE_PARTS.contains(name) ? Self.SCOPES.subtracting(Self.CELLS) : Self.SCOPES)
            } else if trustsEnds {
                endFormatting(name)
            }
        }

        private mutating func endFormatting(_ name: String) {
            let inWritten = written.lastIndex { $0.name == name }, inClosed = closed.lastIndex { $0.name == name }
            let ended: Formatting
            if let w = inWritten, inClosed.map({ closed[$0].order < written[w].order }) ?? true {
                guard ends(written[w]) else { return }
                ended = written.remove(at: w)
            } else if let c = inClosed {
                guard ends(closed[c]) else { return }
                ended = closed.remove(at: c)
            } else {
                return
            }
            alike[ended.source, default: 1] -= 1
            // Those opened inside it end with it, and are opened again.
            while let last = written.last, last.order > ended.order { closed.append(written.removeLast()) }
            for f in closed where f.order > ended.order { reopened = MarkupBudget.plus(reopened, f.weight) }
            closed.sort { $0.order < $1.order }
        }

        /// It stays open when a table or the like was opened after it, or too many elements.
        private func ends(_ f: Formatting) -> Bool {
            let inside = stack[min(f.depth, stack.count)...]
            return inside.count < 8 && !inside.contains(where: Self.SCOPES.contains)
        }

        private func innermost(_ names: Set<String>, within scopes: Set<String>) -> Int? {
            for i in stack.indices.suffix(Self.MAX_DEPTH_LOOKED_AT).reversed() {
                if names.contains(stack[i]) { return i }
                if scopes.contains(stack[i]) { return nil }
            }
            return nil
        }

        /// Ends the innermost of `names`, with everything in it, unless one of `scopes` is open inside it.
        private mutating func close(_ names: Set<String>, within scopes: Set<String>) {
            if let i = innermost(names, within: scopes) { close(downTo: i) }
        }

        private mutating func close(downTo depth: Int) {
            guard depth < stack.count else { return }
            stack.removeSubrange(depth...)
            while let last = written.last, last.depth > depth { closed.append(written.removeLast()) }
            for i in closed.indices {
                closed[i].depth = min(closed[i].depth, depth)
                reopened = MarkupBudget.plus(reopened, closed[i].weight)
            }
        }

        private static let MAX_DEPTH_LOOKED_AT = 256
        private static let CELLS: Set<String> = ["td", "th", "caption"]
        private static let TABLE_PARTS = CELLS.union(["table", "tbody", "thead", "tfoot", "tr"])
        private static let SCOPES = CELLS.union(["applet", "marquee", "object", "table"])
        private static let BUTTON_SCOPES = SCOPES.union(["button"])
        /// The start tags that end an open `p`.
        private static let CLOSES_P: Set<String> = [
            "address", "article", "aside", "blockquote", "center", "details", "dir", "div", "dl", "fieldset", "figcaption", "figure",
            "footer", "header", "hgroup", "menu", "nav", "ol", "p", "section", "summary", "ul", "h1", "h2", "h3", "h4", "h5", "h6",
            "pre", "listing", "form", "li", "dd", "dt", "hr", "plaintext", "xmp", "table",
        ]
        /// The start tags that end an open element of their own kind.
        private static let ENDED_BY: [String: (Set<String>, within: Set<String>)] = [
            "li": (["li"], SCOPES.union(["ul", "ol"])),
            "dd": (["dd", "dt"], SCOPES.union(["dl"])), "dt": (["dd", "dt"], SCOPES.union(["dl"])),
            "table": (["table"], SCOPES),
        ]
        /// The start tags that end everything in the table they are in.
        private static let IN_TABLE: Set<String> = ["caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr"]
        private static let VOID: Set<String> = ["area", "base", "br", "col", "embed", "hr", "image", "img", "input", "link", "meta", "param", "wbr"]
    }
}
