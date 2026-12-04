import Foundation

/// Resolves the book format by asking each registered `BookParser` whether it `canParse` the file
/// (name and a small header peek), then delegates to the highest-priority match (see `selectParser`).
/// Adding a format requires no change here — just a new parser in the registry.
///
/// A port of `ParseBookUseCase.kt`. Android emits Loading → Success / Error on a Flow; here the call
/// returns the outcome (Loading is the caller's UI state). iOS has no MIME type for a file URL in
/// Core, so `mimeType` is `""`: the name and the magic bytes decide.
public struct ParseBookUseCase: Sendable {
    private let parsers: [any BookParser]
    private let environment: ParserEnvironment
    private let crashReporter: any CrashReporter

    public init(parsers: [any BookParser], environment: ParserEnvironment, crashReporter: any CrashReporter) {
        self.parsers = parsers
        self.environment = environment
        self.crashReporter = crashReporter
    }

    /// The registry `di/ParserModule.kt` binds: EPUB, FB2, MOBI.
    public static func standardParsers(crashReporter: any CrashReporter) -> [any BookParser] {
        [EpubParser(crashReporter: crashReporter), Fb2Parser(crashReporter: crashReporter), MobiParser(crashReporter: crashReporter)]
    }

    /// Parses `source`. Never throws except `CancellationError` (rethrown, never reported); every
    /// other failure is recorded as a non-fatal and returned as `.error` with a user-facing message.
    public func callAsFunction(_ source: BookSource) async throws -> ParseResult {
        do {
            let header = try Self.readHeaderBytes(source.file, 256)
            guard let parser = selectParser(parsers, fileName: source.fileName, mimeType: "", header: header) else {
                throw IllegalArgumentException(message: unsupportedFormatMessage(source.fileName))
            }
            let book = try await parser.parse(source, in: environment)
            return .success(book)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            crashReporter.recordNonFatal(error, message: "Book parse failed")
            return .error(Self.friendlyMessage(error))
        }
    }

    /// What the parser selection of `callAsFunction` says of a file before any parse.
    enum Selection: Equatable {
        /// A parser takes it.
        case taken
        /// Its header was read and no parser takes it: a parse would say "Unsupported format".
        case unsupported
        /// Its header could not be read: a parse would fail with the read's own error.
        case unreadable
    }

    /// The parser selection of `callAsFunction` (the name and the first 256 bytes, read by the same
    /// reader) without the parse. The import asks it before it copies anything (an iOS addition:
    /// Android reads a picked file where it is, so there is no copy to spare).
    func selection(file: URL, fileName: String) -> Selection {
        guard let header = try? Self.readHeaderBytes(file, 256) else { return .unreadable }
        return selectParser(parsers, fileName: fileName, mimeType: "", header: header) != nil ? .taken : .unsupported
    }

    /// Whether a parser takes `file` named `fileName` (`selection` is `.taken`); never throws, and a
    /// file that cannot be read is taken by none.
    public func canOpen(file: URL, fileName: String) -> Bool {
        selection(file: file, fileName: fileName) == .taken
    }

    /// The message of a file no parser takes: what a parse of it returns.
    func unsupportedFormatMessage(_ fileName: String) -> String {
        "Unsupported format: \(fileName)\nSupported: " + supportedExtensionsText()
    }

    /// Every parser's extensions, distinct (exactly, as Kotlin's `distinct()`), in registry order,
    /// without the dot. `ImportBookUseCase` names a book's stored copy by them (`storedExtension`).
    public var supportedExtensions: [String] {
        var seen = Set<ExactKey>()
        return parsers.flatMap(\.supportedExtensions).filter { seen.insert(ExactKey($0)).inserted }
    }

    /// `supportedExtensions` as the "Unsupported format" message lists them.
    private func supportedExtensionsText() -> String {
        supportedExtensions.map { ".\($0)" }.joined(separator: ", ")
    }

    /// Disk-full while streaming a book's pictures to a temp file surfaces as a Foundation error
    /// (`CocoaError.fileWriteOutOfSpace`, or POSIX `ENOSPC`, possibly as the underlying error) — too
    /// technical to show as-is. Every parser error carries its own user-facing message
    /// (`BookTooLargeException` and friends, `LocalizedError`); a Foundation error shows its own
    /// localized description (Kotlin shows the IOException's message); an error with no message of
    /// its own (a ZIPFoundation `Archive.ArchiveError`, Kotlin's `message == null`) reads
    /// "Failed to open book".
    static func friendlyMessage(_ error: any Error) -> String {
        if isOutOfSpace(error as NSError) { return "Not enough free space to open this book." }
        return message(of: error) ?? "Failed to open book"
    }

    private static func isOutOfSpace(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isOutOfSpace(underlying) }
        return false
    }

    private static func message(of error: any Error) -> String? {
        if let description = (error as? LocalizedError)?.errorDescription { return description }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain || ns.domain == NSPOSIXErrorDomain { return ns.localizedDescription }
        return nil
    }

    /// Reads the first `byteCount` bytes (or fewer) of the file for magic-byte format detection.
    private static func readHeaderBytes(_ file: URL, _ byteCount: Int) throws -> Data {
        guard let input = InputStream(url: file) else { return Data() }
        input.open()
        defer { input.close() }
        return try readUpTo(input, byteCount)
    }
}
