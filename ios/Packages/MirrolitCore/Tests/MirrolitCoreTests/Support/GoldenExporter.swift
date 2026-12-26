import CryptoKit
import Foundation
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// Parses a book with the Swift parsers and turns the result into a `GoldenBook`, as the Kotlin
/// `GoldenExporter` (app/src/test/.../golden/GoldenExporter.kt) does for `golden/*.json`.
///
/// The book is parsed exactly as the app does: `ParseBookUseCase` over the standard parsers, so the
/// production `selectParser` picks the parser (by name, or by magic bytes as for `kf8.azw3`).
///
/// Every file a parser writes (cover, pictures, scratch folders) goes under `export`'s `workDir`
/// (`workDir/files`, `workDir/cache`), so one export never sees another's leftovers.
enum GoldenExporter {

    /// The memory limit every export parses under unless told otherwise: `Runtime.maxMemory()` of the
    /// Gradle test JVM that wrote the goldens (`maxHeapSize = "2g"` in app/build.gradle.kts), so the size
    /// budgets -- fractions of it -- are Android's and the result does not depend on this machine's memory.
    static let androidTestHeap: Int64 = 2 * 1024 * 1024 * 1024

    private static let bookExtensions: Set<String> = ["epub", "fb2", "mobi", "azw3"]

    /// The book files directly in `dir` (not recursive; `full-features.xml` is not one), sorted by name.
    static func booksIn(_ dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names
            .filter { bookExtensions.contains(($0 as NSString).pathExtension.asciiLowercased()) }
            .map { dir.appendingPathComponent($0) }
            .filter { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
            }
            .sorted { Array($0.lastPathComponent.unicodeScalars).lexicographicallyPrecedes(Array($1.lastPathComponent.unicodeScalars)) }
    }

    /// A parse that ends in `.error` becomes `fails = true`, as in the Kotlin exporter. Cancellation is
    /// not a parse failure: the use case rethrows it, so the signature `throws`. `memoryLimit` sets the
    /// size budgets (see `androidTestHeap`).
    static func export(
        _ file: URL,
        workDir: URL,
        memoryLimit: Int64 = androidTestHeap
    ) async throws -> GoldenBook {
        try await exportWithMessage(file, workDir: workDir, memoryLimit: memoryLimit).golden
    }

    /// `export`, plus the user-facing message of a failed parse (nil when it succeeded).
    static func exportWithMessage(
        _ file: URL,
        workDir: URL,
        memoryLimit: Int64 = androidTestHeap
    ) async throws -> (golden: GoldenBook, message: String?) {
        let fm = FileManager.default
        let filesDir = workDir.appendingPathComponent("files", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let env = ParserEnvironment(filesDir: filesDir, cacheDir: cacheDir, memoryLimit: memoryLimit)
        let crashReporter = FakeCrashReporter()
        let useCase = ParseBookUseCase(parsers: ParseBookUseCase.standardParsers(crashReporter: crashReporter), environment: env, crashReporter: crashReporter)
        let source = BookSource(file: file, fileName: file.lastPathComponent, key: file.absoluteString)
        switch try await useCase(source) {
        case .success(let book): return (golden(file.lastPathComponent, book), nil)
        case .error(let message): return (GoldenBook(file: file.lastPathComponent, fails: true), message)
        }
    }

    private static func golden(_ fileName: String, _ book: Book) -> GoldenBook {
        let cover = book.coverPath.map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        return GoldenBook(
            file: fileName,
            fails: false,
            title: book.title,
            author: book.author,
            synopsis: book.synopsis,
            hasCover: cover != nil,
            coverSha256: cover.map(sha256),
            chapters: book.chapters.map { chapter in
                GoldenChapter(
                    index: chapter.index,
                    title: chapter.title,
                    epigraphCount: chapter.epigraphCount,
                    paragraphs: chapter.paragraphs,
                    images: chapter.images.map { GoldenImage(anchorParagraph: $0.anchorParagraph, sha256: sha256(URL(fileURLWithPath: $0.path))) }
                )
            }
        )
    }

    /// SHA-256, lowercase hex, of the file's bytes ("" when it cannot be read: never a golden value).
    private static func sha256(_ file: URL) -> String {
        guard let data = try? Data(contentsOf: file) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Comparison

    /// The differences between the golden (`expected`) and an export (`actual`), scalar-exact (never
    /// `String ==`, which is canonical equivalence). Each names the file and, for chapter content, the
    /// chapter and paragraph; at most `limit` are listed.
    static func differences(_ expected: GoldenBook, _ actual: GoldenBook, limit: Int = 10) -> [String] {
        var out: [String] = []
        let file = expected.file
        func add(_ s: String) { out.append("\(file): \(s)") }
        func text(_ where_: String, _ e: String?, _ a: String?) {
            if let e, let a, Array(e.unicodeScalars) == Array(a.unicodeScalars) { return }
            if e == nil && a == nil { return }
            add("\(where_): expected \(show(e)), got \(show(a))\(firstDifference(e, a))")
        }
        // Numbers and flags only (`BinaryInteger` / `Bool`): every text goes through `text`, scalar-exact.
        func value<T: BinaryInteger>(_ where_: String, _ e: T?, _ a: T?) {
            if e != a { add("\(where_): expected \(e.map { "\($0)" } ?? "nil"), got \(a.map { "\($0)" } ?? "nil")") }
        }
        func value(_ where_: String, _ e: Bool?, _ a: Bool?) {
            if e != a { add("\(where_): expected \(e.map { "\($0)" } ?? "nil"), got \(a.map { "\($0)" } ?? "nil")") }
        }

        text("file", expected.file, actual.file)
        value("fails", expected.fails, actual.fails)
        text("title", expected.title, actual.title)
        text("author", expected.author, actual.author)
        text("synopsis", expected.synopsis, actual.synopsis)
        value("hasCover", expected.hasCover, actual.hasCover)
        text("coverSha256", expected.coverSha256, actual.coverSha256)

        let ec = expected.chapters, ac = actual.chapters
        if (ec == nil) != (ac == nil) {
            add("chapters: expected \(ec.map { "\($0.count) chapters" } ?? "nil"), got \(ac.map { "\($0.count) chapters" } ?? "nil")")
        }
        if let ec, let ac {
            value("chapter count", ec.count, ac.count)
            for (i, (e, a)) in zip(ec, ac).enumerated() {
                value("chapter \(i) index", e.index, a.index)
                text("chapter \(i) title", e.title, a.title)
                value("chapter \(i) epigraphCount", e.epigraphCount, a.epigraphCount)
                value("chapter \(i) paragraph count", e.paragraphs.count, a.paragraphs.count)
                for (p, (ep, ap)) in zip(e.paragraphs, a.paragraphs).enumerated() {
                    text("chapter \(i) paragraph \(p)", ep, ap)
                }
                value("chapter \(i) image count", e.images.count, a.images.count)
                for (m, (ei, ai)) in zip(e.images, a.images).enumerated() {
                    value("chapter \(i) image \(m) anchorParagraph", ei.anchorParagraph, ai.anchorParagraph)
                    text("chapter \(i) image \(m) sha256", ei.sha256, ai.sha256)
                }
            }
        }
        if out.count > limit {
            let more = out.count - limit
            return Array(out.prefix(limit)) + ["\(file): … and \(more) more"]
        }
        return out
    }

    /// A text with every scalar outside printable ASCII escaped, so NFC/NFD and whitespace are visible.
    private static func show(_ s: String?) -> String {
        guard let s else { return "nil" }
        let clipped = s.unicodeScalars.count > 160 ? String(String.UnicodeScalarView(s.unicodeScalars.prefix(160))) + "…" : s
        return "\"" + clipped.unicodeScalars.map { c in
            (0x20...0x7E).contains(c.value) && c != "\"" && c != "\\" ? String(c) : "\\u{\(String(c.value, radix: 16))}"
        }.joined() + "\""
    }

    private static func firstDifference(_ e: String?, _ a: String?) -> String {
        guard let e, let a else { return "" }
        let es = Array(e.unicodeScalars), as_ = Array(a.unicodeScalars)
        let i = zip(es, as_).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(es.count, as_.count)
        return " (first difference at scalar \(i))"
    }
}
