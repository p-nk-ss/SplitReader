import Foundation

/// A port of `Fb2DocumentBuilder.kt`: pure FB2 event -> `Fb2Document` builder. An element-name stack
/// (context = "am I inside <epigraph>/<coverpage>/<binary>…") plus a section-frame stack (each leaf
/// <section> becomes a chapter).
///
/// `maxBytes` bounds the total TEXT this builder will ever accumulate — summed across every
/// paragraph, title and the annotation, for the whole book. It is counted in BYTES of UTF-16 (each
/// Kotlin char counts 2 bytes), as on Android. Throws `BookTooLargeException` the moment the total is
/// crossed, before appending the text that crossed it.
///
/// `<binary>` images (base64) do NOT count against `maxBytes`; every `<binary>`, wanted or not, has
/// its own cap, `maxBinaryBytes`. Only a WANTED binary (the cover and/or referenced by an `<image>`)
/// accumulates its base64; at its `</binary>` it is decoded and handed to `writeBinary` (id, decoded
/// bytes, whether this call is for the cover role) -- once per role when one id is both. Only the
/// returned key (a saved path, or nil) is kept, in `coverPath` / `Fb2Document.binaries`.
///
/// Every name and id is compared exactly (scalar by scalar), as Kotlin compares strings.
public final class Fb2DocumentBuilder {

    private let maxBytes: Int64
    private let maxBinaryBytes: Int64
    private let writeBinary: (_ id: String, _ bytes: Data, _ isCover: Bool) -> String?

    /// Kotlin's defaults are fractions of the heap; here of `ParserEnvironment`'s default memory limit.
    public init(
        maxBytes: Int64 = effectiveMaxDecompressed(maxMemory: ParserEnvironment.defaultMemoryLimit(physicalMemory: ProcessInfo.processInfo.physicalMemory)),
        maxBinaryBytes: Int64 = effectiveMaxBinaryBytes(maxMemory: ParserEnvironment.defaultMemoryLimit(physicalMemory: ProcessInfo.processInfo.physicalMemory)),
        writeBinary: @escaping (_ id: String, _ bytes: Data, _ isCover: Bool) -> String? = { _, _, _ in nil }
    ) {
        self.maxBytes = maxBytes
        self.maxBinaryBytes = maxBinaryBytes
        self.writeBinary = writeBinary
    }

    private var title = "Unknown Title"
    private var firstName = ""
    private var lastName = ""
    private var annotation = ""

    private var chapters: [Fb2ChapterData] = []
    private var chapterIndex = 0

    private var elementStack: [ExactKey] = []
    private var sectionStack: [SectionFrame] = []
    private var text = ""

    private var preambleParagraphs: [String] = []
    private var preambleFlushed = false

    private var coverBinaryId: ExactKey?
    private var coverPath: String?
    private var referencedImageIds: Set<ExactKey> = []
    private var binaryText: [ExactKey: String] = [:]   // accumulates one binary's base64 at a time
    private var savedBinaries = ExactNameMap<String>()  // inline-image id -> writeBinary's returned key
    private var insideBinary = false   // true for EVERY <binary>, wanted or not -- its per-binary cap always applies
    private var currentBinaryId: ExactKey?  // non-nil only for a WANTED binary (cover and/or referenced)
    private var currentBinaryBytes: Int64 = 0

    private var totalBytes: Int64 = 0

    /// Swift only (final review C4): the bytes (2 per UTF-16 unit) of every string made from the
    /// text buffer (`flush`: paragraphs, titles, names) and of every chapter-title prefix (the
    /// ancestor sections' titles, repeated in each chapter), bounded by `maxBytes` apart from the
    /// text count. The buffer is not reset where a text leaf ends (as in Kotlin), so nested leaves —
    /// `<p>`×2,000, one long text, `</p>`×2,000 — each copy all of it: without this the 1 MB book
    /// took 1.3 GB. Where leaves do not nest, every text char is flushed once, so a book whose text
    /// is within `maxBytes` gets the same paragraphs (unless its prefixes alone add up past it).
    private var madeBytes: Int64 = 0

    private func countMade(_ s: String) throws {
        madeBytes += Int64(s.utf16Length) * 2 // UTF-16 in memory
        if madeBytes > maxBytes { throw BookTooLargeException(message: "Book is too large to open safely.") }
    }

    public func accept(_ event: Fb2Event) throws {
        switch event {
        case let .start(name, href, id): onStart(name: ExactKey(name), href: href, id: id)
        case let .text(t): try onText(t)
        case let .end(name): try onEnd(ExactKey(name))
        }
    }

    /// How often each name is on `elementStack`, and how many of them are TEXT_LEAVES: Kotlin's
    /// `elementStack.contains(name)` / `elementStack.any { it in TEXT_LEAVES }` without walking the
    /// stack on every event (10 000 nested elements made that quadratic: 19 s).
    private var onStack: [ExactKey: Int] = [:]
    private var textLeavesOnStack = 0

    private func inside(_ name: ExactKey) -> Bool { onStack[name, default: 0] > 0 }

    private func push(_ name: ExactKey) {
        elementStack.append(name)
        onStack[name, default: 0] += 1
        if Self.TEXT_LEAVES.contains(name) { textLeavesOnStack += 1 }
    }

    private func pop() {
        let name = elementStack.removeLast()
        onStack[name, default: 0] -= 1
        if Self.TEXT_LEAVES.contains(name) { textLeavesOnStack -= 1 }
    }

    private func onStart(name: ExactKey, href: String?, id: String?) {
        // A <p>/<v> inside a <title> is transparent — its text feeds the title, so don't reset here.
        if Self.TEXT_LEAVES.contains(name) && !inside(Self.TITLE) { text = "" }
        switch name {
        case Self.IMAGE:
            if let id = href, !id.isEmpty {
                let key = ExactKey(id)
                if inside(Self.COVERPAGE) {
                    if coverBinaryId == nil { coverBinaryId = key }
                } else if let frame = top() {
                    frame.imageRefs.append(Fb2ImageRef(anchor: frame.directParagraphs.count, id: id))
                    referencedImageIds.insert(key)
                }
            }
        case Self.BINARY:
            insideBinary = true
            currentBinaryBytes = 0
            if let id, coverBinaryId == ExactKey(id) || referencedImageIds.contains(ExactKey(id)) {
                let key = ExactKey(id)
                if binaryText[key] == nil { binaryText[key] = "" }
                currentBinaryId = key
            } else {
                currentBinaryId = nil
            }
        case Self.SECTION:
            if inside(Self.BODY) { sectionStack.append(SectionFrame(index: chapterIndex)) }
        default:
            break
        }
        push(name)
    }

    private func onText(_ t: String) throws {
        if insideBinary {
            // Binary (base64 image) text has its own, separate cap -- it never counts against the
            // book's text budget, whether this binary is wanted (cover/referenced) or not.
            currentBinaryBytes += Int64(t.utf16Length) * 2 // UTF-16 in memory
            if currentBinaryBytes > maxBinaryBytes { throw BookTooLargeException(message: "Book is too large to open safely.") }
            if let id = currentBinaryId { binaryText[id]?.append(t) } // only a wanted binary accumulates its base64
            return
        }
        totalBytes += Int64(t.utf16Length) * 2 // UTF-16 in memory
        if totalBytes > maxBytes { throw BookTooLargeException(message: "Book is too large to open safely.") }
        if inside(Self.ANNOTATION) {
            annotation.append(t)
            annotation.append(" ")
        } else if textLeavesOnStack > 0 {
            text.append(t)
        }
    }

    private func onEnd(_ name: ExactKey) throws {
        if elementStack.last == name { pop() }
        switch name {
        case Self.BOOK_TITLE: title = try flush()
        case Self.FIRST_NAME: firstName = try flush()
        case Self.LAST_NAME: lastName = try flush()
        case Self.TEXT_AUTHOR:
            let v = try flush()
            // Routed like the epigraph's text, so a body-level epigraph keeps its author too.
            if !v.kotlinIsBlank && inside(Self.EPIGRAPH) { addParagraph(v) }
        case Self.TITLE:
            let v = try flush()
            if elementStack.last == Self.SECTION {
                if let frame = top() {
                    frame.title = v.kotlinIsBlank ? frame.title : v
                    topTitleChanged()
                }
            } else if !v.kotlinIsBlank && top() != nil {
                addParagraph(v)   // poem/other title -> paragraph (don't lose it)
            }
        case Self.P, Self.V, Self.SUBTITLE:
            // Inside a <title> these are transparent: their text already fed the title buffer.
            if !inside(Self.TITLE) {
                let v = try flush()
                if !v.kotlinIsBlank { addParagraph(v) }
            }
        case Self.BINARY: finishBinary()
        case Self.SECTION: try emitSection()
        default: break
        }
    }

    /// Decodes the just-finished `<binary>`'s accumulated base64 and hands the bytes to
    /// `writeBinary` immediately -- so only one binary's bytes are ever in memory at a time. When the
    /// same id is both the cover AND referenced inline, `writeBinary` is called twice (once per role).
    private func finishBinary() {
        insideBinary = false
        guard let id = currentBinaryId else { return }
        currentBinaryId = nil
        let base64 = binaryText.removeValue(forKey: id) ?? ""
        guard let bytes = decodeBase64(base64) else { return }
        if id == coverBinaryId, let path = writeBinary(id.string, bytes, true) { coverPath = path }
        if referencedImageIds.contains(id), let path = writeBinary(id.string, bytes, false) { savedBinaries.updateValue(path, forKey: id.string) }
    }

    /// Kotlin `raw.replace(Regex("\\s"), "")` (Java `\s`: ASCII whitespace), then
    /// `java.util.Base64.getDecoder().decode` with any exception as nil.
    private func decodeBase64(_ raw: String) -> Data? {
        // On UTF-8 bytes: the six ASCII whitespace bytes never occur inside a multi-byte character.
        var cleaned = [UInt8]()
        cleaned.reserveCapacity(raw.utf8.count)
        for b in raw.utf8 where !(b == 0x20 || (0x09...0x0D).contains(b)) { cleaned.append(b) }
        if cleaned.isEmpty { return nil }
        return javaBase64Decode(cleaned)
    }

    private func flush() throws -> String {
        let value = text.kotlinTrim()
        try countMade(value)
        return value
    }

    /// Routes a paragraph to preamble / section epigraph / section body by current context.
    private func addParagraph(_ value: String) {
        if inside(Self.EPIGRAPH) && sectionStack.isEmpty {
            // Preamble epigraph: FB2 places <epigraph> only in <body>/<section>, so "no open section" => body-level.
            preambleParagraphs.append(value)
        } else if inside(Self.EPIGRAPH) {
            top()?.epigraphParagraphs.append(value)
        } else {
            top()?.directParagraphs.append(value)
        }
    }

    private func emitSection() throws {
        guard let frame = sectionStack.popLast() else { return }
        // The prefixes that included the popped frame are stale (a new frame may take its place).
        if prefixes.count > sectionStack.count + 1 { prefixes.removeLast(prefixes.count - sectionStack.count - 1) }
        if frame.directParagraphs.isEmpty { return }   // wrapper section: children already emitted
        // The body-level (preamble) epigraph opens the first chapter, before the section's own
        // epigraph, and is counted in epigraphCount too: chapter = preamble + epigraph + body.
        let preamble: [String]
        if !preambleFlushed && !preambleParagraphs.isEmpty {
            preambleFlushed = true
            preamble = preambleParagraphs
            preambleParagraphs.removeAll()
        } else {
            preamble = []
        }
        let epigraph = preamble + frame.epigraphParagraphs
        let allParagraphs = epigraph + frame.directParagraphs
        // Only the prefix is new text: the frame's own title is a flushed string, counted then.
        let prefix = titlePrefix()
        try countMade(prefix)
        let chapterTitle = prefix + frame.title
        chapters.append(Fb2ChapterData(
            index: chapterIndex,
            title: chapterTitle,
            paragraphs: allParagraphs,
            epigraphCount: epigraph.count,
            // Image anchors count body paragraphs; everything before the body shifts them.
            imageRefs: frame.imageRefs.map { Fb2ImageRef(anchor: epigraph.count + $0.anchor, id: $0.id) }
        ))
        chapterIndex += 1
    }

    /// Kotlin's `sectionStack.filter { it.title != "Chapter ${it.index + 1}" }.joinToString("") {
    /// "${it.title} · " }`, kept per stack depth instead of rebuilt for every chapter (a chapter
    /// inside thousands of open sections walked them all, once per chapter): `prefixes[k]` is the
    /// prefix of `sectionStack[0..<k]`, for k up to the stack's count. Only the top frame's title
    /// ever changes, which drops the prefixes that include it; a pop drops those of the popped frame.
    private var prefixes: [String] = [""]

    private func titlePrefix() -> String {
        let n = sectionStack.count
        while prefixes.count <= n {
            let k = prefixes.count - 1
            let frame = sectionStack[k]
            let part = scalarsEqual(frame.title, "Chapter \(frame.index + 1)") ? "" : "\(frame.title) · "
            prefixes.append(prefixes[k] + part)
        }
        return prefixes[n]
    }

    /// A title was set on the top frame: the prefixes that include it are stale.
    private func topTitleChanged() {
        let top = sectionStack.count - 1
        if prefixes.count > top + 1 { prefixes.removeLast(prefixes.count - top - 1) }
    }

    public func finish() -> Fb2Document {
        let joined = "\(firstName) \(lastName)".kotlinTrim()
        let author = joined.kotlinIsBlank ? "Unknown Author" : joined
        return Fb2Document(
            title: title,
            author: author,
            annotation: annotation,
            chapters: chapters,
            coverBinaryId: coverBinaryId?.string,
            coverPath: coverPath,
            binaries: savedBinaries
        )
    }

    private func top() -> SectionFrame? { sectionStack.last }

    private final class SectionFrame {
        let index: Int
        var title: String
        var directParagraphs: [String] = []
        var epigraphParagraphs: [String] = []
        var imageRefs: [Fb2ImageRef] = []

        init(index: Int) {
            self.index = index
            self.title = "Chapter \(index + 1)"
        }
    }

    private static let IMAGE = ExactKey("image")
    private static let BINARY = ExactKey("binary")
    private static let SECTION = ExactKey("section")
    private static let BODY = ExactKey("body")
    private static let COVERPAGE = ExactKey("coverpage")
    private static let ANNOTATION = ExactKey("annotation")
    private static let EPIGRAPH = ExactKey("epigraph")
    private static let TITLE = ExactKey("title")
    private static let BOOK_TITLE = ExactKey("book-title")
    private static let FIRST_NAME = ExactKey("first-name")
    private static let LAST_NAME = ExactKey("last-name")
    private static let TEXT_AUTHOR = ExactKey("text-author")
    private static let P = ExactKey("p")
    private static let V = ExactKey("v")
    private static let SUBTITLE = ExactKey("subtitle")

    private static let TEXT_LEAVES: Set<ExactKey> = [P, V, SUBTITLE, TITLE, TEXT_AUTHOR, BOOK_TITLE, FIRST_NAME, LAST_NAME]
}
