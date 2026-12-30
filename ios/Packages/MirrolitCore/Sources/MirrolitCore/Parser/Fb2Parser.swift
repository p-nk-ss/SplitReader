import Foundation

/// A port of `Fb2Parser.kt`, function by function in the Kotlin order.
///
/// Android drives `XmlPullParser` (KXmlParser); here `readKXmlEvents` (Parser/Util/KXmlCompat.swift)
/// runs Foundation's `XMLParser` and hands over the events KXmlParser would. Kotlin's test seam
/// `tempNameFor` is immutable here (a parser is `Sendable`) and set by the internal initializer, as
/// is `openInput`, which stands in for the ContentResolver stream the Kotlin tests register.
final class Fb2Parser: BookParser {

    private let crashReporter: any CrashReporter

    /// Test seam: name of the temp file a binary is staged in, next to its final file; unique per parse.
    let tempNameFor: @Sendable (URL) -> String

    /// Test seam: `contentResolver.openInputStream(uri)`; nil is "Cannot open file stream".
    let openInput: @Sendable (URL) -> InputStream?

    let supportedExtensions = ["fb2", "fb2.xml"]
    let priority = 5

    /// Built by hand (tests): nothing is reported unless a reporter is given.
    convenience init(crashReporter: any CrashReporter = NoCrashReporter()) {
        self.init(crashReporter: crashReporter, tempNameFor: StagedFiles.defaultTempName)
    }

    init(
        crashReporter: any CrashReporter = NoCrashReporter(),
        tempNameFor: @escaping @Sendable (URL) -> String = StagedFiles.defaultTempName,
        openInput: @escaping @Sendable (URL) -> InputStream? = { InputStream(url: $0) }
    ) {
        self.crashReporter = crashReporter
        self.tempNameFor = tempNameFor
        self.openInput = openInput
    }

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool {
        fileName.kotlinHasSuffixIgnoringCase(".fb2") ||
            fileName.kotlinHasSuffixIgnoringCase(".fb2.xml") ||
            mimeType.kotlinContainsIgnoringCase("fb2") ||
            scalarsEqual(mimeType, "text/xml") ||
            scalarsEqual(mimeType, "application/xml") ||
            latin1String(header).kotlinContainsIgnoringCase("<FictionBook")
    }

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        let filePath = source.key
        let bookHash = stableId(filePath)
        let staged = StagedFiles(tempNameFor: tempNameFor)
        StagedFiles.sweepStale(filesDir: env.filesDir)
        guard let inputStream = openInput(source.file) else {
            throw IllegalStateException(message: "Cannot open file stream")
        }
        do {
            let doc = try readDocument(inputStream, env, filePath, bookHash, staged)
            let book = assembleBook(doc, filePath, env)
            // The one chapter of a book of pictures has nothing to show when none could be read.
            if book.chapters.allSatisfy({ $0.paragraphs.isEmpty && $0.images.isEmpty }) {
                throw IllegalStateException(message: "No chapters found in fb2 file")
            }
            let committed = staged.commit(book)
            staged.reportLost(crashReporter, book: "an FB2")
            return committed
        } catch {
            // The final paths are deterministic per book key: an owned book's cover and pictures
            // ARE those files, and FB2s are re-parsed on every open. A failed or cancelled parse
            // (CancellationError included -- rethrown) therefore only removes its own temp files; a
            // first import that fails leaves nothing behind either.
            staged.rollback()
            throw error
        }
    }

    /// Drives the pull-parser events into the pure builder. Each `<binary>` is decoded and written as
    /// soon as it is parsed -- see `Fb2DocumentBuilder`'s `writeBinary` -- so only one image's bytes
    /// are ever held at once. It goes to a unique temp file next to its final path (recorded in
    /// `staged`); the builder gets the FINAL path, which `parse` fills by moving the temp file there
    /// once the whole parse has succeeded.
    private func readDocument(
        _ input: InputStream,
        _ env: ParserEnvironment,
        _ filePath: String,
        _ bookHash: String,
        _ staged: StagedFiles
    ) throws -> Fb2Document {
        let maxBytes = effectiveMaxDecompressed(maxMemory: env.memoryLimit)
        let maxBinaryBytes = effectiveMaxBinaryBytes(maxMemory: env.memoryLimit)
        let pictureNames = PictureNames()
        let builder = Fb2DocumentBuilder(
            maxBytes: maxBytes,
            maxBinaryBytes: maxBinaryBytes,
            writeBinary: { id, bytes, isCover in
                if bytes.isEmpty { return nil }
                // Staged only once fully written: a failed (e.g. disk-full) write must never be
                // moved over the owned final file, nor fail the commit. A picture that cannot be
                // written never breaks the parse. (Kotlin catches an exception while naming the
                // target; nothing here throws -- `stage` notes a failed write itself.)
                let target = isCover
                    ? self.coverFile(filePath, env)
                    : ImageStore.targetFile(filesDir: env.filesDir, bytes: bytes, baseName: "\(bookHash)_\(id)", names: pictureNames, source: id)
                let isSame = { (owned: URL) in (try? Data(contentsOf: owned)) == bytes }
                return staged.stage(target, isSame: isCover ? nil : isSame, write: { try bytes.write(to: $0) }) ? target.path : nil
            }
        )
        try readKXmlEvents(input, maxTextBytes: max(maxBytes, maxBinaryBytes)) { event in
            try Task.checkCancellation()
            switch event {
            case let .startTag(name, attributes):
                try builder.accept(.start(
                    name: name.kotlinLowercased(),
                    href: self.hrefOf(attributes),
                    id: attributes.first { scalarsEqual($0.name, "id") }?.value.kotlinTrim(),
                    label: attributes.first { scalarsEqual($0.name, "name") }?.value
                ))
            case let .text(text):
                try builder.accept(.text(text))
            case let .endTag(name):
                try builder.accept(.end(name: name.kotlinLowercased()))
            }
        }
        return builder.finish()
    }

    /// First attribute whose name ends with "href" (handles href, l:href, xlink:href), '#' stripped.
    /// (`XMLParser` does not give the attributes' document order: see KXmlCompat.swift.)
    private func hrefOf(_ attributes: [(name: String, value: String)]) -> String? {
        guard let value = attributes.first(where: { $0.name.kotlinHasSuffix("href") })?.value else { return nil }
        let removed = value.unicodeScalars.first == "#" ? String(value.unicodeScalars.dropFirst()) : value
        return removed.kotlinTrim()
    }

    /// Binaries are already decoded and written to their final file by `readDocument`'s
    /// `writeBinary`; `Fb2Document.binaries` holds the saved path for each id.
    private func assembleBook(_ doc: Fb2Document, _ filePath: String, _ env: ParserEnvironment) -> Book {
        let chapters = doc.chapters.map { ch in
            let images = ch.imageRefs.compactMap { ref in
                doc.binaries[ref.id].map { path in
                    ChapterImage(anchorParagraph: min(max(ref.anchor, 0), ch.paragraphs.count), path: path)
                }
            }
            return Chapter(
                index: ch.index,
                title: ch.title,
                paragraphs: ch.paragraphs,
                epigraphCount: ch.epigraphCount,
                images: images
            )
        }
        let synopsis = SynopsisExtractor.build(description: doc.annotation, paragraphs: chapters.flatMap(\.paragraphs),
                                               maxWeight: min(effectiveMaxDecompressed(maxMemory: env.memoryLimit), env.treeLimit))
        return Book(
            title: doc.title,
            author: doc.author,
            chapters: chapters,
            filePath: filePath,
            coverPath: doc.coverPath,
            synopsis: synopsis
        )
    }

    /// The cover's final file, `filesDir/covers/<stableId>.jpg`, as before; creates the directory.
    private func coverFile(_ filePath: String, _ env: ParserEnvironment) -> URL {
        let dir = env.filesDir.appendingPathComponent("covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) // Kotlin mkdirs()
        return dir.appendingPathComponent("\(stableId(filePath)).jpg")
    }
}
