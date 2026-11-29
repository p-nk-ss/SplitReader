import Foundation
import SwiftSoup

/// A port of `EpubParser.kt`, function by function in the Kotlin order.
///
/// Kotlin's mutable test seams (`heapLimit`, `nowMillis`, `tempNameFor`, `afterPictures`) are
/// immutable here (a parser is `Sendable`): `heapLimit` / `nowMillis` come from
/// `ParserEnvironment.memoryLimit` / `now`, the other two from the internal initializer.
public final class EpubParser: BookParser {

    private let crashReporter: any CrashReporter

    public let supportedExtensions = ["epub"]
    public let priority = 10

    private static let SPILL_PREFIX = "epub-"
    private static let STALE_SPILL_AGE_MILLIS: Int64 = 60 * 60 * 1000 // 1 hour

    /// Test seam: name of the temp file a picture is staged in next to its final file.
    let tempNameFor: @Sendable (URL) -> String

    /// Test seam: runs once every picture and the cover are written, just before the parse succeeds.
    let afterPictures: @Sendable () async throws -> Void

    /// Built by hand (tests): nothing is reported unless a reporter is given.
    public convenience init(crashReporter: any CrashReporter = NoCrashReporter()) {
        self.init(crashReporter: crashReporter, tempNameFor: StagedFiles.defaultTempName, afterPictures: {})
    }

    init(
        crashReporter: any CrashReporter = NoCrashReporter(),
        tempNameFor: @escaping @Sendable (URL) -> String = StagedFiles.defaultTempName,
        afterPictures: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.crashReporter = crashReporter
        self.tempNameFor = tempNameFor
        self.afterPictures = afterPictures
    }

    public func canParse(fileName: String, mimeType: String, header: Data) -> Bool {
        fileName.kotlinHasSuffixIgnoringCase(".epub") ||
            mimeType.kotlinContainsIgnoringCase("epub") ||
            // EPUB's leading "mimetype" entry carries "application/epub+zip" near the start.
            latin1String(header).kotlinContainsIgnoringCase("epub")
    }

    private struct OpfData {
        let title: String
        let author: String
        let spineIds: [String]
        let manifestMap: [ExactKey: String]
        let coverHref: String?
        let navItemIds: Set<ExactKey>
        let description: String?
    }

    public func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        // Pictures are streamed out of the zip into a scratch folder (see readZipEntries) and copied
        // to their final place from there, so only the book's text is ever held in memory.
        let spillDir = env.cacheDir.appendingPathComponent(
            "\(Self.SPILL_PREFIX)\(UUID().uuidString.asciiLowercased())", isDirectory: true
        )
        // A parse that died mid-import (process death) never reaches the `defer` below and leaves
        // its folder behind forever; sweep ones old enough that no parse could still be using them.
        // This parse's own folder is excluded so a sweep never races a concurrent parse.
        sweepStaleSpillDirs(
            cacheDir: env.cacheDir, prefix: Self.SPILL_PREFIX,
            maxAge: TimeInterval(Self.STALE_SPILL_AGE_MILLIS) / 1000, keep: spillDir, now: env.now()
        )
        StagedFiles.sweepStale(filesDir: env.filesDir)
        // EPUBs are re-parsed on every open and the final picture/cover paths are deterministic per
        // book key -- an owned book's files ARE them. Everything is written to temp files and moved
        // into place only once the whole parse has succeeded; a failed or cancelled parse
        // (CancellationError included -- rethrown) only removes its own temps.
        let staged = StagedFiles(tempNameFor: tempNameFor)
        // `readZipEntries` leaves partly written spill files behind when it throws: removed here on
        // success, failure and cancellation alike (Kotlin's `finally`).
        defer { try? FileManager.default.removeItem(at: spillDir) }
        do {
            let book = try await parse(source, env, spillDir, staged)
            try Task.checkCancellation()
            let committed = staged.commit(book)
            staged.reportLost(crashReporter, book: "an EPUB")
            return committed
        } catch {
            staged.rollback()
            throw error
        }
    }

    private func parse(_ source: BookSource, _ env: ParserEnvironment, _ spillDir: URL, _ staged: StagedFiles) async throws -> Book {
        let textExtensions: Set<String> = ["xml", "html", "xhtml", "opf", "ncx", "htm"]
        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "svg"]
        func ext(_ name: String) -> String { name.kotlinSubstringAfterLast(".").kotlinLowercased() }

        // Text in memory, bounded by a memory fraction; pictures on disk; the whole book by the
        // zip-bomb bound MAX_DECOMPRESSED.
        // The zip is read whole before any chapter is looked at -- hundreds of MB for a big book --
        // so cancellation (the reader was closed, the book deleted) is checked as it streams.
        // Kotlin reads a stream from the ContentResolver ("Cannot open file" when there is none);
        // here the archive is the file URL, and a file that cannot be opened throws from the read.
        let contents = try readZipEntries(
            source.file,
            memoryBudget: effectiveMaxDecompressed(maxMemory: env.memoryLimit),
            totalBudget: MAX_DECOMPRESSED,
            spillDir: spillDir,
            spill: { imageExtensions.contains(ext($0)) },
            beforeChunk: { try Task.checkCancellation() }
        ) { name in textExtensions.contains(ext(name)) || imageExtensions.contains(ext(name)) }
        let entryMap = contents.inMemory
        let imageMap = ImageMap(files: contents.onDisk, order: contents.onDiskOrder)

        // The case-insensitive fallbacks take the FIRST match in zip order (Kotlin's LinkedHashMap).
        func entry(_ name: String) -> Data? {
            entryMap[name] ?? contents.inMemoryOrder.first { $0.kotlinEqualsIgnoringCase(name) }.flatMap { entryMap[$0] }
        }
        guard let containerXml = entry("META-INF/container.xml") else {
            throw IllegalStateException(message: "Invalid EPUB: missing META-INF/container.xml")
        }
        let rootfilePath = try parseContainerXml(containerXml)

        guard let opfContent = entry(rootfilePath) else {
            throw IllegalStateException(message: "Invalid EPUB: missing \(rootfilePath)")
        }
        let opf = try parseOpf(opfContent)

        let opfDir: String = {
            let it = rootfilePath.kotlinSubstringBeforeLast("/", missing: "")
            return it.isEmpty ? "" : "\(it)/"
        }()

        let bookHash = stableId(source.key)
        var chapters: [Chapter] = []
        // Images from image-only files (plates, cover/title pages). They never become chapters:
        // that would renumber the chapters of every book with an image cover page, and saved
        // positions, bookmarks and excerpts address chapters by index. They open the next chapter.
        var pendingImages: [String] = []
        func leading() -> [ChapterImage] {
            defer { pendingImages.removeAll() }
            return pendingImages.map { ChapterImage(anchorParagraph: 0, path: $0) }
        }
        // The library already shows the cover; an image-only cover page must not repeat it in chapter 1.
        let coverKey = opf.coverHref.map { normalizePath(opfDir + decodeSrc($0)) }
        let fullCoverPath = opf.coverHref.map { href in opfDir.isEmpty ? href : "\(opfDir)\(href)" }
        let coverSource = opf.coverHref.flatMap { href in resolveImage(href, opfDir, imageMap) ?? fullCoverPath.flatMap { imageMap.files[$0] } }
        // One picture is staged once per parse however often it is used (an ornament under every
        // chapter heading was a temp copy per chapter), and its scratch file is moved into the temp
        // rather than copied -- so nothing may read that file again: what the SVG check needs is
        // remembered here. The cover's file is copied: saveCover reads it after the chapters.
        var stagedPictures: [URL: String?] = [:]
        var markupFiles: [URL: Bool] = [:]

        for id in opf.spineIds where !opf.navItemIds.contains(ExactKey(id)) {
            try Task.checkCancellation()
            guard let href = opf.manifestMap[ExactKey(id)] else { continue }
            let fullPath = "\(opfDir)\(href)"
            guard let htmlContent = entryMap[fullPath] ?? entryMap[href] else { continue }
            let result = try HtmlChapterExtractor.parse(htmlContent)
            // The XHTML file's directory is the base for relative image src URLs.
            let contentDir: String = {
                let it = fullPath.kotlinSubstringBeforeLast("/", missing: "")
                return it.isEmpty ? "" : "\(it)/"
            }()
            func key(_ ref: HtmlChapterExtractor.ImageRef) -> String { normalizePath(contentDir + decodeSrc(ref.src)) }
            func save(_ ref: HtmlChapterExtractor.ImageRef) -> String? {
                guard let file = resolveImage(ref.src, contentDir, imageMap) else { return nil }
                // The reader can't draw SVG; a newly collected one (title pages) would be an empty
                // slot. Images the old parser produced stay as they were (legacy layout).
                let isMarkup: Bool
                if let known = markupFiles[file] {
                    isMarkup = known
                } else {
                    // Kotlin catches IOException only; every error `header` throws is an I/O error.
                    isMarkup = (try? ImageStore.header(file).first == UInt8(ascii: "<")) ?? false
                    markupFiles[file] = isMarkup
                }
                if !ref.inLegacyLayout && (key(ref).kotlinHasSuffixIgnoringCase(".svg") || isMarkup) { return nil }
                if let known = stagedPictures[file] { return known }
                let path = ImageStore.stage(
                    filesDir: env.filesDir, source: file,
                    baseName: "\(bookHash)_\(key(ref).kotlinSubstringAfterLast("/"))", staged: staged, move: file != coverSource
                )
                stagedPictures[file] = .some(path)
                return path
            }

            if result.isImageOnly {
                pendingImages.append(contentsOf: result.imageRefs.filter { ref in !(coverKey.map { scalarsEqual(key(ref), $0) } ?? false) }.compactMap { save($0) })
                continue
            }

            // Content before the chapter heading -> standalone chapter, named by its number
            if !result.preHeadingParagraphs.isEmpty {
                chapters.append(Chapter(
                    index: chapters.count,
                    title: "Chapter \(chapters.count + 1)",
                    paragraphs: result.preHeadingParagraphs,
                    images: leading()
                ))
            }

            // Main chapter: epigraph paragraphs first, then body paragraphs
            let allParagraphs = result.epigraphParagraphs + result.mainParagraphs
            if result.headingTitle != nil || !allParagraphs.isEmpty {
                let images = result.imageRefs.compactMap { ref in
                    save(ref).map { ChapterImage(anchorParagraph: ref.anchorParagraph, path: $0) }
                }
                chapters.append(Chapter(
                    index: chapters.count,
                    title: result.headingTitle ?? "Chapter \(chapters.count + 1)",
                    paragraphs: allParagraphs,
                    epigraphCount: result.epigraphParagraphs.count,
                    images: leading() + images
                ))
            }
        }
        // Image-only files after the last text: they close the book. A book of only images (a
        // picture book) gets one chapter, "Chapter 1" — it had none before, so nothing is renumbered.
        if !pendingImages.isEmpty {
            if let last = chapters.last {
                chapters[chapters.count - 1].images = last.images +
                    pendingImages.map { ChapterImage(anchorParagraph: last.paragraphs.count, path: $0) }
            } else {
                chapters.append(Chapter(index: 0, title: "Chapter 1", paragraphs: [], images: leading()))
            }
        }

        let coverPath = coverSource.flatMap { saveCover(env, $0, source.key, fullCoverPath ?? "", staged) }

        try await afterPictures()
        let synopsis = SynopsisExtractor.build(description: opf.description, paragraphs: chapters.flatMap(\.paragraphs))
        return Book(title: opf.title, author: opf.author, chapters: chapters, filePath: source.key, coverPath: coverPath, synopsis: synopsis)
    }

    /// Jsoup's `parse(stream, "UTF-8", "", Parser.xmlParser())`: a byte-order mark picks the charset,
    /// otherwise UTF-8 (never the XML declaration), malformed bytes replaced as the JDK does.
    private func parseXml(_ content: Data) throws -> Document {
        try SwiftSoup.parse(JsoupCompat.decode(content), "", Parser.xmlParser())
    }

    private func parseContainerXml(_ content: Data) throws -> String {
        let doc = try parseXml(content)
        guard let rootfile = try doc.select("rootfile").first() else {
            throw IllegalStateException(message: "rootfile not found in container.xml")
        }
        return try rootfile.attr("full-path")
    }

    private func parseOpf(_ content: Data) throws -> OpfData {
        let doc = try parseXml(content)
        func selectFirst(_ query: String) throws -> Element? { try doc.select(query).first() }
        let title = try selectFirst("dc|title, dc\\:title").map { JsoupCompat.text($0) }
            ?? selectFirst("title").map { JsoupCompat.text($0) }
            ?? "Unknown"
        let author = try selectFirst("dc|creator, dc\\:creator").map { JsoupCompat.text($0) }
            ?? selectFirst("creator").map { JsoupCompat.text($0) }
            ?? "Unknown"
        let description = try selectFirst("dc|description, dc\\:description").map { JsoupCompat.text($0) }
            ?? selectFirst("description").map { JsoupCompat.text($0) }
        // Kotlin `associate`: a later item with the same id wins.
        var manifestMap: [ExactKey: String] = [:]
        for item in try doc.select("item") { manifestMap[ExactKey(try item.attr("id"))] = try item.attr("href") }
        let navItemIds = Set(try doc.select("item").filter { try $0.attr("properties").kotlinContains("nav") }.map { ExactKey(try $0.attr("id")) })
        let spineIds = try doc.select("itemref")
            .filter { try !scalarsEqual($0.attr("linear").kotlinLowercased(), "no") }
            .map { try $0.attr("idref") }

        // Cover detection: EPUB 3 properties, then EPUB 2 meta, then id fallback.
        // Known divergence (accepted): the meta content is put into the selector as Kotlin does, but
        // Jsoup throws SelectorParseException -- Android fails the whole book -- for an id with an odd
        // number of ' or ", a lone \ or an unbalanced [ (e.g. `c'x`, `\`, `a[b`), where SwiftSoup
        // matches or finds nothing, so iOS opens the book. Both throw for an unbalanced ] (`a]b`).
        // Checked in jshell against SwiftSoup (task-4 report).
        let coverHref = try selectFirst("item[properties~=cover-image]")?.attr("href")
            ?? {
                if let metaCoverId = try selectFirst("meta[name=cover]")?.attr("content") {
                    return try selectFirst("item[id=\(metaCoverId)]")?.attr("href")
                }
                return nil
            }()
            ?? selectFirst("item[id=cover], item[id=cover-image]")?.attr("href")

        return OpfData(title: title, author: author, spineIds: spineIds, manifestMap: manifestMap,
                       coverHref: coverHref, navItemIds: navItemIds, description: description)
    }

    /// Strips fragment/query and URL-decodes an image src.
    private func decodeSrc(_ src: String) -> String {
        let clean = src.kotlinSubstringBefore("#").kotlinSubstringBefore("?")
        return javaURLDecode(clean) ?? clean
    }

    /// Resolves a relative path against [base], collapsing "./" and "../" segments.
    private func normalizePath(_ path: String) -> String {
        var out: [String] = []
        for seg in path.kotlinSplit("/") {
            switch seg {
            case "", ".": break
            case "..": if !out.isEmpty { out.removeLast() }
            default: out.append(seg)
            }
        }
        return out.joined(separator: "/")
    }

    /// The streamed-out pictures by entry name, with the zip order the "first match" lookups walk.
    /// One per parse; `resolved` remembers each resolved path (a hit or a miss), so many broken
    /// `src` against many pictures do not scan every picture once per reference (final review M2).
    private final class ImageMap {
        let files: ExactNameMap<URL>
        let order: [String]
        var resolved: [ExactKey: URL?] = [:]

        init(files: ExactNameMap<URL>, order: [String]) {
            self.files = files
            self.order = order
        }
    }

    /// Resolves an image src to its streamed-out file in `imageMap`, trying exact, case-insensitive,
    /// then basename match -- the first match in zip order. The answer depends on the resolved path
    /// only, so it is kept per path.
    private func resolveImage(_ src: String, _ contentDir: String, _ imageMap: ImageMap) -> URL? {
        let key = normalizePath(contentDir + decodeSrc(src))
        if let known = imageMap.resolved[ExactKey(key)] { return known }
        let file = lookUpImage(key, imageMap)
        imageMap.resolved[ExactKey(key)] = .some(file)
        return file
    }

    private func lookUpImage(_ key: String, _ imageMap: ImageMap) -> URL? {
        if let file = imageMap.files[key] { return file }
        if let name = imageMap.order.first(where: { $0.kotlinEqualsIgnoringCase(key) }) { return imageMap.files[name] }
        let basename = key.kotlinSubstringAfterLast("/")
        return imageMap.order.first { $0.kotlinHasSuffixIgnoringCase("/\(basename)") }.flatMap { imageMap.files[$0] }
    }

    /// Stages a copy of the cover `source` for filesDir/covers/<stableId>.<ext>; returns that final path.
    /// Kotlin wraps this in `catch (e: Exception) { staged.noteLost(e); null }`; nothing here throws
    /// (`stage` itself notes a failed write), so there is no catch.
    private func saveCover(_ env: ParserEnvironment, _ source: URL, _ uriKey: String, _ coverEntryPath: String, _ staged: StagedFiles) -> String? {
        let coversDir = env.filesDir.appendingPathComponent("covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: coversDir, withIntermediateDirectories: true) // Kotlin mkdirs()
        let candidate = coverEntryPath.kotlinSubstringAfterLast(".", missing: "jpg").kotlinLowercased()
        let ext = ["jpg", "jpeg", "png", "webp"].contains(candidate) ? candidate : "jpg"
        let coverFile = coversDir.appendingPathComponent("\(stableId(uriKey)).\(ext)")
        return staged.stage(coverFile, write: { try FileManager.default.copyItem(at: source, to: $0) }) ? coverFile.path : nil
    }
}
