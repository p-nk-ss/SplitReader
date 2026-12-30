import Foundation

/// A port of `Fb2DocumentBuilder.kt`: pure FB2 event -> `Fb2Document` builder. An element-name stack
/// (context = "am I inside <epigraph>/<coverpage>/<binary>…") plus a section-frame stack.
///
/// A `<section>` is a chapter when it has a `<p>`, `<v>`, `<subtitle>` or inner title of its own, outside
/// its epigraph and annotation: that was the rule before anything else was read, and chapter numbers are
/// saved, so nothing else ever makes or unmakes one. What a section without such text holds (a part's
/// epigraph, a plate, a table, a title alone) waits as a `Passage`, as the epigraph and the pictures of
/// a `<body>` do, and opens the next chapter that ends in the same body, or closes that body's last one.
/// All of it stands where the book has it; only the epigraph a section or body begins with is told apart.
///
/// Kotlin also notes where versionCode 32 had each paragraph. iOS never had that version: only whether it
/// read anything of a passage is kept (`Passage.hasOld`), which decides where a body's epigraph goes.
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
final class Fb2DocumentBuilder {

    private let maxBytes: Int64
    private let maxBinaryBytes: Int64
    private let writeBinary: (_ id: String, _ bytes: Data, _ isCover: Bool) -> String?

    /// Kotlin's defaults are fractions of the heap; here of `ParserEnvironment`'s default memory limit.
    init(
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

    private var chapters: [ChapterParts] = []
    /// What waits for the next chapter, in the order of the book.
    private var waiting: [Passage] = []
    /// How often `waiting` was taken: a frame opened before the last time has nothing before it there
    /// (Kotlin sets `waitingBefore` of every open section to 0 instead).
    private var timesTaken = 0
    /// How many chapters there were when the current `<body>` began.
    private var chaptersBeforeBody = 0
    /// The current `<body>` has a name: notes or comments, where a title alone is an empty footnote's number.
    private var isBodyNamed = false
    /// What stands straight in the current `<body>`, since its last section.
    private var bodyPassage = Passage(owner: nil)

    private var elementStack: [ExactKey] = []
    private var sectionStack: [SectionFrame] = []
    private var sectionsSoFar = 0
    /// By the number of an open section: the chapters that opened with something of it.
    private var givenTo: [Int: [Int]] = [:]
    private var text = ""
    /// How much of `text` became the last paragraph, in UTF-8 bytes; nil when none of it did.
    private var readLength: Int?
    /// Text that stands in no paragraph, straight in a section, an epigraph, a poem…
    private var loose = ""
    /// The finished cells of the current table row, and the one being read.
    private var cells: [String] = []
    private var cell: String?

    /// versionCode 32 read the epigraph of a body too, but only the first there was.
    private var bodyEpigraphRead = false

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
    /// text buffer (`flush`, `unread`: paragraphs, titles, names) and of every chapter-title prefix (the
    /// ancestor sections' titles, repeated in each chapter), bounded by `maxBytes` apart from the
    /// text count. The buffer is not reset where a text leaf ends (as in Kotlin), so nested leaves
    /// with a letter after each — `<p>`×2,000, one long text, `</p>x`×2,000 — each copy all of it:
    /// without this the 1 MB book took 1.3 GB. Where leaves do not nest, every text char is flushed once, so a book whose text
    /// is within `maxBytes` gets the same paragraphs (unless its prefixes alone add up past it).
    private var madeBytes: Int64 = 0

    private func countMade(_ s: String) throws {
        madeBytes += Int64(s.utf16Length) * 2 // UTF-16 in memory
        if madeBytes > maxBytes { throw BookTooLargeException(message: "Book is too large to open safely.") }
    }

    func accept(_ event: Fb2Event) throws {
        switch event {
        case let .start(name, href, id, label): try onStart(ExactKey(name), href: href, id: id, label: label)
        case let .text(t): try onText(t)
        case let .end(name): try onEnd(ExactKey(name))
        }
    }

    /// How often each name is on `elementStack`, and how many of them are TEXT_LEAVES: Kotlin's
    /// `elementStack.contains(name)` / `elementStack.any { it in TEXT_LEAVES }` without walking the
    /// stack on every event (10 000 nested elements made that quadratic: 19 s).
    private var onStack: [ExactKey: Int] = [:]
    private var textLeavesOnStack = 0
    /// Where on `elementStack` each open `<epigraph>` is.
    private var epigraphsAt: [Int] = []

    private func inside(_ name: ExactKey) -> Bool { onStack[name, default: 0] > 0 }

    private func push(_ name: ExactKey) {
        if name == Self.EPIGRAPH { epigraphsAt.append(elementStack.count) }
        elementStack.append(name)
        onStack[name, default: 0] += 1
        if Self.TEXT_LEAVES.contains(name) { textLeavesOnStack += 1 }
    }

    private func pop() {
        let name = elementStack.removeLast()
        if name == Self.EPIGRAPH { epigraphsAt.removeLast() }
        onStack[name, default: 0] -= 1
        if Self.TEXT_LEAVES.contains(name) { textLeavesOnStack -= 1 }
    }

    private var isInText: Bool { textLeavesOnStack > 0 }

    private func onStart(_ name: ExactKey, href: String?, id: String?, label: String?) throws {
        if !Self.INLINE.contains(name) { try endLoose() }
        // A <p>/<v> inside a <title> is transparent — its text feeds the title, so don't reset here.
        // So is a <date> inside any text.
        if Self.TEXT_LEAVES.contains(name) && !inside(Self.TITLE) && !(name == Self.DATE && isInText) {
            try endRow() // paragraphs in a cell are read by themselves, after what stands before them
            if isInText { try addUnread() }
            text = ""
            readLength = nil
        }
        switch name {
        case Self.IMAGE:
            guard let id = href, !id.isEmpty else { break }
            if inside(Self.COVERPAGE) {
                if coverBinaryId == nil { coverBinaryId = ExactKey(id) }
            } else if inside(Self.BODY) {
                if let frame = top() { takeIn(frame) }
                (top()?.passage ?? bodyPassage).addImage(id)
                referencedImageIds.insert(ExactKey(id))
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
        case Self.BODY:
            chaptersBeforeBody = chapters.count
            isBodyNamed = !(label?.kotlinIsBlank ?? true)
        case Self.SECTION:
            if inside(Self.BODY) {
                if let frame = top() { handOver(frame) } else { handOverBody() }
                sectionsSoFar += 1
                sectionStack.append(SectionFrame(
                    number: sectionsSoFar, chaptersBefore: chapters.count, waitingBefore: waiting.count, timesTaken: timesTaken
                ))
            }
        case Self.TR:
            try endRow()
        case Self.TD, Self.TH:
            endCell()
            cell = ""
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
        try count(t.utf16Length)
        if sectionStack.isEmpty && inside(Self.ANNOTATION) {
            // The book's own annotation is its description; a section's is text of the section.
            annotation.append(t)
            annotation.append(" ")
        } else if isInText {
            text.append(t)
        } else if cell != nil {
            cell?.append(t)
        } else if inside(Self.BODY) {
            loose.append(t)
        }
    }

    /// Counts `chars` more UTF-16 units of text.
    private func count(_ chars: Int) throws {
        totalBytes += Int64(chars) * 2 // UTF-16 in memory
        if totalBytes > maxBytes { throw BookTooLargeException(message: "Book is too large to open safely.") }
    }

    private func onEnd(_ name: ExactKey) throws {
        if !Self.INLINE.contains(name) { try endLoose() }
        if elementStack.last == name { pop() }
        switch name {
        case Self.BOOK_TITLE: title = try flush()
        case Self.FIRST_NAME: firstName = try flush()
        case Self.LAST_NAME: lastName = try flush()
        case Self.TEXT_AUTHOR:
            // In an epigraph routed like its text, so a body-level epigraph keeps its author too. Else
            // the line under a letter or a poem; a <p> in it has been read already.
            if inside(Self.EPIGRAPH) { try endText() } else { try addUnread() }
        case Self.DATE:
            if !isInText { try addUnread() }
        case Self.TITLE:
            let v = try flush()
            if v.kotlinIsBlank { break }
            if elementStack.last == Self.SECTION {
                if let frame = top() {
                    frame.ownTitle = v
                    topTitleChanged()
                }
            } else if elementStack.last != Self.BODY {
                addParagraph(v, isNew: top() == nil)   // poem/other title -> paragraph (don't lose it)
            }
        case Self.P, Self.V, Self.SUBTITLE:
            // Inside a <title> these are transparent: their text already fed the title buffer.
            if !inside(Self.TITLE) { try endText() }
        case Self.TD, Self.TH: endCell()
        case Self.TR, Self.TABLE: try endRow()
        case Self.BINARY: finishBinary()
        case Self.SECTION: try endSection()
        // The next body (the notes) is another text: what is left does not open it.
        case Self.BODY:
            handOverBody()
            if chapters.count > chaptersBeforeBody { closeLastChapter() }
        default: break
        }
    }

    /// A paragraph ends. One around another has no text of its own when nothing came after that.
    private func endText() throws {
        if text.utf8.count == readLength { return }
        let v = try flush()
        if v.kotlinIsBlank { return }
        addParagraph(v)
        readLength = text.utf8.count
    }

    /// What the current text has that no paragraph has got becomes one, of a kind that is new.
    private func addUnread() throws {
        let from = text.utf8.index(text.startIndex, offsetBy: readLength ?? 0)
        let v = String(text[from...]).kotlinTrim()
        try countMade(v)
        if !v.kotlinIsBlank { addParagraph(v, isNew: true) }
    }

    private func endLoose() throws {
        if loose.isEmpty { return }
        let v = loose.kotlinTrim()
        loose = ""
        if v.isEmpty { return }
        try endRow()
        addParagraph(v, isNew: true)
    }

    private func endCell() {
        if let v = cell?.kotlinTrim(), !v.isEmpty { cells.append(v) }
        cell = nil
    }

    /// The cells read so far become one paragraph, joined as `HtmlChapterExtractor`'s rows are.
    private func endRow() throws {
        let inCell = cell != nil
        endCell()
        if inCell { cell = "" }
        if cells.isEmpty { return }
        try count((cells.count - 1) * Self.CELL_SEPARATOR.utf16Length)
        addParagraph(cells.joined(separator: Self.CELL_SEPARATOR), isNew: true)
        cells.removeAll()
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

    /// Puts a paragraph into the epigraph or the text of the section, or of the `<body>` itself. In a
    /// section's text it makes the section a chapter, unless versionCode 32 did not read it: a kind of
    /// text that `isNew`, or anything in a section's annotation. The epigraph of a poem stays in the poem.
    private func addParagraph(_ value: String, isNew: Bool = false) {
        let frame = top()
        if frame == nil && !inside(Self.BODY) { return }
        let inAnnotation = inside(Self.ANNOTATION)
        let epigraphAt = inAnnotation ? nil : epigraphsAt.first
        let isOpening = epigraphAt.map { $0 > 0 && [Self.SECTION, Self.BODY].contains(elementStack[$0 - 1]) } ?? false
        if let frame {
            if !isNew && !inAnnotation && epigraphAt == nil { becomeChapter(frame) }
            takeIn(frame)
        }
        let wasRead = !isNew && !inAnnotation && (frame != nil || epigraphAt != nil)
        (frame?.passage ?? bodyPassage).add(value, isOpening: isOpening, isOld: wasRead)
    }

    /// Before a section, or the end of the body: what stands straight in the body waits for the next chapter.
    private func handOverBody() {
        if bodyPassage.isEmpty { return }
        waiting.append(bodyPassage)
        bodyPassage = Passage(owner: nil)
    }

    /// Before a section inside `frame` begins: what a wrapper holds so far opens the first chapter in there.
    private func handOver(_ frame: SectionFrame) {
        if frame.isChapter || frame.passage.isEmpty { return }
        waiting.append(frame.passage)
        frame.passage = Passage(owner: frame.number)
    }

    /// How many of the passages waiting now came before `frame`.
    private func waitingBefore(_ frame: SectionFrame) -> Int { frame.timesTaken == timesTaken ? frame.waitingBefore : 0 }

    /// Before anything more is read straight in `frame`: what the sections inside it left waiting stands
    /// between what it holds and that, in `frame` itself. (What it handed over is among the waiting.)
    private func takeIn(_ frame: SectionFrame) {
        let from = waitingBefore(frame)
        if waiting.count == from { return }
        for passage in waiting[from...] { frame.passage.append(passage) }
        waiting.removeSubrange(from...)
    }

    /// `frame` turns out to have text of its own: it takes back what it gave to the chapters inside it.
    private func becomeChapter(_ frame: SectionFrame) {
        if frame.isChapter { return }
        frame.isChapter = true
        guard let chaptersWithIt = givenTo.removeValue(forKey: frame.number) else { return }
        let passage = Passage(owner: frame.number)
        for index in chaptersWithIt {
            for given in chapters[index].opening where given.owner == frame.number { passage.append(given) }
            chapters[index].opening.removeAll { $0.owner == frame.number }
        }
        passage.append(frame.passage)
        frame.passage = passage
    }

    /// The passages that wait, which now have their chapter.
    private func takeWaiting() -> [Passage] {
        defer { waiting.removeAll() }
        timesTaken += 1
        return waiting
    }

    private func endSection() throws {
        guard let frame = sectionStack.popLast() else { return }
        // The prefixes that included the popped frame are stale (a new frame may take its place).
        if prefixes.count > sectionStack.count + 1 { prefixes.removeLast(prefixes.count - sectionStack.count - 1) }
        givenTo.removeValue(forKey: frame.number)
        if !frame.isChapter {
            if !frame.passage.isEmpty { waiting.append(frame.passage) }
            // With a chapter inside, the title is in that chapter's.
            let before = waitingBefore(frame)
            if let title = frame.ownTitle, chapters.count == frame.chaptersBefore, waiting.count > before || !isBodyNamed {
                let passage = Passage(owner: nil)
                passage.add(title, isOpening: false, isOld: false)
                waiting.insert(passage, at: before)
            }
            return
        }
        takeIn(frame)
        // Only the prefix is new text: the frame's own title is a flushed string, counted then.
        let prefix = titlePrefix()
        try countMade(prefix)
        let opening = takeWaiting()
        // What an open section gave: it may still take it back.
        for owner in Set(opening.compactMap(\.owner)) { givenTo[owner, default: []].append(chapters.count) }
        if opening.contains(where: isUnreadEpigraph) { bodyEpigraphRead = true }
        chapters.append(ChapterParts(title: prefix + (frame.ownTitle ?? defaultTitle(frame.chaptersBefore)), opening: opening, section: frame.passage))
    }

    /// The epigraph of a body, which versionCode 32 kept for the next chapter, whatever body that is in.
    private func isUnreadEpigraph(_ passage: Passage) -> Bool { !bodyEpigraphRead && passage.owner == nil && passage.hasOld }

    private func closeLastChapter() {
        let left = takeWaiting()
        chapters[chapters.count - 1].closing += left.filter { !isUnreadEpigraph($0) }
        waiting += left.filter(isUnreadEpigraph)
    }

    /// Kotlin's `sectionStack.mapNotNull { it.ownTitle?.takeIf { t -> t != defaultTitle(it.chaptersBefore) } }
    /// .joinToString("") { "$it · " }`, kept per stack depth instead of rebuilt for every chapter (a chapter
    /// inside thousands of open sections walked them all, once per chapter): `prefixes[k]` is the
    /// prefix of `sectionStack[0..<k]`, for k up to the stack's count. Only the top frame's title
    /// ever changes, which drops the prefixes that include it; a pop drops those of the popped frame.
    private var prefixes: [String] = [""]

    private func titlePrefix() -> String {
        let n = sectionStack.count
        while prefixes.count <= n {
            let k = prefixes.count - 1
            let frame = sectionStack[k]
            let part = frame.ownTitle.map { scalarsEqual($0, defaultTitle(frame.chaptersBefore)) ? "" : "\($0) · " } ?? ""
            prefixes.append(prefixes[k] + part)
        }
        return prefixes[n]
    }

    /// A title was set on the top frame: the prefixes that include it are stale.
    private func topTitleChanged() {
        let top = sectionStack.count - 1
        if prefixes.count > top + 1 { prefixes.removeLast(prefixes.count - top - 1) }
    }

    func finish() -> Fb2Document {
        if !chapters.isEmpty {
            chapters[chapters.count - 1].closing += takeWaiting()
        } else if waiting.contains(where: { !$0.images.isEmpty || ($0.owner != nil && !$0.isEmpty) }) {
            // A book of pictures and tables: one chapter, as of an EPUB of pictures. (Titles alone are no book.)
            chapters.append(ChapterParts(title: defaultTitle(0), opening: takeWaiting(), section: Passage(owner: nil)))
        }
        let joined = "\(firstName) \(lastName)".kotlinTrim()
        let author = joined.kotlinIsBlank ? "Unknown Author" : joined
        return Fb2Document(
            title: title,
            author: author,
            annotation: annotation,
            chapters: chapters.enumerated().map { $1.assembled($0) },
            coverBinaryId: coverBinaryId?.string,
            coverPath: coverPath,
            binaries: savedBinaries
        )
    }

    private func top() -> SectionFrame? { sectionStack.last }

    private func defaultTitle(_ index: Int) -> String { "Chapter \(index + 1)" }

    /// What stands straight in a section or a `<body>`, or in a stretch of it: the epigraph it begins
    /// with, then text with pictures. Or a title that waits.
    private final class Passage {
        /// The number of its section; nil for a `<body>` and a title that waits.
        let owner: Int?
        private(set) var epigraph: [String] = []
        private(set) var body: [String] = []
        /// Each before the paragraph it is numbered by, those of the `epigraph` counted first.
        private(set) var images: [Fb2ImageRef] = []
        /// versionCode 32 read a paragraph of it.
        private(set) var hasOld = false

        init(owner: Int?) { self.owner = owner }

        func addImage(_ id: String) { images.append(Fb2ImageRef(anchor: count, id: id)) }

        /// An `isOpening` one that comes after other text stays there.
        func add(_ text: String, isOpening: Bool, isOld: Bool) {
            if isOpening && body.isEmpty { epigraph.append(text) } else { body.append(text) }
            if isOld { hasOld = true }
        }

        /// `other` follows: one of the same section keeps its epigraph, any other is all body, and all new here.
        func append(_ other: Passage) {
            let isOwn = other.owner == owner && owner != nil
            let before = count
            images += other.images.map { Fb2ImageRef(anchor: before + $0.anchor, id: $0.id) }
            if isOwn && body.isEmpty { epigraph += other.epigraph } else { body += other.epigraph }
            body += other.body
            if isOwn && other.hasOld { hasOld = true }
        }

        var count: Int { epigraph.count + body.count }
        var isEmpty: Bool { count == 0 && images.isEmpty }
    }

    /// An open `<section>`; `chaptersBefore`, and `waitingBefore` of the passages, came before it.
    private final class SectionFrame {
        let number: Int
        let chaptersBefore: Int
        let waitingBefore: Int
        /// `waitingBefore` counts until the waiting are taken once more.
        let timesTaken: Int
        var ownTitle: String?
        var isChapter = false
        var passage: Passage

        init(number: Int, chaptersBefore: Int, waitingBefore: Int, timesTaken: Int) {
            self.number = number
            self.chaptersBefore = chaptersBefore
            self.waitingBefore = waitingBefore
            self.timesTaken = timesTaken
            passage = Passage(owner: number)
        }
    }

    /// A chapter: what waited for it, its section, and what no later chapter took. A part that proves to
    /// be a chapter itself may still take back its share of the `opening`, so the chapter is put together
    /// only at the end.
    private struct ChapterParts {
        let title: String
        var opening: [Passage]
        let section: Passage
        var closing: [Passage] = []

        func assembled(_ index: Int) -> Fb2ChapterData {
            var paragraphs: [String] = []
            var epigraphCount = 0 // the epigraphs before the first other text
            var images: [Fb2ImageRef] = []
            for passage in opening + [section] + closing {
                if epigraphCount == paragraphs.count { epigraphCount += passage.epigraph.count }
                images += passage.images.map { Fb2ImageRef(anchor: paragraphs.count + $0.anchor, id: $0.id) }
                paragraphs += passage.epigraph
                paragraphs += passage.body
            }
            return Fb2ChapterData(index: index, title: title, paragraphs: paragraphs, epigraphCount: epigraphCount, imageRefs: images)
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
    private static let DATE = ExactKey("date")
    private static let TABLE = ExactKey("table")
    private static let TR = ExactKey("tr")
    private static let TD = ExactKey("td")
    private static let TH = ExactKey("th")

    private static let TEXT_LEAVES: Set<ExactKey> = [P, V, SUBTITLE, TITLE, TEXT_AUTHOR, DATE, BOOK_TITLE, FIRST_NAME, LAST_NAME]
    /// Markup inside a text; anything else ends a `loose` one.
    private static let INLINE = Set(["strong", "emphasis", "style", "a", "strikethrough", "sub", "sup", "code"].map(ExactKey.init))
    private static let CELL_SEPARATOR = " — "
}
