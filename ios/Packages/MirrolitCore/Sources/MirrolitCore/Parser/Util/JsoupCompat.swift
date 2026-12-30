import Foundation
import SwiftSoup

/// Jsoup 1.17.2 (the app's version) behaviour the parsers rely on, rebuilt on SwiftSoup 2.14.5's
/// node tree where SwiftSoup differs. Every rule below was read from Jsoup's bytecode (`javap -c`)
/// and checked against a run of Jsoup on the same input (PARITY.md §3, §4):
///
/// - `text()` / `ownText()`: SwiftSoup keeps U+200B and U+00AD (Jsoup drops them) and leaves out the
///   space Jsoup adds after a block element followed by inline content (`<div>a</div>b` is
///   `"a b"`), so both are reimplemented here (`TextAccumulator`, `appendNormalisedWhitespace`).
/// - `SwiftSoup.parse` uses the XML parser for input starting with `<?xml`; `parse` here always
///   uses the HTML parser, as `Jsoup.parse` does.
/// - The tree builder: SwiftSoup keeps an `<image>` outside `<svg>` as `image` (Jsoup turns it into
///   `img`) and keeps the line feed right after `<pre>` / `<listing>` (Jsoup drops it); `parse`
///   repairs both.
/// - The tree builder: SwiftSoup's `<hr>` does not close an open `<p>` (and reopens formatting
///   elements around itself); `parse` re-parses with the `</p>` Jsoup processes there.
/// - Jsoup's tag table is per namespace (SVG/MathML have their own); `tag(_:)` applies it so.
/// - `body()`: SwiftSoup returns the first `body` anywhere; Jsoup the `html` element's `body` or
///   `frameset` child.
///
/// Not reproduced (inputs and both outputs in PARITY.md §4; none occurs in the golden or corpus):
/// - a CDATA section (SwiftSoup merges it into the surrounding text, Jsoup keeps a `CDataNode`
///   whose whitespace `text()` does not collapse), and a `&#10;` right after `<pre>` (Jsoup keeps
///   it, the repair here drops it like a literal line feed);
/// - `<title>` inside `<svg>`/`<math>` (foreign content in Jsoup, RCDATA in SwiftSoup);
/// - a heading opened right after a `</p>` inside another heading (SwiftSoup leaves the outer
///   heading open: `<h3><p>x<h4>Y</h4>Z</h3>`);
/// - block tags inside `<svg>`, which close an open `<p>` in SwiftSoup (no foreign content there);
/// - the adoption agency and formatting-element reconstruction for mis-nested formatting tags;
/// - a `<` inside an unterminated tag: Jsoup ends the tag there, SwiftSoup reads on, so
///   `<h2>T</h2x<p>…` drops or merges a paragraph (46 of 3,410 fuzzed MOBI files);
/// - an `hr` in a `p` that the repair leaves as SwiftSoup built it: when the `hr` tags found in
///   the source are not exactly the `hr` elements, when the re-parse changes anything but the
///   closed `p`s and reopened formatting elements, after 8 re-parse rounds, when a re-parse nests
///   more than 8 levels deeper than the plain parse (`<p><b>a<hr>`×N), when a closed `hr`
///   still has a `p` in button scope, or when the undo would walk more than 4 × nodes + 100,000
///   ancestors (`<div>`×N + `<p><b>x<hr>y</b></p>`×N; see `parseClosingParagraphsAtHr`);
/// - limit: SwiftSoup's own parse is quadratic on formatting elements nested across paragraphs
///   (`<p><b>a</p><hr>`×N: 0.47 s at 4,000, 13.3 s at 20,000) — inside the dependency, not here.
///   The repair's re-parse of `<p><b>a<hr>`×N is that shape, so such a book pays it once before
///   the depth guard keeps the plain parse.
enum JsoupCompat {

    /// `Jsoup.parse(html)`, with the tree repaired to Jsoup's shape (see the type comment).
    static func parse(_ html: String) throws -> Document {
        try parseWithNamespaces(html).document
    }

    /// `parse`, and the namespace table of the repaired document (see `JsoupNamespaces`).
    static func parseWithNamespaces(_ html: String) throws -> (document: Document, namespaces: JsoupNamespaces) {
        let doc = try parseClosingParagraphsAtHr(html)
        // Built before the two repairs below; neither changes a namespace: an `image` renamed `img`
        // is an HTML element either way, and the children it hands to its parent get the same
        // namespace there (that parent is HTML or an integration point, or the image would be foreign).
        let namespaces = JsoupNamespaces(doc)
        // SwiftSoup keeps every <image>; Jsoup's tree builder makes one inserted as an HTML element
        // (not into SVG/MathML foreign content) an empty <img>.
        for el in try doc.select("image").array() where namespaces.namespace(of: el) == .html {
            let children = el.getChildNodes()
            try el.tagName("img")
            var anchor: Node = el
            for child in children {
                try child.remove()
                try anchor.after(child)
                anchor = child
            }
        }
        // SwiftSoup keeps the line feed right after <pre>/<listing>; Jsoup's tree builder drops it
        // (and then has no text node at all when nothing else was in it).
        for el in try doc.select("pre, listing").array() {
            guard let first = el.getChildNodes().first as? TextNode else { continue }
            let whole = first.getWholeText()
            if whole.unicodeScalars.first == "\n" {
                let rest = String(whole.unicodeScalars.dropFirst())
                if rest.isEmpty { try first.remove() } else { first.text(rest) }
            }
        }
        return (doc, namespaces)
    }

    /// `SwiftSoup.parseHTML`, except that an `<hr>` met while a `<p>` is open closes that `<p>` first,
    /// as Jsoup's tree builder does (`if (tb.inButtonScope("p")) tb.processEndTag("p")`); SwiftSoup's
    /// `.hr` case omits it. (`SwiftSoup.parse` would also switch to its XML parser for input starting
    /// with `<?xml`, as every EPUB chapter does; Jsoup.parse is always the HTML parser.)
    ///
    /// The tree cannot be repaired afterwards: what Jsoup does next depends on the tokens that follow
    /// (formatting elements reopened, a later `</p>` making an empty `<p>`). So, only when the plain
    /// parse has an `hr` with a `<p>` in button scope, a literal `</p>` — exactly the end tag Jsoup
    /// processes — is put before that `<hr>` start tag in the source and the source parsed again.
    /// Nothing is ever added to the source but these `</p>`, and only in front of positions that
    /// `forEachTag` (a scan following the tokeniser) found to be `hr` start tags; and the plain
    /// parse is kept unless (1) those positions are exactly as many as the `hr` elements, so the n-th
    /// tag is the n-th element, and (2) after re-parsing, the text, comments, script data and every
    /// element and attribute other than the closed `p`s and the reopened formatting elements are
    /// exactly those of the plain parse (`fingerprint`). A `<hr` that is not a tag (in an attribute
    /// value, a comment, CDATA, raw text) is therefore never touched.
    ///
    /// Bounds (final review C3, ruling R23), each keeping the plain parse — that document's
    /// `hr`-in-`p` stays unrepaired, the residual R11 already accepts: (3) at most `HR_MAX_ROUNDS`
    /// re-parses; (4) a re-parsed tree at most `HR_MAX_EXTRA_DEPTH` deeper than the plain one
    /// (SwiftSoup's `.hr` reopens an open `<b>` and every later `<p>` lands inside it, so
    /// `<p><b>a<hr>`×N nested N deep where Jsoup stays flat); (5) after the last re-parse no `hr`
    /// given a `</p>` still has a `p` in button scope (a `</p>` that closed something else: the
    /// n-th tag was not the n-th element after all, two divergences cancelling in the count); (6)
    /// the undo below would walk more than `HR_UNDO_WORK_PER_NODE × (nodes of the document) +
    /// HR_UNDO_WORK_SLACK` ancestors (`hr`s to undo × their depth: SwiftSoup's mutators walk to the
    /// document on each call, so `<div>`×N + `<p><b>x<hr>y</b></p>`×N was quadratic). It is checked
    /// on the tree at hand before each re-parse too (an `hr` keeps about its depth when its `p` is
    /// closed), since SwiftSoup's own re-parse of that shape is quadratic as well.
    private static func parseClosingParagraphsAtHr(_ html: String) throws -> Document {
        let plain = try SwiftSoup.parseHTML(html)
        let plainScan = scanHrs(plain)
        guard plainScan.paragraphs.contains(where: { $0 != nil }) else { return plain }
        let source = Array(html.utf8)
        var tags: [Int] = []
        source.withUnsafeBufferPointer { forEachTag($0) { range, name, isEnd in if name == "hr", !isEnd { tags.append(range.lowerBound) } } }
        guard tags.count == plainScan.hrs.count else { return plain }
        let reference = try fingerprint(plain)
        var closing = Set<Int>()
        var doc = plain
        var scan = plainScan
        var rounds = 0
        // One pass per round of nested decisions: once the first <hr> in a <p> has closed it, a
        // second <hr> in the same source <p> no longer has one open (`<p>a<hr>b<hr>c</p>`).
        while true {
            var added = false
            var paragraphsClosed = Set<ObjectIdentifier>()
            for (n, p) in scan.paragraphs.enumerated() where !closing.contains(n) {
                guard let p, paragraphsClosed.insert(ObjectIdentifier(p)).inserted else { continue }
                closing.insert(n)
                added = true
            }
            if !added { break }
            rounds += 1
            if rounds > HR_MAX_ROUNDS { return plain }
            if undoTooCostly(closing, scan) { return plain }
            doc = try SwiftSoup.parseHTML(insertingParagraphEnds(source, tags, before: closing))
            scan = scanHrs(doc)
            guard scan.depth <= plainScan.depth + HR_MAX_EXTRA_DEPTH else { return plain }
            guard try scan.hrs.count == tags.count && fingerprint(doc) == reference else { return plain }
        }
        if closing.contains(where: { scan.paragraphs[$0] != nil }) { return plain }
        if undoTooCostly(closing, scan) { return plain }
        try undoFormattingReconstructions(around: scan.hrs.enumerated().filter { closing.contains($0.offset) }.map(\.element))
        return doc
    }

    /// (6) above: the `hr`s of `closing` × their depth in `scan`'s tree is over the limit.
    private static func undoTooCostly(_ closing: Set<Int>, _ scan: (hrs: [Element], paragraphs: [Element?], hrDepths: [Int], depth: Int, nodeCount: Int)) -> Bool {
        closing.reduce(0) { $0 + scan.hrDepths[$1] } > HR_UNDO_WORK_PER_NODE * scan.nodeCount + HR_UNDO_WORK_SLACK
    }

    /// See (3) above. Every repaired case in the test suites took one round (no golden or corpus
    /// book has an `hr` in a `p`).
    static let HR_MAX_ROUNDS = 8
    /// See (4) above: how much deeper than the plain parse a re-parsed tree may be. Every repaired
    /// case in the test suites was 0 or 1 level shallower; `<p><b>a<hr>`×N is N deeper.
    static let HR_MAX_EXTRA_DEPTH = 8
    /// See (6) above. No golden or corpus book has an `hr` to undo; a shallow document stays far
    /// below (each `hr` costs its depth, a few levels, against at least the 4 nodes it brings).
    static let HR_UNDO_WORK_PER_NODE = 4
    static let HR_UNDO_WORK_SLACK = 100_000

    /// Every `hr` of `doc` in document order (as `select("hr")`), the `p` Jsoup's
    /// `inButtonScope("p")` finds above each (see `paragraphInButtonScope`), the depth of each `hr`
    /// and of the deepest element, and the number of nodes: one iterative top-down pass, linear in
    /// the document whatever its depth.
    private static func scanHrs(_ doc: Document) -> (hrs: [Element], paragraphs: [Element?], hrDepths: [Int], depth: Int, nodeCount: Int) {
        var hrs: [Element] = []
        var paragraphs: [Element?] = []
        var hrDepths: [Int] = []
        var maxDepth = 0
        var nodeCount = 1
        // Per element: its namespace, the p in button scope for its children, its depth.
        let root = (namespace: JsoupNamespaces.compute(doc), tag: doc.tagName())
        var stack: [(element: Element, namespace: JsoupNamespace, scope: Element?, depth: Int)] = [(doc, root.namespace, nil, 0)]
        while let (el, ns, scopeAbove, depth) = stack.popLast() {
            maxDepth = max(maxDepth, depth)
            let tag = el.tagName()
            if tag == "hr" {
                hrs.append(el)
                paragraphs.append(scopeAbove)
                hrDepths.append(depth)
            }
            // Jsoup's inSpecificScope looks only at HTML-namespace elements.
            var scope = scopeAbove
            if ns == .html {
                if tag == "p" { scope = el } else if buttonScopeBoundaries.contains(tag) { scope = nil }
            }
            let parent = (namespace: ns, tag: tag)
            let children = el.getChildNodes()
            nodeCount += children.count
            for case let child as Element in children.reversed() {
                stack.append((child, childNamespace(child.tagName(), parent: parent), scope, depth + 1))
            }
        }
        return (hrs, paragraphs, hrDepths, maxDepth, nodeCount)
    }

    /// SwiftSoup's `.hr` case also reopens the active formatting elements before inserting the `hr`
    /// (Jsoup's does not; it reopens them at the next text). Right after the inserted `</p>`, every
    /// formatting element the `hr` is the first child of was made by that reconstruction: move the
    /// `hr` out in front of them, and drop the ones left empty.
    /// `<p>a<b>b<hr/>c</b>d</p>` → Jsoup `p(a,b(b)),hr,b(c),d,p()` | SwiftSoup `p(a,b(b)),b(hr,c),d,p()`.
    ///
    /// The `hr`s are handled one by one in document order, as before, except that the change in the
    /// outermost element's parent (the `hr` put in front of it, the element dropped when left
    /// empty) is made at the end, once per parent: SwiftSoup renumbers every later sibling on each
    /// insertion, so 20,000 `hr`s in one body were quadratic (final review C3). Deferring it changes
    /// nothing a later `hr` looks at: its chain passes only through formatting elements that are
    /// first children, and that parent is either not a formatting element or the outermost one is
    /// not its first child (else the chain would have gone on up); an outermost left empty holds
    /// no later `hr`. The rest of each chain is a path of first children, one per `hr`, so the
    /// whole undo is linear in the document.
    private static func undoFormattingReconstructions(around hrs: [Element]) throws {
        /// Per parent of an outermost element: the `hr`s to put in front of each child, and the
        /// children to drop.
        final class Pending {
            let parent: Element
            var before: [ObjectIdentifier: [Element]] = [:]
            var drop = Set<ObjectIdentifier>()
            init(_ parent: Element) { self.parent = parent }
        }
        var pending: [Pending] = []
        var pendingByParent: [ObjectIdentifier: Pending] = [:]
        for hr in hrs {
            try Task.checkCancellation()
            var outermost: Element?
            var child: Element = hr
            while let parent = child.parent(), formattingTags.contains(parent.tagName()),
                  parent.getChildNodes().first === child {
                outermost = parent
                child = parent
            }
            guard let outermost, let home = outermost.parent() else { continue }
            var chain: [Element] = []
            var p = hr.parent()
            while let e = p {
                chain.append(e)
                if e === outermost { break }
                p = e.parent()
            }
            try hr.remove()
            // Inner to outer, so an element emptied by the removal of the one inside it goes too.
            for e in chain where e !== outermost && e.getChildNodes().isEmpty { try e.remove() }
            let entry: Pending
            if let known = pendingByParent[ObjectIdentifier(home)] { entry = known } else {
                entry = Pending(home)
                pendingByParent[ObjectIdentifier(home)] = entry
                pending.append(entry)
            }
            entry.before[ObjectIdentifier(outermost), default: []].append(hr)
            if outermost.getChildNodes().isEmpty { entry.drop.insert(ObjectIdentifier(outermost)) }
        }
        for entry in pending {
            let children = entry.parent.getChildNodes()
            entry.parent.empty()
            for c in children {
                for hr in entry.before[ObjectIdentifier(c)] ?? [] { try entry.parent.appendChild(hr) }
                if !entry.drop.contains(ObjectIdentifier(c)) { try entry.parent.appendChild(c) }
            }
        }
    }

    /// Jsoup's formatting elements (the ones `reconstructFormattingElements` reopens).
    static let formattingTags: Set<String> = [
        "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike", "strong", "tt", "u",
    ]

    /// Every start and end tag of `s`, from its `<` to after its `>`, with its lowercased name, found by
    /// following the HTML tokeniser's states as far as they decide what is a tag: data; tag open and tag name; attribute names and
    /// double-quoted, single-quoted and unquoted values; `<!--` comments (ending at `-->` or `--!>`,
    /// or at once for `<!-->` / `<!--->`); CDATA (to `]]>`, as SwiftSoup reads it); other `<!`, `<?`
    /// and `</` + non-letter (bogus comments, to `>`); and the raw-text elements (`script`, `style`,
    /// `xmp`, `iframe`, `noembed`, `noframes`, `textarea`, `title`: to their own end tag;
    /// `plaintext`: to the end). A tag cut off by the end of input is not a tag.
    /// A `title` or `textarea` without its end tag holds everything after it, as in the standard, unless
    /// `endsUnendedText`: there the tokeniser goes on as if it had ended. (`parseClosingParagraphsAtHr`
    /// leaves such a document as it is.)
    static func forEachTag(
        _ s: UnsafeBufferPointer<UInt8>, endsUnendedText: Bool = false, _ body: (_ range: Range<Int>, _ name: String, _ isEnd: Bool) -> Void
    ) {
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D }
        func isLetter(_ c: UInt8) -> Bool { (0x61...0x7A).contains(lowercased(c)) }
        func lowercased(_ c: UInt8) -> UInt8 { (0x41...0x5A).contains(c) ? c | 0x20 : c }
        func starts(_ word: String, at i: Int, ignoringCase: Bool = false) -> Bool {
            var at = i
            for w in word.utf8 {
                guard at < s.count, s[at] == w || ignoringCase && lowercased(s[at]) == w else { return false }
                at += 1
            }
            return true
        }
        func find(_ word: String, from i: Int, ignoringCase: Bool = false) -> Int? {
            var j = i
            while j < s.count { if starts(word, at: j, ignoringCase: ignoringCase) { return j }; j += 1 }
            return nil
        }
        /// The end (after `>`) of a start or end tag whose name starts at `i`, and the lowercased
        /// name; nil when the input ends inside it.
        func tag(from start: Int) -> (end: Int, name: String)? {
            var i = start
            var name: [UInt8] = []
            while i < s.count, !isSpace(s[i]), s[i] != UInt8(ascii: "/"), s[i] != UInt8(ascii: ">") { name.append(s[i]); i += 1 }
            while i < s.count {
                let c = s[i]
                if c == UInt8(ascii: ">") { return (i + 1, String(decoding: name, as: UTF8.self).asciiLowercased()) }
                if isSpace(c) || c == UInt8(ascii: "/") { i += 1; continue }
                // Attribute name (a leading "=" belongs to it), then an optional value.
                i += 1
                while i < s.count, !isSpace(s[i]), s[i] != UInt8(ascii: "/"), s[i] != UInt8(ascii: ">"), s[i] != UInt8(ascii: "=") { i += 1 }
                while i < s.count, isSpace(s[i]) { i += 1 }
                guard i < s.count, s[i] == UInt8(ascii: "=") else { continue }
                i += 1
                while i < s.count, isSpace(s[i]) { i += 1 }
                guard i < s.count else { return nil }
                if s[i] == UInt8(ascii: "\"") || s[i] == UInt8(ascii: "'") {
                    let quote = s[i]
                    i += 1
                    while i < s.count, s[i] != quote { i += 1 }
                    guard i < s.count else { return nil }
                    i += 1
                } else {
                    while i < s.count, !isSpace(s[i]), s[i] != UInt8(ascii: ">") { i += 1 }
                }
            }
            return nil
        }
        let rawText: Set<String> = ["script", "style", "xmp", "iframe", "noembed", "noframes", "textarea", "title"]
        var i = 0
        while i < s.count {
            guard s[i] == UInt8(ascii: "<"), i + 1 < s.count else { i += 1; continue }
            let next = s[i + 1]
            if starts("<!--", at: i) {
                if starts("<!-->", at: i) { i += 5; continue }
                if starts("<!--->", at: i) { i += 6; continue }
                var j = i + 4
                while j < s.count, !starts("-->", at: j), !starts("--!>", at: j) { j += 1 }
                if j >= s.count { break }
                i = j + (starts("-->", at: j) ? 3 : 4)
            } else if starts("<![CDATA[", at: i) {
                guard let end = find("]]>", from: i + 9) else { break }
                i = end + 3
            } else if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") || (next == UInt8(ascii: "/") && !(i + 2 < s.count && isLetter(s[i + 2]))) {
                if next == UInt8(ascii: "/"), i + 2 < s.count, s[i + 2] == UInt8(ascii: ">") { i += 3; continue }
                guard let end = find(">", from: i + 2) else { break }
                i = end + 1
            } else if next == UInt8(ascii: "/") {
                guard let t = tag(from: i + 2) else { break }
                body(i..<t.end, t.name, true)
                i = t.end
            } else if isLetter(next) {
                guard let t = tag(from: i + 1) else { break }
                body(i..<t.end, t.name, false)
                i = t.end
                if t.name == "plaintext" { break }
                if rawText.contains(t.name) {
                    // Raw text runs to the first `</name` followed by whitespace, `/` or `>`.
                    var from = i
                    var endTag: Int?
                    while let k = find("</" + t.name, from: from, ignoringCase: true) {
                        let after = k + 2 + t.name.utf8.count
                        if after < s.count, isSpace(s[after]) || s[after] == UInt8(ascii: "/") || s[after] == UInt8(ascii: ">") { endTag = k; break }
                        from = k + 1
                    }
                    if endTag == nil, endsUnendedText, t.name == "title" || t.name == "textarea" { continue }
                    guard let endTag else { break }
                    i = endTag
                }
            } else {
                i += 1
            }
        }
    }

    private static func insertingParagraphEnds(_ s: [UInt8], _ tags: [Int], before closing: Set<Int>) -> String {
        var out: [UInt8] = []
        var last = 0
        for (n, start) in tags.enumerated() where closing.contains(n) {
            out.append(contentsOf: s[last..<start])
            out.append(contentsOf: "</p>".utf8)
            last = start
        }
        out.append(contentsOf: s[last...])
        return String(decoding: out, as: UTF8.self)
    }

    /// What the `</p>` insertion may not change — compared as multisets, because closing a `p`
    /// legitimately moves content (the adoption agency in mis-nested markup can reorder it): the
    /// characters of all text, the comment and data contents, and every element with its attributes
    /// — except `p` and formatting elements, which the insertion legitimately adds (an empty `p` for
    /// the source's own `</p>`, reopened copies of formatting elements), so for those only the
    /// distinct (tag, attributes) values that have attributes are compared. A `</p>` that landed in
    /// text, a comment, raw text or an attribute value adds its characters there, so it shows.
    ///
    /// Kept as counts and hashes (64 bits, seeded per process), since up to three trees are in memory
    /// with it; the attributes are read as SwiftSoup writes them out, which leaves them as they were
    /// parsed, where `asList()` would make an object of each (`MarkupBudget`).
    private struct Fingerprint: Equatable {
        var text: [UInt32: Int] = [:]
        var nodes: [Int] = []
        var paragraphsAndFormatting = Set<Int>()
    }

    private static func fingerprint(_ doc: Document) throws -> Fingerprint {
        var f = Fingerprint()
        let out = OutputSettings()
        let written = StringBuilder()
        var stack: [Node] = [doc]
        while let node = stack.popLast() {
            if let text = node as? TextNode {
                for c in text.getWholeText().unicodeScalars { f.text[c.value, default: 0] += 1 }
            } else if let data = node as? DataNode {
                f.nodes.append(["#data", data.getWholeData()].hashValue)
            } else if let comment = node as? Comment {
                f.nodes.append(["#comment", comment.getData()].hashValue)
            } else if let el = node as? Element {
                written.clear()
                try el.getAttributes()?.html(accum: written, out: out)
                let entry = [el.tagName(), written.toString()]
                if el.tagName() == "p" || formattingTags.contains(el.tagName()) {
                    // Without attributes: an added empty p, or a formatting element SwiftSoup's
                    // reconstruction / adoption agency reopened without copying its attributes.
                    if !entry[1].isEmpty { f.paragraphsAndFormatting.insert(entry.hashValue) }
                } else {
                    f.nodes.append(entry.hashValue)
                }
            }
            stack.append(contentsOf: node.getChildNodes().reversed())
        }
        f.nodes.sort()
        return f
    }

    /// `paragraphInButtonScope`, as `scanHrs` computes it for every `hr`: Jsoup `inButtonScope("p")`
    /// at the moment the `hr` was inserted, read from the tree — the nearest `p` among its ancestors
    /// before any boundary (`TagsSearchInScope` + `button`). Jsoup's `inSpecificScope` looks only at
    /// HTML-namespace elements, so SVG/MathML ancestors are passed over.
    private static let buttonScopeBoundaries: Set<String> = [
        "applet", "caption", "html", "marquee", "object", "table", "td", "th", "button",
    ]

    /// The text `Jsoup.parse(stream, "UTF-8", "")` reads from `data` (`DataUtil.parseInputStream`):
    /// `detectCharsetFromBom` looks at the first 4 bytes (only when there are at least 4) and a
    /// UTF-32, UTF-16 or UTF-8 byte-order mark overrides the given charset; otherwise UTF-8. A
    /// `<meta charset>` is never consulted, since a charset is given.
    static func decode(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(4))
        if bytes.count == 4 {
            if bytes == [0x00, 0x00, 0xFE, 0xFF] || bytes == [0xFF, 0xFE, 0x00, 0x00] { return javaDecodeUTF32(data) }
            if bytes[0] == 0xFE && bytes[1] == 0xFF || bytes[0] == 0xFF && bytes[1] == 0xFE { return javaDecodeUTF16(data) }
            if bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF { return javaDecodeUTF8(data.dropFirst(3)) }
        }
        return javaDecodeUTF8(data)
    }

    /// The JDK's "UTF-16" decoder with `REPLACE`, given input that starts with a byte-order mark
    /// (consumed). An unpaired low surrogate, and a high surrogate whose next unit is not a low one
    /// (both units consumed), are each one U+FFFD; so are bytes left over at the end. A later
    /// U+FFFE is kept (jshell: `FF FE FE FF 61 00` → "\u{FFFE}a").
    private static func javaDecodeUTF16(_ data: Data) -> String {
        let b = [UInt8](data)
        let bigEndian = b[0] == 0xFE
        func unit(_ i: Int) -> UInt16 {
            bigEndian ? UInt16(b[i]) << 8 | UInt16(b[i + 1]) : UInt16(b[i + 1]) << 8 | UInt16(b[i])
        }
        var out = String.UnicodeScalarView()
        var i = 2
        while b.count - i >= 2 {
            let c = unit(i)
            if UTF16.isLeadSurrogate(c) {
                if b.count - i < 4 { break }
                let c2 = unit(i + 2)
                if UTF16.isTrailSurrogate(c2) {
                    out.append(Unicode.Scalar(0x10000 + (UInt32(c - 0xD800) << 10) + UInt32(c2 - 0xDC00))!)
                } else {
                    out.append("\u{FFFD}")
                }
                i += 4
            } else if UTF16.isTrailSurrogate(c) {
                out.append("\u{FFFD}"); i += 2
            } else {
                out.append(Unicode.Scalar(c)!); i += 2
            }
        }
        if i < b.count { out.append("\u{FFFD}") }
        return String(out)
    }

    /// The JDK's "UTF-32" decoder with `REPLACE`, given input that starts with a byte-order mark
    /// (consumed). A value above U+10FFFF is one U+FFFD, and so are bytes left over at the end. The
    /// JDK passes a surrogate value through as a lone surrogate, which a Swift String cannot hold:
    /// it becomes U+FFFD here.
    private static func javaDecodeUTF32(_ data: Data) -> String {
        let b = [UInt8](data)
        let bigEndian = b[0] == 0x00
        var out = String.UnicodeScalarView()
        var i = 4
        while b.count - i >= 4 {
            let cp = bigEndian
                ? UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
                : UInt32(b[i + 3]) << 24 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 1]) << 8 | UInt32(b[i])
            out.append(Unicode.Scalar(cp) ?? "\u{FFFD}")
            i += 4
        }
        if i < b.count { out.append("\u{FFFD}") }
        return String(out)
    }

    /// `Document.body()`: the `html` element's first `body` or `frameset` child (Jsoup appends an
    /// empty body when there is none; nil stands for that empty body).
    static func body(_ doc: Document) -> Element? {
        guard let html = doc.children().array().first(where: { $0.tagName() == "html" }) else { return nil }
        return html.children().array().first { $0.tagName() == "body" || $0.tagName() == "frameset" }
    }

    /// `Element.closest(query)` for a query of plain tag names: this element or its nearest ancestor
    /// with one of `tags`.
    static func closest(_ el: Element, _ tags: Set<String>) -> Element? {
        var current: Element? = el
        while let e = current {
            if tags.contains(e.tagName()) { return e }
            current = e.parent()
        }
        return nil
    }

    /// `Element.parents()`: the ancestors, closest first, up to and without the document root —
    /// iterative (SwiftSoup's `parents()` recurses once per ancestor).
    static func ancestors(_ el: Element) -> [Element] {
        var result: [Element] = []
        var p = el.parent()
        while let e = p, e.tagName() != "#root" {
            result.append(e)
            p = e.parent()
        }
        return result
    }

    /// The first strict descendant element of `el` in document order that satisfies `matches`, or
    /// nil: `el.select(query).first()` for a query of tag names, without `el` itself, stopping at
    /// the first match (an explicit stack, no recursion).
    static func firstDescendant(_ el: Element, where matches: (Element) -> Bool) -> Element? {
        var stack: [Element] = el.children().array().reversed()
        while let e = stack.popLast() {
            if matches(e) { return e }
            stack.append(contentsOf: e.children().array().reversed())
        }
        return nil
    }

    /// Every strict descendant element of `el` in document order that satisfies `matches`:
    /// `el.select(query)` for a query of tag names, without `el` itself, and without the tag index
    /// SwiftSoup keeps on every element used as a `select` root.
    static func descendants(_ el: Element, where matches: (Element) -> Bool) -> [Element] {
        var visited = 0
        return descendants(el, visited: &visited, where: matches)
    }

    /// `descendants`, adding the number of elements it visited to `visited`.
    static func descendants(_ el: Element, visited: inout Int, where matches: (Element) -> Bool) -> [Element] {
        var result: [Element] = []
        var stack: [Element] = el.children().array().reversed()
        while let e = stack.popLast() {
            visited += 1
            if matches(e) { result.append(e) }
            stack.append(contentsOf: e.children().array().reversed())
        }
        return result
    }

    /// `NodeTraversor.traverse`: `head` on the way down and `tail` on the way up of every node of `root`'s
    /// subtree, itself too, in document order (an explicit stack, no recursion). The tree must stay as it is.
    static func traverse(_ root: Node, head: (Node) throws -> Void, tail: (Node) throws -> Void) rethrows {
        try filter(root, head: { try head($0); return true }, tail: tail)
    }

    /// `NodeTraversor.filter` with CONTINUE (`head` returns true) and SKIP_ENTIRELY (false: neither what
    /// is in the node nor its tail).
    static func filter(_ root: Node, head: (Node) throws -> Bool, tail: (Node) throws -> Void) rethrows {
        guard try head(root) else { return }
        var stack: [(node: Node, children: [Node], next: Int)] = [(root, root.getChildNodes(), 0)]
        while let top = stack.last {
            if top.next < top.children.count {
                stack[stack.count - 1].next += 1
                let child = top.children[top.next]
                guard try head(child) else { continue }
                if child is Element { stack.append((child, child.getChildNodes(), 0)) } else { try tail(child) }
            } else {
                stack.removeLast()
                try tail(top.node)
            }
        }
    }

    /// `Element.classNames()`: the class attribute, Java-trimmed, split on `\s+`, without blanks or
    /// duplicates.
    static func classNames(_ el: Element) -> [String] {
        let raw = ((try? el.attr("class")) ?? "").javaTrim()
        var seen = Set<[Unicode.Scalar]>()
        var names: [String] = []
        for piece in raw.splitASCIIWhitespace() where !piece.isEmpty {
            if seen.insert(Array(piece.unicodeScalars)).inserted { names.append(piece) }
        }
        return names
    }

    /// `Element.text()`: the normalised, combined text of the element and its descendants.
    ///
    /// Iterative (an explicit stack), and each element's namespace is derived from its parent's on
    /// the way down, so the cost is linear in the subtree whatever its depth. Only `el` itself and
    /// up to five ancestors (for `preserveWhitespace`) are looked up: in `namespaces` when given
    /// (one table per parsed document, O(1) each), otherwise by a walk up to the root.
    static func text(_ el: Element, _ namespaces: JsoupNamespaces? = nil) -> String {
        var visited = 0
        return text(el, namespaces, visited: &visited)
    }

    /// `text`, adding the number of nodes it visited below `el` to `visited`.
    static func text(_ el: Element, _ namespaces: JsoupNamespaces?, visited: inout Int) -> String {
        var accum = TextAccumulator()
        let start = startInfo(el, namespaces)
        // NodeTraversor.traverse: depth-first, head on the way down, tail on the way up. A frame's
        // info is its element's (a non-element node keeps its parent's: it has no children anyway).
        var stack: [(node: Node, children: [Node], next: Int, info: ElementInfo)] = [(el, el.getChildNodes(), 0, start.info)]
        accum.head(start.info)
        while let top = stack.last {
            if top.next < top.children.count {
                stack[stack.count - 1].next += 1
                visited += 1
                let child = top.children[top.next]
                if let text = child as? TextNode {
                    // TextNode.parent() is the frame's element; Jsoup looks at it and 5 ancestors.
                    appendNormalisedText(&accum.scalars, text, preserve: top.info.preserveDistance <= 5)
                } else if let childEl = child as? Element {
                    let info = ElementInfo(childEl.tagName(), parent: top.info)
                    accum.head(info)
                    stack.append((childEl, childEl.getChildNodes(), 0, info))
                }
                // Other nodes (comments, data) add nothing, at head or tail.
            } else {
                stack.removeLast()
                accum.tail(top.node, top.info, parent: stack.last?.info ?? start.parent)
            }
        }
        return String(accum.scalars).javaTrim()
    }

    /// `text(el).kotlinIsBlank`, the same answer without building the text when it is not blank:
    /// a char that `text()` keeps (any char outside a whitespace-preserving element but Jsoup's
    /// whitespace and its two invisible chars; any char inside one) and that is above U+0020 and
    /// not Kotlin whitespace survives the Java trim, so the text is not blank — the walk stops at
    /// the first one. Only when there is none is the text built and checked. (A row holding a
    /// nested table was read whole once per level of nesting: quadratic.)
    static func textIsBlank(_ el: Element, _ namespaces: JsoupNamespaces? = nil) -> Bool {
        var visited = 0
        return textIsBlank(el, namespaces, visited: &visited)
    }

    /// `textIsBlank`, adding the number of nodes it visited below `el` to `visited`.
    static func textIsBlank(_ el: Element, _ namespaces: JsoupNamespaces?, visited: inout Int) -> Bool {
        let start = startInfo(el, namespaces)
        var stack: [(children: [Node], next: Int, info: ElementInfo)] = [(el.getChildNodes(), 0, start.info)]
        while let top = stack.last {
            guard top.next < top.children.count else { stack.removeLast(); continue }
            stack[stack.count - 1].next += 1
            visited += 1
            let child = top.children[top.next]
            if let text = child as? TextNode {
                let preserve = top.info.preserveDistance <= 5
                for c in text.getWholeText().unicodeScalars where c.value > 0x20 && !c.isKotlinWhitespace {
                    if preserve || (!isActuallyWhitespace(c) && !isInvisibleChar(c)) { return false }
                }
            } else if let childEl = child as? Element {
                stack.append((childEl.getChildNodes(), 0, ElementInfo(childEl.tagName(), parent: top.info)))
            }
        }
        return text(el, namespaces, visited: &visited).kotlinIsBlank
    }

    /// `Element.ownText()`: the normalised text of the element's own text children, a `<br>` child
    /// read as a space.
    static func ownText(_ el: Element, _ namespaces: JsoupNamespaces? = nil) -> String {
        let preserve = startInfo(el, namespaces).info.preserveDistance <= 5
        var accum = String.UnicodeScalarView()
        for child in el.getChildNodes() {
            if let text = child as? TextNode {
                appendNormalisedText(&accum, text, preserve: preserve)
            } else if let br = child as? Element, br.tagName() == "br", !lastCharIsWhitespace(accum) {
                accum.append(" ")
            }
        }
        return String(accum).javaTrim()
    }

    // ── Jsoup internals ──

    /// What `text()` knows of an element: its name, Jsoup namespace and tag properties there, and
    /// how many levels up the nearest whitespace-preserving element is (itself: 0; none: `Int.max`).
    /// `Element.preserveWhitespace` looks at the element and its 5 nearest ancestors: distance <= 5.
    struct ElementInfo {
        let tag: String
        let namespace: JsoupNamespace
        let isBlock: Bool
        /// `Tag.formatAsBlock()`; true of a tag Jsoup does not know.
        let formatAsBlock: Bool
        let preserveDistance: Int

        init(_ tag: String, namespace: JsoupNamespace, parentPreserveDistance: Int?) {
            self.tag = tag
            self.namespace = namespace
            let t = JsoupCompat.tag(tag, namespace)
            isBlock = t.isBlock
            formatAsBlock = t.formatAsBlock
            preserveDistance = t.preserveWhitespace ? 0 : parentPreserveDistance.map { $0 == Int.max ? Int.max : $0 + 1 } ?? Int.max
        }

        /// A child element of the element `parent` describes.
        init(_ tag: String, parent: ElementInfo) {
            self.init(tag, namespace: JsoupCompat.childNamespace(tag, parent: (parent.namespace, parent.tag)),
                      parentPreserveDistance: parent.preserveDistance)
        }
    }

    /// `el`'s info and its parent's (nil without a parent): five ancestors are enough for both.
    private static func startInfo(_ el: Element, _ namespaces: JsoupNamespaces?) -> (info: ElementInfo, parent: ElementInfo?) {
        var chain: [Element] = [el]   // el, then up to 5 ancestors
        while chain.count < 6, let parent = chain[chain.count - 1].parent() { chain.append(parent) }
        var info: ElementInfo?
        var parent: ElementInfo?
        for e in chain.reversed() {   // outermost first
            let ns = namespaces?.namespace(of: e) ?? JsoupNamespaces.compute(e)
            parent = info
            info = ElementInfo(e.tagName(), namespace: ns, parentPreserveDistance: parent?.preserveDistance)
        }
        return (info!, parent)
    }

    /// `Element.TextAccumulator`.
    private struct TextAccumulator {
        var scalars = String.UnicodeScalarView()

        /// The head of an element (a text node's is `appendNormalisedText`).
        mutating func head(_ info: ElementInfo) {
            if !scalars.isEmpty, info.isBlock || info.tag == "br", !lastCharIsWhitespace(scalars) {
                scalars.append(" ")
            }
        }

        /// The tail of an element (a text node's does nothing). Its next sibling has the same
        /// parent, so the sibling's namespace follows from `parent`.
        mutating func tail(_ node: Node, _ info: ElementInfo, parent: ElementInfo?) {
            guard node is Element, info.isBlock else { return }
            let next = node.nextSibling()
            let inlineNext: Bool
            if next is TextNode {
                inlineNext = true
            } else if let nextEl = next as? Element {
                let name = nextEl.tagName()
                inlineNext = !JsoupCompat.tag(name, childNamespace(name, parent: parent.map { ($0.namespace, $0.tag) })).formatAsBlock
            } else {
                inlineNext = false
            }
            if inlineNext, !lastCharIsWhitespace(scalars) { scalars.append(" ") }
        }
    }

    private static func appendNormalisedText(_ accum: inout String.UnicodeScalarView, _ text: TextNode, preserve: Bool) {
        let whole = text.getWholeText()
        if preserve {
            accum.append(contentsOf: whole.unicodeScalars)
        } else {
            appendNormalisedWhitespace(&accum, whole, stripLeading: lastCharIsWhitespace(accum))
        }
    }

    /// `StringUtil.appendNormalisedWhitespace`.
    static func appendNormalisedWhitespace(_ accum: inout String.UnicodeScalarView, _ string: String, stripLeading: Bool) {
        var lastWasWhite = false
        var reachedNonWhite = false
        for c in string.unicodeScalars {
            if isActuallyWhitespace(c) {
                if (stripLeading && !reachedNonWhite) || lastWasWhite { continue }
                accum.append(" ")
                lastWasWhite = true
            } else if !isInvisibleChar(c) {
                accum.append(c)
                lastWasWhite = false
                reachedNonWhite = true
            }
        }
    }

    /// `StringUtil.isActuallyWhitespace`: space, tab, LF, FF, CR and NBSP (not VT).
    private static func isActuallyWhitespace(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x20, 0x09, 0x0A, 0x0C, 0x0D, 0xA0: return true
        default: return false
        }
    }

    /// `StringUtil.isInvisibleChar`: zero-width space and soft hyphen.
    private static func isInvisibleChar(_ c: Unicode.Scalar) -> Bool {
        c.value == 0x200B || c.value == 0xAD
    }

    /// Whether `text()` reads `c` as a space or leaves it out (where blanks are not preserved).
    static func isLeftOutOfText(_ c: Unicode.Scalar) -> Bool { isActuallyWhitespace(c) || isInvisibleChar(c) }

    /// `TextNode.lastCharIsWhitespace`: the last character is a plain space.
    static func lastCharIsWhitespace(_ accum: String.UnicodeScalarView) -> Bool {
        accum.last == " "
    }

    /// Jsoup's `Tag` of an element named `name` in namespace `ns`. Jsoup registers each tag in one
    /// namespace (`svg`, `text` in SVG; `math`, `mi`, `mn`, `mo`, `msup`, `mtext` in MathML; every
    /// other known tag in HTML) and a name met in another namespace is an unknown tag: not block,
    /// `formatAsBlock`, no whitespace preservation (jshell: `Tag.valueOf("p", svg)`,
    /// `Tag.valueOf("text", html)`).
    private static func tag(_ name: String, _ ns: JsoupNamespace) -> (isBlock: Bool, formatAsBlock: Bool, preserveWhitespace: Bool) {
        let known = switch ns {
        case .html: knownTags.contains(name) && !svgTags.contains(name) && !mathMLTags.contains(name)
        case .svg: svgTags.contains(name)
        case .mathml: mathMLTags.contains(name)
        }
        guard known else { return (false, true, false) }
        return (blockTags.contains(name), formatAsBlockTags.contains(name), preserveWhitespaceTags.contains(name))
    }

    private static let svgTags: Set<String> = ["svg", "text"]
    private static let mathMLTags: Set<String> = ["math", "mi", "mn", "mo", "msup", "mtext"]

    /// The namespace Jsoup would have put an element named `tag` in (SwiftSoup has none), given its
    /// parent's namespace and name (nil: no parent): `svg` / `math` start foreign content; a child
    /// of a foreign element stays foreign unless that parent is an integration point
    /// (`foreignObject`, `desc`, `title`; `mi`, `mo`, `mn`, `ms`, `mtext`) or the child is an HTML
    /// breakout tag. Checked against Jsoup on `<svg><g><image/>` (image), `<svg><h2><image/>` (img),
    /// `<svg><desc><image/>` (img), `<math><mi><image/>` (img).
    static func childNamespace(_ tag: String, parent: (namespace: JsoupNamespace, tag: String)?) -> JsoupNamespace {
        if let parent {
            let integration = switch parent.namespace {
            case .html: true
            case .svg: svgIntegrationPoints.contains(parent.tag)
            case .mathml: mathMLIntegrationPoints.contains(parent.tag)
            }
            if !integration { return foreignBreakoutTags.contains(tag) ? .html : parent.namespace }
        }
        return tag == "svg" ? .svg : tag == "math" ? .mathml : .html
    }

    private static let svgIntegrationPoints: Set<String> = ["foreignobject", "desc", "title"]
    private static let mathMLIntegrationPoints: Set<String> = ["mi", "mo", "mn", "ms", "mtext"]

    /// The HTML standard's breakout start tags in foreign content.
    private static let foreignBreakoutTags: Set<String> = [
        "b", "big", "blockquote", "body", "br", "center", "code", "dd", "div", "dl", "dt", "em", "embed",
        "h1", "h2", "h3", "h4", "h5", "h6", "head", "hr", "i", "img", "li", "listing", "menu", "meta", "nobr",
        "ol", "p", "pre", "ruby", "s", "small", "span", "strong", "strike", "sub", "sup", "table", "tt", "u",
        "ul", "var",
    ]

    // Jsoup 1.17.2's tag table, read from `Tag.Tags` with reflection (PARITY.md §3).
    private static let knownTags: Set<String> = [
        "a", "abbr", "acronym", "address", "applet", "area", "article", "aside", "audio", "b", "base", "basefont",
        "bdi", "bdo", "bgsound", "big", "blockquote", "body", "br", "button", "canvas", "caption", "center", "cite",
        "code", "col", "colgroup", "command", "data", "datalist", "dd", "del", "details", "device", "dfn", "dir",
        "div", "dl", "dt", "em", "embed", "fieldset", "figcaption", "figure", "font", "footer", "form", "frame",
        "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hgroup", "hr", "html", "i", "iframe",
        "img", "input", "ins", "kbd", "keygen", "label", "legend", "li", "link", "listing", "main", "map", "mark",
        "marquee", "math", "menu", "menuitem", "meta", "meter", "mi", "mn", "mo", "msup", "mtext", "nav", "nobr",
        "noframes", "noscript", "object", "ol", "optgroup", "option", "output", "p", "param", "plaintext", "pre",
        "progress", "q", "rb", "rp", "rt", "rtc", "ruby", "s", "samp", "script", "section", "select", "small",
        "source", "span", "strike", "strong", "style", "sub", "summary", "sup", "svg", "table", "tbody", "td",
        "template", "text", "textarea", "tfoot", "th", "thead", "time", "title", "tr", "track", "tt", "u", "ul",
        "var", "video", "wbr",
    ]

    private static let blockTags: Set<String> = [
        "address", "applet", "article", "aside", "audio", "blockquote", "body", "canvas", "caption", "center", "col",
        "colgroup", "dd", "del", "details", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer",
        "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hgroup", "hr", "html",
        "ins", "li", "link", "listing", "main", "marquee", "math", "menu", "meta", "nav", "noframes", "noscript",
        "ol", "p", "plaintext", "pre", "script", "section", "style", "svg", "table", "tbody", "td", "template",
        "tfoot", "th", "thead", "title", "tr", "ul", "video",
    ]

    private static let formatAsBlockTags: Set<String> = [
        "applet", "article", "aside", "audio", "blockquote", "body", "canvas", "caption", "center", "col",
        "colgroup", "dd", "details", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form",
        "frame", "frameset", "head", "header", "hgroup", "hr", "html", "link", "listing", "main", "marquee", "math",
        "menu", "meta", "nav", "noframes", "noscript", "ol", "plaintext", "section", "svg", "table", "tbody",
        "template", "tfoot", "thead", "tr", "ul", "video",
    ]

    private static let preserveWhitespaceTags: Set<String> = ["plaintext", "pre", "textarea", "title"]
}

/// Jsoup's element namespaces (SwiftSoup has none; see `JsoupCompat.childNamespace`).
enum JsoupNamespace { case html, svg, mathml }

/// Jsoup's namespace of every element of one parsed document, computed once, top-down, in one
/// iterative pass (an element's namespace follows from its parent's), so a lookup is O(1) however
/// deep the element is. One table per document and per parse, never shared or static; build it
/// after the tree repairs and before reading, and keep it only while that document is read.
///
/// The table holds every element it describes, so none can be freed and its address reused while
/// the table lives; a lookup also checks identity. An element not in it — a copy made later
/// (`liOwnClone`), or one added after the pass — is computed by walking up to the nearest element
/// that is (or to the root), and never stored.
final class JsoupNamespaces {
    private var table: [ObjectIdentifier: (element: Element, namespace: JsoupNamespace)] = [:]

    init(_ root: Element) {
        let rootNamespace = Self.compute(root)
        var stack: [(element: Element, namespace: JsoupNamespace)] = [(root, rootNamespace)]
        while let (el, ns) = stack.popLast() {
            table[ObjectIdentifier(el)] = (el, ns)
            let parent = (namespace: ns, tag: el.tagName())
            for case let child as Element in el.getChildNodes() {
                stack.append((child, JsoupCompat.childNamespace(child.tagName(), parent: parent)))
            }
        }
    }

    func namespace(of el: Element) -> JsoupNamespace {
        if let hit = known(el) { return hit }
        return Self.compute(el) { self.known($0) }
    }

    private func known(_ el: Element) -> JsoupNamespace? {
        guard let entry = table[ObjectIdentifier(el)], entry.element === el else { return nil }
        return entry.namespace
    }

    /// `el`'s namespace from its ancestors: one walk up (to the first one `known` answers for, or
    /// to the root), then down again. No recursion, whatever the depth.
    static func compute(_ el: Element, known: (Element) -> JsoupNamespace? = { _ in nil }) -> JsoupNamespace {
        var chain: [Element] = [el]   // el, then its ancestors up to (excluding) a known one
        var base: (namespace: JsoupNamespace, tag: String)?
        while let parent = chain[chain.count - 1].parent() {
            if let ns = known(parent) { base = (ns, parent.tagName()); break }
            chain.append(parent)
        }
        var ns = JsoupNamespace.html
        for e in chain.reversed() {
            ns = JsoupCompat.childNamespace(e.tagName(), parent: base)
            base = (ns, e.tagName())
        }
        return ns
    }
}

extension String {
    /// Java `String.trim()`: strips leading and trailing characters up to U+0020.
    func javaTrim() -> String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { $0.value > 0x20 }) else { return "" }
        let last = scalars.lastIndex(where: { $0.value > 0x20 })!
        return String(scalars[first...last])
    }
}
