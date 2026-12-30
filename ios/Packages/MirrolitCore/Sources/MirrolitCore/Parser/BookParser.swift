import Foundation

/// What Android passes as a Uri. `key` names the book's owned files (cover, pictures): Android uses
/// the uri string; iOS (Phase 1B) passes the book's contentKey. `filePath` of the Book is `key`.
public struct BookSource: Sendable {
    public var file: URL
    public var fileName: String
    public var key: String

    public init(file: URL, fileName: String, key: String) {
        self.file = file
        self.fileName = fileName
        self.key = key
    }
}

/// What Android takes from Context / Runtime.
public struct ParserEnvironment: Sendable {
    public var filesDir: URL
    public var cacheDir: URL
    /// Stands in for `Runtime.maxMemory()`: the budgets in StreamReading are fractions of it.
    public var memoryLimit: Int64
    /// The most a document's tree may weigh (`MarkupBudget`). iOS only: it takes more of SwiftSoup's
    /// memory than of Jsoup's to read a tree, and there is no OutOfMemoryError to catch.
    public var treeLimit: Int64
    public var now: @Sendable () -> Date

    public init(
        filesDir: URL,
        cacheDir: URL,
        memoryLimit: Int64 = ParserEnvironment.defaultMemoryLimit(physicalMemory: ProcessInfo.processInfo.physicalMemory),
        treeLimit: Int64 = ParserEnvironment.defaultTreeLimit(physicalMemory: ProcessInfo.processInfo.physicalMemory),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.filesDir = filesDir
        self.cacheDir = cacheDir
        self.memoryLimit = memoryLimit
        self.treeLimit = treeLimit
        self.now = now
    }

    /// An eighth of the device's memory: an 8 GB iPhone then gets the same text budget class as a
    /// large-heap Android device (`effectiveMaxDecompressed` = 250 MB).
    public static func defaultMemoryLimit(physicalMemory: UInt64) -> Int64 {
        Int64(clamping: physicalMemory / 8)
    }

    /// A document of the usual kind takes two to four times the weight of its tree to read, about 0.11 of
    /// the device's memory at this limit; a contrived one up to 16 times, half of it (`MarkupBudget`).
    /// Of the physical memory, not of what is free: a book opens every time or never.
    public static func defaultTreeLimit(physicalMemory: UInt64) -> Int64 {
        Int64(clamping: physicalMemory / 32)
    }
}

/// A parser for a single e-book format. Implementations are collected into a registry and
/// selected by `canParse`; adding a new format is a new implementation, with no dispatcher changes.
public protocol BookParser: Sendable {
    /// File extensions this parser claims, without the dot — e.g. `["epub"]`, `["fb2", "fb2.xml"]`.
    var supportedExtensions: [String] { get }

    /// Selection priority when multiple parsers match; higher wins. Magic-byte parsers set this high.
    var priority: Int { get }

    /// Cheap pre-parse check used by the registry to route a file to this parser. The default
    /// matches on `supportedExtensions`; override to also sniff MIME type or magic bytes.
    ///
    /// - Parameter header: the first bytes of the file (typically ~128) for magic-byte detection.
    func canParse(fileName: String, mimeType: String, header: Data) -> Bool

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book
}

public extension BookParser {
    var priority: Int { 0 }

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool {
        supportedExtensions.contains { fileName.kotlinHasSuffixIgnoringCase(".\($0)") }
    }
}
