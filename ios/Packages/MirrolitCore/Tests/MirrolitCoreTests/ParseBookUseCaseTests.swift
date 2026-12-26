import Foundation
import Testing
import ZIPFoundation
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// What a fake parser was asked, recorded across the `Sendable` boundary.
private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var canParseCalls: [(fileName: String, mimeType: String, header: Data)] = []
    private var parsed: [String] = []

    func canParse(_ fileName: String, _ mimeType: String, _ header: Data) {
        lock.withLock { canParseCalls.append((fileName, mimeType, header)) }
    }
    func parse(_ id: String) { lock.withLock { parsed.append(id) } }

    var canParseArguments: [(fileName: String, mimeType: String, header: Data)] { lock.withLock { canParseCalls } }
    var parsedBy: [String] { lock.withLock { parsed } }
}

/// A parser that matches (or not) every file and parses into a book titled `id`, or throws `toThrow`.
private struct UseCaseFakeParser: BookParser {
    var id = "fake"
    var supportedExtensions = ["epub"]
    var priority = 0
    var matches = true
    var toThrow: (any Error & Sendable)?
    var checksCancellation = false
    var received = Received()

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool {
        received.canParse(fileName, mimeType, header)
        return matches
    }

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        received.parse(id)
        if checksCancellation { try Task.checkCancellation() }
        if let toThrow { throw toThrow }
        return Book(title: id, author: "", chapters: [Chapter(index: 0, title: "", paragraphs: ["p"])], filePath: source.key)
    }
}

/// An error that carries no message of its own (Kotlin: an exception whose `message` is null).
private struct MessagelessError: Error {}

/// An error with a message of its own (Kotlin: `IOException("Connection reset")`).
private struct MessageError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@Suite struct ParseBookUseCaseTests {

    /// Runs `body` with a use case over `parsers` and a 3-byte book file named `fileName`.
    private func withUseCase<T>(
        _ parsers: [any BookParser],
        fileName: String = "book.epub",
        bytes: Data = Data([1, 2, 3]),
        reporter: FakeCrashReporter = FakeCrashReporter(),
        _ body: (ParseBookUseCase, BookSource) async throws -> T
    ) async throws -> T {
        try await withTempDir { dir in
            let file = dir.appendingPathComponent(fileName)
            try bytes.write(to: file)
            let env = ParserEnvironment(filesDir: dir.appendingPathComponent("files"), cacheDir: dir.appendingPathComponent("cache"))
            let useCase = ParseBookUseCase(parsers: parsers, environment: env, crashReporter: reporter)
            return try await body(useCase, BookSource(file: file, fileName: fileName, key: file.absoluteString))
        }
    }

    private func errorMessage(_ result: ParseResult) -> String? {
        if case .error(let message) = result { return message }
        return nil
    }

    private func title(_ result: ParseResult) -> String? {
        if case .success(let book) = result { return book.title }
        return nil
    }

    /// The user-facing message a parser's error turns into.
    private func message(for error: any Error & Sendable) async throws -> String? {
        try await withUseCase([UseCaseFakeParser(toThrow: error)]) { useCase, source in
            errorMessage(try await useCase(source))
        }
    }

    // MARK: - Selection

    @Test("no matching parser: Unsupported format, with every parser's extensions, distinct, in registry order")
    func unsupportedFormat() async throws {
        let reporter = FakeCrashReporter()
        let parsers: [any BookParser] = [
            UseCaseFakeParser(supportedExtensions: ["epub"], matches: false),
            UseCaseFakeParser(supportedExtensions: ["fb2", "fb2.xml"], matches: false),
            UseCaseFakeParser(supportedExtensions: ["epub", "mobi"], matches: false),
        ]
        let result = try await withUseCase(parsers, fileName: "notes.txt", reporter: reporter) { useCase, source in
            try await useCase(source)
        }
        #expect(errorMessage(result) == "Unsupported format: notes.txt\nSupported: .epub, .fb2, .fb2.xml, .mobi")
        // Kotlin throws it inside the same try, so it is recorded like any other failure.
        #expect(reporter.calls.count == 1)
        #expect(reporter.calls.first?.message == "Book parse failed")
    }

    @Test("the standard parsers: EPUB, FB2, MOBI, in that order")
    func standardParsers() async throws {
        let parsers = ParseBookUseCase.standardParsers(crashReporter: FakeCrashReporter())
        try #require(parsers.count == 3)
        #expect(parsers[0] is EpubParser)
        #expect(parsers[1] is Fb2Parser)
        #expect(parsers[2] is MobiParser)
        let result = try await withUseCase(parsers, fileName: "notes.txt") { useCase, source in try await useCase(source) }
        #expect(errorMessage(result) == "Unsupported format: notes.txt\nSupported: .epub, .fb2, .fb2.xml, .mobi, .prc, .azw")
    }

    @Test("the highest-priority matching parser parses the book")
    func highestPriorityWins() async throws {
        let low = UseCaseFakeParser(id: "low", priority: 5)
        let high = UseCaseFakeParser(id: "high", priority: 10)
        let skipped = UseCaseFakeParser(id: "skipped", priority: 100, matches: false)
        let result = try await withUseCase([low, high, skipped]) { useCase, source in try await useCase(source) }
        #expect(title(result) == "high")
        #expect(low.received.parsedBy.isEmpty && skipped.received.parsedBy.isEmpty)
        #expect(high.received.parsedBy == ["high"])
    }

    @Test("selection sees the file name, an empty MIME type and the file's first 256 bytes")
    func selectionArguments() async throws {
        let bytes = Data((0..<300).map { UInt8($0 % 256) })
        let parser = UseCaseFakeParser()
        _ = try await withUseCase([parser], fileName: "Book.EPUB", bytes: bytes) { useCase, source in try await useCase(source) }
        let call = try #require(parser.received.canParseArguments.first)
        #expect(call.fileName == "Book.EPUB")
        #expect(call.mimeType == "")
        #expect(call.header == bytes.prefix(256))

        let short = UseCaseFakeParser()
        _ = try await withUseCase([short], bytes: Data([7, 8])) { useCase, source in try await useCase(source) }
        #expect(short.received.canParseArguments.first?.header == Data([7, 8]))
    }

    @Test("kf8.azw3 is routed by its magic bytes: no parser claims the .azw3 extension")
    func azw3ByMagicBytes() async throws {
        try await withTempDir { dir in
            let env = ParserEnvironment(filesDir: dir.appendingPathComponent("files"), cacheDir: dir.appendingPathComponent("cache"))
            let useCase = ParseBookUseCase(parsers: ParseBookUseCase.standardParsers(crashReporter: FakeCrashReporter()), environment: env, crashReporter: FakeCrashReporter())
            let file = fixture("kf8.azw3")
            let result = try await useCase(BookSource(file: file, fileName: file.lastPathComponent, key: file.absoluteString))
            // MobiParser takes it and refuses KF8; an unsupported format would name the extensions.
            #expect(errorMessage(result) == "This looks like an AZW3/KF8 file, which isn't supported yet.")
        }
    }

    @Test("a book file that cannot be read is an error, recorded once")
    func unreadableFile() async throws {
        let reporter = FakeCrashReporter()
        let parser = UseCaseFakeParser()
        try await withTempDir { dir in
            let env = ParserEnvironment(filesDir: dir, cacheDir: dir)
            let useCase = ParseBookUseCase(parsers: [parser], environment: env, crashReporter: reporter)
            let missing = dir.appendingPathComponent("missing.epub")
            let result = try await useCase(BookSource(file: missing, fileName: "missing.epub", key: missing.absoluteString))
            // The stream's own (localized) description: neither the fallback nor the disk-full text.
            let message = try #require(errorMessage(result))
            #expect(message != "Failed to open book")
            #expect(message != "Not enough free space to open this book.")
            #expect(!message.isEmpty)
            #expect((reporter.calls.first?.error as NSError?)?.code == Int(ENOENT))
        }
        #expect(parser.received.parsedBy.isEmpty)
        #expect(reporter.calls.count == 1)
    }

    // MARK: - Error mapping

    @Test("an error with a message keeps its message")
    func errorWithMessage() async throws {
        #expect(try await message(for: IllegalStateException(message: "No chapters found in fb2 file")) == "No chapters found in fb2 file")
        #expect(try await message(for: BookTooLargeException(message: "Book is too large to open safely.")) == "Book is too large to open safely.")
        #expect(try await message(for: MessageError(message: "Connection reset")) == "Connection reset")
        #expect(try await message(for: XmlPullParserException(message: "unexpected end of document")) == "unexpected end of document")
        // Kotlin's ZipException / ArrayIndexOutOfBoundsException carry these messages.
        #expect(try await message(for: ZipException(message: "invalid entry CRC (expected 0x1 but got 0x2)")) == "invalid entry CRC (expected 0x1 but got 0x2)")
        #expect(try await message(for: MobiOutOfBounds(description: "Index 9 out of bounds for length 4")) == "Index 9 out of bounds for length 4")
    }

    @Test("a Foundation error shows its own description; one that is not about space is not misreported as disk full")
    func foundationErrorKeepsItsDescription() async throws {
        // Foundation's text depends on the OS version and language: compare with what it says here.
        let reset = POSIXError(.ECONNRESET)
        #expect(try await message(for: reset) == (reset as NSError).localizedDescription)
        let noSuchFile = CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: "/x/a.epub"])
        #expect(try await message(for: noSuchFile) == (noSuchFile as NSError).localizedDescription)
        #expect(try await message(for: noSuchFile) != "Failed to open book")
    }

    @Test("an error without a message of its own reads Failed to open book")
    func messagelessError() async throws {
        #expect(try await message(for: MessagelessError()) == "Failed to open book")
        #expect(try await message(for: Archive.ArchiveError.unreadableArchive) == "Failed to open book")
    }

    @Test("out of space reads Not enough free space, in every form")
    func outOfSpace() async throws {
        let expected = "Not enough free space to open this book."
        #expect(try await message(for: CocoaError(.fileWriteOutOfSpace)) == expected)
        #expect(try await message(for: POSIXError(.ENOSPC)) == expected)
        #expect(try await message(for: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))) == expected)
        // As the underlying error of a Foundation error (FileHandle.write, Data.write).
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        #expect(try await message(for: CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: underlying])) == expected)
        let twoDeep = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue, userInfo: [NSUnderlyingErrorKey: underlying]),
        ])
        #expect(try await message(for: twoDeep) == expected)
        // What ZipReading throws when a spill file cannot be created on a full disk.
        #expect(try await message(for: CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: "/s/e0", NSUnderlyingErrorKey: POSIXError(.ENOSPC)])) == expected)
        // Another POSIX error underneath is not disk full.
        #expect(try await message(for: CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))]))
            != expected)
    }

    @Test("a failed parse is recorded once, as Book parse failed, with the parser's error")
    func nonFatalRecordedOnce() async throws {
        let reporter = FakeCrashReporter()
        _ = try await withUseCase([UseCaseFakeParser(toThrow: IllegalStateException(message: "boom"))], reporter: reporter) { useCase, source in
            try await useCase(source)
        }
        #expect(reporter.calls.count == 1)
        #expect(reporter.calls.first?.message == "Book parse failed")
        #expect((reporter.calls.first?.error as? IllegalStateException)?.message == "boom")
    }

    @Test("a successful parse records nothing")
    func successRecordsNothing() async throws {
        let reporter = FakeCrashReporter()
        let result = try await withUseCase([UseCaseFakeParser(id: "ok")], reporter: reporter) { useCase, source in try await useCase(source) }
        #expect(title(result) == "ok")
        #expect(reporter.calls.isEmpty)
    }

    // MARK: - Cancellation

    @Test("a cancelled parse throws CancellationError and is not recorded")
    func cancellationPropagates() async throws {
        let reporter = FakeCrashReporter()
        await #expect(throws: CancellationError.self) {
            _ = try await withUseCase([UseCaseFakeParser(toThrow: CancellationError())], reporter: reporter) { useCase, source in
                try await useCase(source)
            }
        }
        #expect(reporter.calls.isEmpty)
    }

    @Test("a parse in a cancelled task throws CancellationError and is not recorded")
    func cancelledTask() async throws {
        let reporter = FakeCrashReporter()
        let parser = UseCaseFakeParser(checksCancellation: true)
        try await withUseCase([parser], reporter: reporter) { useCase, source in
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await useCase(source)
            }
            await #expect(throws: CancellationError.self) { _ = try await task.value }
        }
        #expect(parser.received.parsedBy.count == 1)
        #expect(reporter.calls.isEmpty)
    }
}
