import Foundation
import SwiftSoup

/// A port of `EpubParser.kt`, function by function in the Kotlin order.
///
/// Kotlin's mutable test seams (`heapLimit`, `nowMillis`, `tempNameFor`, `afterPictures`) are
/// immutable here (a parser is `Sendable`): `heapLimit` / `nowMillis` come from
/// `ParserEnvironment.memoryLimit` / `now`, the other two from the internal initializer.
final class EpubParser: BookParser {

    private let crashReporter: any CrashReporter

    let supportedExtensions = ["epub"]
    let priority = 10

    private static let SPILL_PREFIX = "epub-"
    private static let STALE_SPILL_AGE_MILLIS: Int64 = 60 * 60 * 1000 // 1 hour
    private static let ENCRYPTION_XML = "META-INF/encryption.xml"

    /// Not protection: these only keep a font from being taken out of the book (IDPF's and Adobe's).
    private static let FONT_OBFUSCATION: Set<ExactKey> = [
        ExactKey("http://www.idpf.org/2008/embedding"), ExactKey("http://ns.adobe.com/pdf/enc#RC"),
    ]

    /// Test seam: name of the temp file a picture is staged in next to its final file.
    let tempNameFor: @Sendable (URL) -> String

    /// Test seam: runs once every picture and the cover are written, just before the parse succeeds.
    let afterPictures: @Sendable () async throws -> Void

    /// Built by hand (tests): nothing is reported unless a reporter is given.
    convenience init(crashReporter: any CrashReporter = NoCrashReporter()) {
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

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool {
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

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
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
        let memoryBudget = effectiveMaxDecompressed(maxMemory: env.memoryLimit)
        let contents = try readZipEntries(
            source.file,
            memoryBudget: memoryBudget,
            totalBudget: MAX_DECOMPRESSED,
            spillDir: spillDir,
            spill: { imageExtensions.contains(ext($0)) },
            beforeChunk: { try Task.checkCancellation() }
        ) { name in textExtensions.contains(ext(name)) || imageExtensions.contains(ext(name)) }
        let entryMap = contents.inMemory
        let textNames = EntryNames(contents.inMemoryOrder)
        let imageMap = ImageMap(files: contents.onDisk, names: EntryNames(contents.onDiskOrder))
        // Asked before every tree that is built, of a chapter or of the book's own XML files.
        let budget = MarkupBudget(limit: memoryBudget, trees: env.treeLimit, held: contents.inMemoryOrder.reduce(0) { $0 + Int64(entryMap[$1]?.count ?? 0) })

        func entry(_ name: String) -> Data? { textNames.named(name).flatMap { entryMap[$0] } }
        guard let containerXml = entry("META-INF/container.xml") else {
            throw IllegalStateException(message: "Invalid EPUB: missing META-INF/container.xml")
        }
        try budget.beforeTree(containerXml)
        let rootfilePath = try parseContainerXml(containerXml)

        guard let opfContent = entry(rootfilePath) else {
            throw IllegalStateException(message: "Invalid EPUB: missing \(rootfilePath)")
        }
        try budget.beforeTree(opfContent)
        let opf = try parseOpf(opfContent)

        let opfDir: String = {
            let it = rootfilePath.kotlinSubstringBeforeLast("/", missing: "")
            return it.isEmpty ? "" : "\(it)/"
        }()

        let spineDocs = spineDocs(opf, opfDir, textNames)
        if let encryptionXml = entry(Self.ENCRYPTION_XML) {
            try budget.beforeTree(encryptionXml)
            let encrypted = encryptedFiles(encryptionXml)
            // Listed is not enough: the list may have outlived the protection.
            if spineDocs.contains(where: { encrypted.contains(ExactKey($0.entry)) && looksEncrypted(entryMap[$0.entry] ?? Data()) }) {
                throw IllegalStateException(message: "This EPUB is DRM-protected and can't be opened.")
            }
        }

        let bookHash = stableId(source.key)
        var chapters: [Chapter] = []
        let coverKeyThen = opf.coverHref.flatMap { pathsOf(opfDir, $0).last }
        // The covers versionCode 32 took for pictures: they are the book when there is nothing else in it.
        var shownCovers: [() -> String?] = []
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
        let coverSource = opf.coverHref.flatMap { href in resolveImage(href, opfDir, imageMap) ?? fullCoverPath.flatMap { imageMap.picture($0) } }
        // One picture is staged once per parse however often it is used (an ornament under every
        // chapter heading was a temp copy per chapter), and its scratch file is moved into the temp
        // rather than copied -- so nothing may read that file again: what the SVG check needs is
        // remembered here. The cover's file is copied: saveCover reads it after the chapters.
        var stagedPictures: [URL: String?] = [:]
        var markupFiles: [URL: Bool] = [:]
        let pictureNames = PictureNames()

        for spineDoc in spineDocs {
            try Task.checkCancellation()
            guard let html = entryMap[spineDoc.entry] else { continue }
            try budget.beforeTree(html)
            let result = try HtmlChapterExtractor.parse(html, budget: budget)
            try budget.keep(result.itemCount)
            let contentDir = spineDoc.contentDir
            func key(_ ref: HtmlChapterExtractor.ImageRef) -> String { normalizePath(contentDir + decodeSrc(ref.src)) }
            /// The picture's entry, if the reader shows it.
            func shown(_ ref: HtmlChapterExtractor.ImageRef) -> Picture? {
                guard let picture = resolveImage(ref.src, contentDir, imageMap) else { return nil }
                let file = picture.file
                // The reader can't draw SVG: one on a title page or before the heading would open the
                // chapter with an empty slot. After the heading such a slot has always been there, and stays.
                let isMarkup: Bool
                if let known = markupFiles[file] {
                    isMarkup = known
                } else {
                    // Kotlin catches IOException only; every error `header` throws is an I/O error.
                    isMarkup = (try? ImageStore.header(file).first == UInt8(ascii: "<")) ?? false
                    markupFiles[file] = isMarkup
                }
                if !ref.isAfterHeading && (key(ref).kotlinHasSuffixIgnoringCase(".svg") || isMarkup) { return nil }
                return picture
            }
            func save(_ ref: HtmlChapterExtractor.ImageRef) -> String? {
                guard let picture = shown(ref) else { return nil }
                let file = picture.file
                if let known = stagedPictures[file] { return known }
                let path = ImageStore.stage(
                    filesDir: env.filesDir, source: file,
                    baseName: "\(bookHash)_\(key(ref).kotlinSubstringAfterLast("/"))", staged: staged,
                    names: pictureNames, sourceName: picture.name, move: file != coverSource?.file
                )
                stagedPictures[file] = .some(path)
                return path
            }

            if result.isImageOnly {
                // The page may spell the cover's path unlike the manifest does: with a space for its plus,
                // or, on a page found only by the resolved href, in any way that leads to the same file.
                func isCover(_ ref: HtmlChapterExtractor.ImageRef) -> Bool {
                    if let coverKey, scalarsEqual(key(ref), coverKey) { return true }
                    guard let coverSource, let coverKeyThen else { return false }
                    let spelledAlike = !spineDoc.asWritten || scalarsEqual(pathsOf(contentDir, ref.src).last!, coverKeyThen)
                    return spelledAlike && resolveImage(ref.src, contentDir, imageMap)?.file == coverSource.file
                }
                for ref in result.imageRefs where !isCover(ref) {
                    if let path = save(ref) { pendingImages.append(path) }
                }
                // versionCode 32 knew the cover only by the very path, a plus read as a space in both.
                for ref in result.imageRefs where isCover(ref) && spineDoc.asWritten {
                    let isPathThen = coverKeyThen.map { scalarsEqual(pathsOf(contentDir, ref.src).last!, $0) } ?? false
                    if !isPathThen && shown(ref) != nil { shownCovers.append { save(ref) } }
                }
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

            // Main chapter: the epigraph it opens with, then the rest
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
        if chapters.isEmpty && pendingImages.isEmpty { pendingImages = shownCovers.compactMap { $0() } }
        if !pendingImages.isEmpty {
            if let last = chapters.last {
                chapters[chapters.count - 1].images = last.images +
                    pendingImages.map { ChapterImage(anchorParagraph: last.paragraphs.count, path: $0) }
            } else {
                chapters.append(Chapter(index: 0, title: "Chapter 1", paragraphs: [], images: leading()))
            }
        }

        let coverPath = coverSource.flatMap { saveCover(env, $0.file, source.key, fullCoverPath ?? "", staged) }

        try await afterPictures()
        let synopsis = SynopsisExtractor.build(description: opf.description, paragraphs: chapters.flatMap(\.paragraphs), maxWeight: min(memoryBudget, env.treeLimit))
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
        // Checked in jshell against SwiftSoup (PARITY.md §4, item 14).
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

    /// The archive files `META-INF/encryption.xml` lists as encrypted, obfuscated fonts left out, each
    /// under its name as written and as a decoded path. Only an EncryptedData's own children are read:
    /// the key inside it has a method of its own. A file that makes no sense lists nothing.
    private func encryptedFiles(_ encryptionXml: Data) -> Set<ExactKey> {
        func isNamed(_ el: Element, _ name: String) -> Bool {
            el.tagName().kotlinSubstringAfterLast(":").kotlinEqualsIgnoringCase(name)
        }
        func child(_ el: Element, _ name: String) -> Element? { el.children().array().first { isNamed($0, name) } }
        guard let doc = try? parseXml(encryptionXml) else { return [] }
        var files: Set<ExactKey> = []
        for data in JsoupCompat.descendants(doc, where: { isNamed($0, "EncryptedData") }) {
            if let method = child(data, "EncryptionMethod"), let algorithm = try? method.attr("Algorithm"),
               Self.FONT_OBFUSCATION.contains(ExactKey(algorithm.kotlinTrim())) { continue }
            guard let reference = child(data, "CipherData").flatMap({ child($0, "CipherReference") }),
                  let uri = try? reference.attr("URI") else { continue }
            for path in pathsOf("", uri) + [uri] { files.insert(ExactKey(path)) }
        }
        return files
    }

    /// One text file of the spine, to be read as a chapter or an image page.
    private struct SpineDoc {
        /// Its name in the archive.
        let entry: String
        /// The base for its relative picture `src`s: "" or a path ending in "/".
        let contentDir: String
        /// The manifest names the file exactly as the archive does.
        let asWritten: Bool
    }

    /// The files of the spine in reading order, without the navigation document. An href is looked up
    /// as it is written (under the package's folder, then from the archive's root) and only when that
    /// finds nothing as a path: percent-decoded, without its fragment, `./` and `../` resolved -- by
    /// exact name, then in any case (and once more with a space for each plus, see `pathsOf`).
    ///
    /// Chapter indices are saved, so a file found only the second way must not disturb a book that
    /// reads whole: it is left out when the spine names it as written anywhere (it is read there),
    /// when another such href already led to it, or when it is the navigation document.
    private func spineDocs(_ opf: OpfData, _ opfDir: String, _ entries: EntryNames) -> [SpineDoc] {
        func asWritten(_ href: String) -> String? {
            ["\(opfDir)\(href)", href].first { entries.contains($0) }
        }
        func resolved(_ href: String) -> String? {
            pathsOf(opfDir, href).lazy.compactMap { entries.named($0) }.first
        }
        func dirOf(_ path: String) -> String {
            let it = path.kotlinSubstringBeforeLast("/", missing: "")
            return it.isEmpty ? "" : "\(it)/"
        }

        let hrefs = opf.spineIds.filter { !opf.navItemIds.contains(ExactKey($0)) }.compactMap { opf.manifestMap[ExactKey($0)] }
        var taken = Set(hrefs.compactMap { asWritten($0).map(ExactKey.init) })
        for id in opf.navItemIds {
            if let href = opf.manifestMap[id], let entry = asWritten(href) ?? resolved(href) { taken.insert(ExactKey(entry)) }
        }
        return hrefs.compactMap { href in
            if let written = asWritten(href) {
                return SpineDoc(entry: written, contentDir: dirOf("\(opfDir)\(href)"), asWritten: true)
            }
            guard let found = resolved(href), taken.insert(ExactKey(found)).inserted else { return nil }
            return SpineDoc(entry: found, contentDir: dirOf(found), asWritten: false)
        }
    }

    /// Strips fragment/query and percent-decodes a path. Java's URLDecoder is made for forms, where `+`
    /// is a space; in a path it is a plus, so it is escaped first, unless `plusIsSpace`. A malformed
    /// escape leaves the path as written.
    private func decodeSrc(_ src: String, plusIsSpace: Bool = false) -> String {
        let clean = src.kotlinSubstringBefore("#").kotlinSubstringBefore("?")
        if plusIsSpace { return javaURLDecode(clean) ?? clean }
        var escaped = String.UnicodeScalarView()
        for c in clean.unicodeScalars {
            if c == "+" { escaped.append(contentsOf: "%2B".unicodeScalars) } else { escaped.append(c) }
        }
        return javaURLDecode(String(escaped)) ?? clean
    }

    /// The archive paths `href` may mean, in the order to try them: its plus signs as they are, then --
    /// for a book whose tool wrote a plus for a space -- as spaces. A lookup goes through all its steps
    /// with the first before it turns to the second. One or two paths, never none.
    private func pathsOf(_ baseDir: String, _ href: String) -> [String] {
        let plus = normalizePath(baseDir + decodeSrc(href))
        let space = normalizePath(baseDir + decodeSrc(href, plusIsSpace: true))
        return scalarsEqual(plus, space) ? [plus] : [plus, space]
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

    /// The names of an archive's entries, looked up as Kotlin's walks over its LinkedHashMap do: of
    /// several names that match, the FIRST in zip order. Looked up in tables, so that many broken links
    /// do not each scan every name (final review M2).
    private struct EntryNames {
        private var exact: Set<ExactKey> = []
        private var anyCase: [ExactKey: String] = [:]
        private var anyCaseBasename: [ExactKey: String] = [:]

        init(_ order: [String]) {
            for name in order {
                exact.insert(ExactKey(name))
                let folded = name.kotlinCaseFolded
                if anyCase[folded] == nil { anyCase[folded] = name }
                if name.unicodeScalars.contains("/") {
                    let basename = name.kotlinSubstringAfterLast("/").kotlinCaseFolded
                    if anyCaseBasename[basename] == nil { anyCaseBasename[basename] = name }
                }
            }
        }

        func contains(_ name: String) -> Bool { exact.contains(ExactKey(name)) }

        /// The entry named `name`, or else the first that is in any case.
        func named(_ name: String) -> String? { contains(name) ? name : anyCase[name.kotlinCaseFolded] }

        /// The first entry in a folder whose last segment is `basename` in any case.
        func inAnyFolder(_ basename: String) -> String? { anyCaseBasename[basename.kotlinCaseFolded] }
    }

    /// A picture of the book: its entry's name and its streamed-out file.
    private struct Picture {
        let name: String
        let file: URL
    }

    /// The streamed-out pictures by entry name.
    private struct ImageMap {
        let files: ExactNameMap<URL>
        let names: EntryNames

        func picture(_ name: String) -> Picture? { files[name].map { Picture(name: name, file: $0) } }
    }

    /// Resolves an image src to its streamed-out file in `imageMap`, trying exact, case-insensitive, then basename match.
    private func resolveImage(_ src: String, _ contentDir: String, _ imageMap: ImageMap) -> Picture? {
        for key in pathsOf(contentDir, src) {
            let name = imageMap.names.named(key) ?? imageMap.names.inAnyFolder(key.kotlinSubstringAfterLast("/"))
            if let name, let picture = imageMap.picture(name) { return picture }
        }
        return nil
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
