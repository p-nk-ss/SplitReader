import Foundation

/// Keeps a book's markup inside the memory budget its text already counts against
/// (`effectiveMaxDecompressed`). The size of the text does not bound what is built from it: `<p>a</p>`
/// is 8 bytes and many times that in memory, so a book of a few KB that unpacks to 60 MB of it took
/// gigabytes. `held` is the text in memory, in bytes, and stays within `limit`; with what is there only
/// for a while -- a document's tree -- it may reach twice that.
///
/// Every size here is an estimate made before the thing itself is built, with the weights of
/// `MarkupBudget.kt` (measured with Jsoup), so that both platforms refuse the same shapes at the same
/// share of their budget. SwiftSoup's tree is heavier: two to three times its weight, eight for nested
/// formatting elements. Reading it makes an object of every attribute of an element whose names are asked
/// for (a picture without a `src`), or which has a name SwiftSoup has to trim: with 27 attributes each, 13
/// times the weight, and 16 when an `<hr>` in a `<p>` needs a second tree (measured on macOS in release).
/// So there is `trees` beside `limit`, iOS only: 1/64 of the device's memory, whose 16 times are a quarter
/// of it (`ParserEnvironment.defaultTreeLimit`), while the text keeps the 1/32 it had. There is no
/// OutOfMemoryError to catch here: this is the only guard.
///
/// The arithmetic saturates: sizes come from hostile files, and must be refused, not trap.
final class MarkupBudget {

    private let limit: Int64
    private let trees: Int64
    private var held: Int64
    /// The weight of the last document's tree.
    private var tree: Int64 = 0

    init(limit: Int64, trees: Int64 = .max, held: Int64) {
        self.limit = limit
        self.trees = trees
        self.held = held
    }

    /// Called before the tree of `document` is built. The tree is gone before the next one: it is not added up.
    func beforeTree(_ document: Data) throws { try beforeTree(weight: Self.markupWeight(document)) }

    func beforeTree(_ document: String) throws { try beforeTree(weight: Self.markupWeight(document.utf8)) }

    private func beforeTree(weight: Int64) throws {
        tree = weight
        try require(passing: weight)
    }

    /// Called before the tree of `html`, the last document, is built from its decoded text.
    func beforeReopening(_ html: String) throws {
        try require(passing: Self.plus(tree, ReopenedFormatting.weight(html, upTo: min(trees, Self.times(limit, 2)))))
    }

    /// Called before `text` is cut into chapters: each piece starts at a tag.
    func beforeSplit(_ text: String) throws {
        var tags: Int64 = 0
        for c in text.utf8 where c == UInt8(ascii: "<") { tags += 1 }
        try require(passing: Self.times(tags, Self.ITEM_WEIGHT))
    }

    /// `items` paragraphs and pictures that stay in memory until the book is complete.
    func keep(_ items: Int) throws {
        held = Self.plus(held, Self.times(Int64(items), Self.ITEM_WEIGHT))
        try require()
    }

    /// Called before the paragraphs of nested blockquotes are gathered: `items` paragraphs of `chars`
    /// characters in all that v25's rule, which decides whether there is a chapter, will read a second
    /// time and more while the tree is there. The chapter keeps each text once; the repeats are counted
    /// as if it kept them and gathered them twice, as it did: more than there is, never less.
    func beforeRepeats(items: Int64, chars: Int64) throws {
        let text = Self.times(chars, 2) // UTF-16, as on Android
        let paragraphs = Self.times(items, Self.ITEM_WEIGHT)
        held = Self.plus(held, text)
        try require(staying: paragraphs, passing: Self.plus(Self.plus(tree, text), paragraphs))
    }

    /// Called before the `runs`-th bare text of the last document is noted. (Android puts an element
    /// into the tree for each; nothing is put into it here, but the same books are refused.)
    func beforeBareText(_ runs: Int) throws {
        try require(passing: Self.plus(tree, Self.times(Int64(runs), Self.TAG_WEIGHT)))
    }

    /// `staying` is about to be held as well; `passing` is there for a while beside all that.
    private func require(staying: Int64 = 0, passing: Int64 = 0) throws {
        let text = Self.plus(held, staying)
        if text > limit || Self.plus(text, passing) > Self.times(limit, 2) || passing > trees {
            throw BookTooLargeException(message: "Book is too large to open safely.")
        }
    }

    static func plus(_ a: Int64, _ b: Int64) -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : sum // nothing here is negative
    }

    private static func times(_ a: Int64, _ b: Int64) -> Int64 {
        let (product, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow ? .max : product
    }

    /// Bytes per `<`, as measured on Android.
    static let TAG_WEIGHT: Int64 = 160

    /// Bytes per attribute separator, as measured on Android.
    static let ATTRIBUTE_WEIGHT: Int64 = 48

    /// Bytes a paragraph, a picture or a piece of a MOBI takes beside its text.
    static let ITEM_WEIGHT: Int64 = 64

    static func markupWeight(_ document: Data) -> Int64 {
        document.withUnsafeBytes { markupWeight($0) }
    }

    /// The memory the tree of a document (its UTF-8 or other ASCII-based bytes) will take beside its
    /// text: every `<` (a start tag, an end tag, a comment) and, inside tags, every whitespace, `/`, `"`
    /// and `'`, one of which precedes each attribute. "Inside a tag" is any stretch between two angle
    /// brackets but one that starts at `>` and ends at `<`; quotes are not followed, so none can hide
    /// what comes after it.
    static func markupWeight(_ document: some Sequence<UInt8>) -> Int64 {
        let open = UInt8(ascii: "<"), close = UInt8(ascii: ">")
        var tags: Int64 = 0
        var attributes: Int64 = 0
        var separators: Int64 = 0 // since the last angle bracket
        var last = close
        for c in document {
            switch c {
            case open, close:
                if last == open || c == close { attributes += separators }
                if c == open { tags += 1 }
                separators = 0
                last = c
            case 0x20, 0x0A, 0x0D, 0x09, 0x0C, UInt8(ascii: "/"), UInt8(ascii: "\""), UInt8(ascii: "'"):
                separators += 1
            default:
                break
            }
        }
        if last == open { attributes += separators }
        return plus(times(tags, TAG_WEIGHT), times(attributes, ATTRIBUTE_WEIGHT))
    }
}
