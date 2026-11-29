import Foundation
import SwiftSoup

/// Jsoup 1.17.2 (the app's version) behaviour the parsers rely on, rebuilt on SwiftSoup 2.14.5's
/// node tree where SwiftSoup differs. Every rule below was read from Jsoup's bytecode (`javap -c`)
/// and checked against a run of Jsoup on the same input (see the task-3 report):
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
/// Not reproduced: a CDATA section (SwiftSoup merges it into the surrounding text, Jsoup keeps a
/// `CDataNode` whose whitespace `text()` does not collapse), and a `&#10;` right after `<pre>`
/// (Jsoup keeps it, the repair here drops it like a literal line feed).
enum JsoupCompat {

    /// `Jsoup.parse(html)`, with the tree repaired to Jsoup's shape (see the type comment).
    static func parse(_ html: String) throws -> Document {
        let doc = try parseClosingParagraphsAtHr(html)
        // SwiftSoup keeps every <image>; Jsoup's tree builder makes one inserted as an HTML element
        // (not into SVG/MathML foreign content) an empty <img>.
        for el in try doc.select("image").array() where !isForeign(el) {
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
        return doc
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
    /// `hrStartTags` (a scan following the tokeniser) found to be `hr` start tags; and the plain
    /// parse is kept unless (1) those positions are exactly as many as the `hr` elements, so the n-th
    /// tag is the n-th element, and (2) after re-parsing, the text, comments, script data and every
    /// element and attribute other than the closed `p`s and the reopened formatting elements are
    /// exactly those of the plain parse (`fingerprint`). A `<hr` that is not a tag (in an attribute
    /// value, a comment, CDATA, raw text) is therefore never touched.
    private static func parseClosingParagraphsAtHr(_ html: String) throws -> Document {
        let plain = try SwiftSoup.parseHTML(html)
        guard try plain.select("hr").array().contains(where: { paragraphInButtonScope($0) != nil }) else { return plain }
        let scalars = Array(html.unicodeScalars)
        let tags = hrStartTags(scalars)
        guard try tags.count == plain.select("hr").size() else { return plain }
        let reference = fingerprint(plain)
        var closing = Set<Int>()
        var doc = plain
        // One pass per round of nested decisions: once the first <hr> in a <p> has closed it, a
        // second <hr> in the same source <p> no longer has one open (`<p>a<hr>b<hr>c</p>`).
        while true {
            var added = false
            var paragraphsClosed = Set<ObjectIdentifier>()
            for (n, hr) in try doc.select("hr").array().enumerated() where !closing.contains(n) {
                guard let p = paragraphInButtonScope(hr), paragraphsClosed.insert(ObjectIdentifier(p)).inserted else { continue }
                closing.insert(n)
                added = true
            }
            if !added { break }
            doc = try SwiftSoup.parseHTML(insertingParagraphEnds(scalars, tags, before: closing))
            guard try doc.select("hr").size() == tags.count, fingerprint(doc) == reference else { return plain }
        }
        for (n, hr) in try doc.select("hr").array().enumerated() where closing.contains(n) {
            try undoFormattingReconstruction(around: hr)
        }
        return doc
    }

    /// SwiftSoup's `.hr` case also reopens the active formatting elements before inserting the `hr`
    /// (Jsoup's does not; it reopens them at the next text). Right after the inserted `</p>`, every
    /// formatting element the `hr` is the first child of was made by that reconstruction: move the
    /// `hr` out in front of them, and drop the ones left empty.
    /// `<p>a<b>b<hr/>c</b>d</p>` → Jsoup `p(a,b(b)),hr,b(c),d,p()` | SwiftSoup `p(a,b(b)),b(hr,c),d,p()`.
    private static func undoFormattingReconstruction(around hr: Element) throws {
        var outermost: Element?
        var child: Element = hr
        while let parent = child.parent(), formattingTags.contains(parent.tagName()),
              parent.getChildNodes().first === child {
            outermost = parent
            child = parent
        }
        guard let outermost else { return }
        var chain: [Element] = []
        var p = hr.parent()
        while let e = p {
            chain.append(e)
            if e === outermost { break }
            p = e.parent()
        }
        try hr.remove()
        try outermost.before(hr)
        for e in chain where e.getChildNodes().isEmpty { try e.remove() }
    }

    /// Jsoup's formatting elements (the ones `reconstructFormattingElements` reopens).
    private static let formattingTags: Set<String> = [
        "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike", "strong", "tt", "u",
    ]

    /// Offsets of the `<` of every `<hr>` start tag, found by following the HTML tokeniser's states
    /// as far as they decide what is a tag: data; tag open and tag name; attribute names and
    /// double-quoted, single-quoted and unquoted values; `<!--` comments (ending at `-->` or `--!>`,
    /// or at once for `<!-->` / `<!--->`); CDATA (to `]]>`, as SwiftSoup reads it); other `<!`, `<?`
    /// and `</` + non-letter (bogus comments, to `>`); and the raw-text elements (`script`, `style`,
    /// `xmp`, `iframe`, `noembed`, `noframes`, `textarea`, `title`: to their own end tag;
    /// `plaintext`: to the end). A tag cut off by the end of input is not a tag.
    private static func hrStartTags(_ s: [Unicode.Scalar]) -> [Int] {
        func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\u{0C}" || c == "\r" }
        func isLetter(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("A"..."Z").contains(c) }
        func starts(_ word: String, at i: Int, ignoringCase: Bool = false) -> Bool {
            let w = Array(word.unicodeScalars)
            guard i + w.count <= s.count else { return false }
            for k in 0..<w.count {
                let c = s[i + k]
                if c == w[k] { continue }
                if ignoringCase, c.value < 0x80, String(c).asciiLowercased() == String(w[k]) { continue }
                return false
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
            var name = String.UnicodeScalarView()
            while i < s.count, !isSpace(s[i]), s[i] != "/", s[i] != ">" { name.append(s[i]); i += 1 }
            while i < s.count {
                let c = s[i]
                if c == ">" { return (i + 1, String(name).asciiLowercased()) }
                if isSpace(c) || c == "/" { i += 1; continue }
                // Attribute name (a leading "=" belongs to it), then an optional value.
                i += 1
                while i < s.count, !isSpace(s[i]), s[i] != "/", s[i] != ">", s[i] != "=" { i += 1 }
                while i < s.count, isSpace(s[i]) { i += 1 }
                guard i < s.count, s[i] == "=" else { continue }
                i += 1
                while i < s.count, isSpace(s[i]) { i += 1 }
                guard i < s.count else { return nil }
                if s[i] == "\"" || s[i] == "'" {
                    let quote = s[i]
                    i += 1
                    while i < s.count, s[i] != quote { i += 1 }
                    guard i < s.count else { return nil }
                    i += 1
                } else {
                    while i < s.count, !isSpace(s[i]), s[i] != ">" { i += 1 }
                }
            }
            return nil
        }
        let rawText: Set<String> = ["script", "style", "xmp", "iframe", "noembed", "noframes", "textarea", "title"]
        var found: [Int] = []
        var i = 0
        while i < s.count {
            guard s[i] == "<", i + 1 < s.count else { i += 1; continue }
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
            } else if next == "!" || next == "?" || (next == "/" && !(i + 2 < s.count && isLetter(s[i + 2]))) {
                if next == "/", i + 2 < s.count, s[i + 2] == ">" { i += 3; continue }
                guard let end = find(">", from: i + 2) else { break }
                i = end + 1
            } else if next == "/" {
                guard let t = tag(from: i + 2) else { break }
                i = t.end
            } else if isLetter(next) {
                guard let t = tag(from: i + 1) else { break }
                if t.name == "hr" { found.append(i) }
                i = t.end
                if t.name == "plaintext" { break }
                if rawText.contains(t.name) {
                    // Raw text runs to the first `</name` followed by whitespace, `/` or `>`.
                    var from = i
                    var endTag: Int?
                    while let k = find("</" + t.name, from: from, ignoringCase: true) {
                        let after = k + 2 + t.name.unicodeScalars.count
                        if after < s.count, isSpace(s[after]) || s[after] == "/" || s[after] == ">" { endTag = k; break }
                        from = k + 1
                    }
                    guard let endTag else { break }
                    i = endTag
                }
            } else {
                i += 1
            }
        }
        return found
    }

    private static func insertingParagraphEnds(_ s: [Unicode.Scalar], _ tags: [Int], before closing: Set<Int>) -> String {
        var out = String.UnicodeScalarView()
        var last = 0
        for (n, start) in tags.enumerated() where closing.contains(n) {
            out.append(contentsOf: s[last..<start])
            out.append(contentsOf: "</p>".unicodeScalars)
            last = start
        }
        out.append(contentsOf: s[last...])
        return String(out)
    }

    /// What the `</p>` insertion may not change — compared as multisets, because closing a `p`
    /// legitimately moves content (the adoption agency in mis-nested markup can reorder it): the
    /// characters of all text, the comment and data contents, and every element with its attributes
    /// — except `p` and formatting elements, which the insertion legitimately adds (an empty `p` for
    /// the source's own `</p>`, reopened copies of formatting elements), so for those only the
    /// distinct (tag, attributes) values that have attributes are compared. A `</p>` that landed in
    /// text, a comment, raw text or an attribute value adds its characters there, so it shows.
    private struct Fingerprint: Equatable {
        var text: [UInt32] = []
        var nodes: [[String]] = []
        var paragraphsAndFormatting = Set<[String]>()

        static func == (a: Fingerprint, b: Fingerprint) -> Bool {
            a.text.sorted() == b.text.sorted()
                && a.nodes.sorted { $0.lexicographicallyPrecedes($1) } == b.nodes.sorted { $0.lexicographicallyPrecedes($1) }
                && a.paragraphsAndFormatting == b.paragraphsAndFormatting
        }
    }

    private static func fingerprint(_ doc: Document) -> Fingerprint {
        var f = Fingerprint()
        var stack: [Node] = [doc]
        while let node = stack.popLast() {
            if let text = node as? TextNode {
                f.text.append(contentsOf: text.getWholeText().unicodeScalars.map(\.value))
            } else if let data = node as? DataNode {
                f.nodes.append(["#data", data.getWholeData()])
            } else if let comment = node as? Comment {
                f.nodes.append(["#comment", comment.getData()])
            } else if let el = node as? Element {
                let entry = [el.tagName()] + (el.getAttributes()?.asList() ?? []).flatMap { [$0.getKey(), $0.getValue()] }
                if el.tagName() == "p" || formattingTags.contains(el.tagName()) {
                    // Without attributes: an added empty p, or a formatting element SwiftSoup's
                    // reconstruction / adoption agency reopened without copying its attributes.
                    if entry.count > 1 { f.paragraphsAndFormatting.insert(entry) }
                } else {
                    f.nodes.append(entry)
                }
            }
            stack.append(contentsOf: node.getChildNodes().reversed())
        }
        return f
    }

    /// Jsoup `inButtonScope("p")` at the moment the `hr` was inserted: a `p` among its ancestors
    /// before any boundary (`TagsSearchInScope` + `button`). Jsoup's `inSpecificScope` looks only at
    /// HTML-namespace elements, so SVG/MathML ancestors are passed over.
    /// Returns that `p`, or nil.
    private static func paragraphInButtonScope(_ hr: Element) -> Element? {
        var p = hr.parent()
        while let e = p {
            if namespace(e) == .html {
                let tag = e.tagName()
                if tag == "p" { return e }
                if buttonScopeBoundaries.contains(tag) { return nil }
            }
            p = e.parent()
        }
        return nil
    }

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
    static func text(_ el: Element) -> String {
        var accum = TextAccumulator()
        // NodeTraversor.traverse: depth-first, head on the way down, tail on the way up.
        var stack: [(node: Node, children: [Node], next: Int)] = [(el, el.getChildNodes(), 0)]
        accum.head(el)
        while let top = stack.last {
            if top.next < top.children.count {
                stack[stack.count - 1].next += 1
                let child = top.children[top.next]
                accum.head(child)
                stack.append((child, child.getChildNodes(), 0))
            } else {
                stack.removeLast()
                accum.tail(top.node)
            }
        }
        return String(accum.scalars).javaTrim()
    }

    /// `Element.ownText()`: the normalised text of the element's own text children, a `<br>` child
    /// read as a space.
    static func ownText(_ el: Element) -> String {
        var accum = String.UnicodeScalarView()
        for child in el.getChildNodes() {
            if let text = child as? TextNode {
                appendNormalisedText(&accum, text)
            } else if let br = child as? Element, br.tagName() == "br", !lastCharIsWhitespace(accum) {
                accum.append(" ")
            }
        }
        return String(accum).javaTrim()
    }

    // ── Jsoup internals ──

    /// `Element.TextAccumulator`.
    private struct TextAccumulator {
        var scalars = String.UnicodeScalarView()

        mutating func head(_ node: Node) {
            if let text = node as? TextNode {
                appendNormalisedText(&scalars, text)
            } else if let el = node as? Element {
                if !scalars.isEmpty, isBlock(el) || el.tagName() == "br", !lastCharIsWhitespace(scalars) {
                    scalars.append(" ")
                }
            }
        }

        mutating func tail(_ node: Node) {
            guard let el = node as? Element, isBlock(el) else { return }
            let next = el.nextSibling()
            let inlineNext = next is TextNode || (next as? Element).map { !formatAsBlock($0) } == true
            if inlineNext, !lastCharIsWhitespace(scalars) { scalars.append(" ") }
        }
    }

    private static func appendNormalisedText(_ accum: inout String.UnicodeScalarView, _ text: TextNode) {
        let whole = text.getWholeText()
        if preserveWhitespace(text.parent()) {
            accum.append(contentsOf: whole.unicodeScalars)
        } else {
            appendNormalisedWhitespace(&accum, whole, stripLeading: lastCharIsWhitespace(accum))
        }
    }

    /// `StringUtil.appendNormalisedWhitespace`.
    private static func appendNormalisedWhitespace(_ accum: inout String.UnicodeScalarView, _ string: String, stripLeading: Bool) {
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

    /// `TextNode.lastCharIsWhitespace`: the last character is a plain space.
    private static func lastCharIsWhitespace(_ accum: String.UnicodeScalarView) -> Bool {
        accum.last == " "
    }

    /// `Element.preserveWhitespace`: the element or one of its 5 nearest ancestors preserves
    /// whitespace.
    private static func preserveWhitespace(_ node: Node?) -> Bool {
        guard var el = node as? Element else { return false }
        var i = 0
        repeat {
            if tag(el).preserveWhitespace { return true }
            guard let parent = el.parent() else { return false }
            el = parent
            i += 1
        } while i < 6
        return false
    }

    private static func isBlock(_ el: Element) -> Bool { tag(el).isBlock }

    private static func formatAsBlock(_ el: Element) -> Bool { tag(el).formatAsBlock }

    /// Jsoup's `Tag` of `el`. Jsoup registers each tag in one namespace (`svg`, `text` in SVG;
    /// `math`, `mi`, `mn`, `mo`, `msup`, `mtext` in MathML; every other known tag in HTML) and a
    /// name met in another namespace is an unknown tag: not block, `formatAsBlock`, no whitespace
    /// preservation (jshell: `Tag.valueOf("p", svg)`, `Tag.valueOf("text", html)`).
    private static func tag(_ el: Element) -> (isBlock: Bool, formatAsBlock: Bool, preserveWhitespace: Bool) {
        let name = el.tagName()
        let known = switch namespace(el) {
        case .html: knownTags.contains(name) && !svgTags.contains(name) && !mathMLTags.contains(name)
        case .svg: svgTags.contains(name)
        case .mathml: mathMLTags.contains(name)
        }
        guard known else { return (false, true, false) }
        return (blockTags.contains(name), formatAsBlockTags.contains(name), preserveWhitespaceTags.contains(name))
    }

    private static let svgTags: Set<String> = ["svg", "text"]
    private static let mathMLTags: Set<String> = ["math", "mi", "mn", "mo", "msup", "mtext"]

    /// Whether Jsoup would have put `el` in the SVG or MathML namespace (SwiftSoup has none): `svg` /
    /// `math` start foreign content; a child of a foreign element stays foreign unless that parent
    /// is an integration point (`foreignObject`, `desc`, `title`; `mi`, `mo`, `mn`, `ms`, `mtext`)
    /// or the child is an HTML breakout tag. Checked against Jsoup on `<svg><g><image/>` (image),
    /// `<svg><h2><image/>` (img), `<svg><desc><image/>` (img), `<math><mi><image/>` (img).
    private static func isForeign(_ el: Element) -> Bool { namespace(el) != .html }

    private enum Namespace { case html, svg, mathml }

    private static func namespace(_ el: Element) -> Namespace {
        let tag = el.tagName()
        if let parent = el.parent() {
            let parentNamespace = namespace(parent)
            let integration = switch parentNamespace {
            case .html: true
            case .svg: svgIntegrationPoints.contains(parent.tagName())
            case .mathml: mathMLIntegrationPoints.contains(parent.tagName())
            }
            if !integration { return foreignBreakoutTags.contains(tag) ? .html : parentNamespace }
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

    // Jsoup 1.17.2's tag table, read from `Tag.Tags` with reflection (see the task-3 report).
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

extension String {
    /// Java `String.trim()`: strips leading and trailing characters up to U+0020.
    func javaTrim() -> String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { $0.value > 0x20 }) else { return "" }
        let last = scalars.lastIndex(where: { $0.value > 0x20 })!
        return String(scalars[first...last])
    }
}
