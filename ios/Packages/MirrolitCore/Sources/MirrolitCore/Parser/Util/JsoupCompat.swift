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
/// - `body()`: SwiftSoup returns the first `body` anywhere; Jsoup the `html` element's `body` or
///   `frameset` child.
///
/// Not reproduced: a CDATA section (SwiftSoup merges it into the surrounding text, Jsoup keeps a
/// `CDataNode` whose whitespace `text()` does not collapse), and a `&#10;` right after `<pre>`
/// (Jsoup keeps it, the repair here drops it like a literal line feed).
enum JsoupCompat {

    /// `Jsoup.parse(html)`, with the tree repaired to Jsoup's shape (see the type comment).
    static func parse(_ html: String) throws -> Document {
        // SwiftSoup.parse switches to its XML parser when the input starts with `<?xml` (every EPUB
        // chapter does); Jsoup.parse is always the HTML parser.
        let doc = try SwiftSoup.parseHTML(html)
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
        // SwiftSoup keeps the line feed right after <pre>/<listing>; Jsoup's tree builder drops it.
        for el in try doc.select("pre, listing").array() {
            guard let first = el.getChildNodes().first as? TextNode else { continue }
            let whole = first.getWholeText()
            if whole.unicodeScalars.first == "\n" {
                first.text(String(whole.unicodeScalars.dropFirst()))
            }
        }
        return doc
    }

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
    /// (consumed). U+FFFE, an unpaired low surrogate and a high surrogate whose next unit is not a
    /// low one (both units consumed) are each one U+FFFD; so are bytes left over at the end.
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
            if c == 0xFFFE {
                out.append("\u{FFFD}"); i += 2
            } else if UTF16.isLeadSurrogate(c) {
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
            if preserveWhitespaceTags.contains(el.tagName()) { return true }
            guard let parent = el.parent() else { return false }
            el = parent
            i += 1
        } while i < 6
        return false
    }

    private static func isBlock(_ el: Element) -> Bool { blockTags.contains(el.tagName()) }

    /// `Tag.formatAsBlock`; a tag Jsoup does not know is created with `formatAsBlock = true`.
    private static func formatAsBlock(_ el: Element) -> Bool {
        let name = el.tagName()
        return formatAsBlockTags.contains(name) || !knownTags.contains(name)
    }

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
