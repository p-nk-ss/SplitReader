import Foundation

/// Imports a book file the reader picked (Files, "Open in Mirrolit") into the library and says
/// whether to open it. iOS only: Android reads a picked file where it is (`HomeViewModel.openBook`
/// gates, parses and adds); iOS owns a copy, so a book is keyed by its content from the start and
/// the same file is the same book by construction (see `CONTEXT.md` "Same book").
///
/// The sequence: refuse a file no parser takes (name and header, before anything is copied), copy
/// the file into the container (unwrapping a `.fb2.zip`), key it by content,
/// refuse it at the free limit before any parse, keep the owned copy `books/<key>.<ext>` (an
/// existing one wins, unless it is an orphan under another extension), parse it, add it. A failed
/// or cancelled import of a book that is not in the library leaves nothing behind; of a library
/// book, it touches nothing of it.
///
/// One import runs at a time, and never beside an add or a delete: the whole import holds the
/// library's `LibraryLock` (the one its `AddBookToLibraryUseCase` holds, shared with
/// `DeleteBookUseCase`). So the same file imported twice at once is one card and one file, and a
/// delete of a book being imported again waits for that import to end.
public actor ImportBookUseCase {
    public enum Outcome: Equatable, Sendable {
        /// The book is in the library under `uri` (its content key): open it.
        case opened(uri: String)
        /// The free tier is full and the book is not in the library.
        case limitReached
        /// A user-facing message.
        case failed(message: String)
    }

    private let files: any BookFiles
    private let keys: any BookContentKeys
    private let library: any BookLibraryRepository
    private let addBook: AddBookToLibraryUseCase
    private let parse: ParseBookUseCase
    private let maxUnwrappedBytes: Int64
    /// The library's one lock: `addBook`'s, so an import and its add can never hold different ones.
    public nonisolated let lock: LibraryLock

    /// `maxUnwrappedBytes` bounds the FB2 unwrapped from a `.fb2.zip`: the parsers' text budget
    /// (`ParserEnvironment.textBudget`). The stored copy's extension is chosen among `parse`'s
    /// `supportedExtensions`.
    public init(
        files: any BookFiles,
        keys: any BookContentKeys,
        library: any BookLibraryRepository,
        addBook: AddBookToLibraryUseCase,
        parse: ParseBookUseCase,
        maxUnwrappedBytes: Int64
    ) {
        self.files = files
        self.keys = keys
        self.library = library
        self.addBook = addBook
        self.parse = parse
        self.maxUnwrappedBytes = maxUnwrappedBytes
        lock = addBook.lock
    }

    /// A zipped FB2's name ends with this after a dot; the import unwraps it.
    private static let zippedFb2 = "fb2.zip"

    /// The extensions of the files an import takes, without the dot: every parser's, and `fb2.zip`.
    /// The file picker offers these. A file under another name is still judged by its content.
    public nonisolated var fileExtensions: [String] { parse.supportedExtensions + [Self.zippedFb2] }

    /// Imports `source`, named `displayName` (the name the reader sees; it picks the parser and the
    /// stored extension). Throws only `CancellationError`, after cleaning up.
    public func callAsFunction(_ source: URL, displayName: String) async throws -> Outcome {
        try await lock.withLock {
            var cleanup = Cleanup()
            do {
                return try await run(source, displayName: displayName, &cleanup)
            } catch is CancellationError {
                await clean(cleanup)
                throw CancellationError()
            } catch {
                await clean(cleanup)
                // A step of a cancelled import may fail with an error of its own (a copy cut short).
                if Task.isCancelled { throw CancellationError() }
                return .failed(message: ParseBookUseCase.friendlyMessage(error))
            }
        }
    }

    /// What a failed import must undo: temps not yet adopted, and the key whose owned files go
    /// unless the book is in the library.
    private struct Cleanup {
        var temps: [URL] = []
        var key: String?
    }

    private func run(_ source: URL, displayName: String, _ cleanup: inout Cleanup) async throws -> Outcome {
        // A queued import cancelled while it waited for the lock starts nothing.
        try Task.checkCancellation()
        // A file no parser takes (a mis-picked video) is refused before it is copied and hashed,
        // with the message its parse would give. A `.fb2.zip` is judged after it is unwrapped. A
        // file whose header cannot be read is not judged: the copy fails with the real error,
        // before it creates anything.
        if !displayName.kotlinHasSuffixIgnoringCase(".\(Self.zippedFb2)"),
           parse.selection(file: source, fileName: displayName) == .unsupported {
            return .failed(message: parse.unsupportedFormatMessage(displayName))
        }
        var name = displayName
        var file = try await files.copyIncoming(source)
        cleanup.temps = [file]
        if name.kotlinHasSuffixIgnoringCase(".\(Self.zippedFb2)") {
            let unwrapped = files.newTemp()
            cleanup.temps.append(unwrapped)
            try unwrapFb2Zip(file, to: unwrapped, maxBytes: maxUnwrappedBytes)
            await files.discard(file)
            cleanup.temps = [unwrapped]
            file = unwrapped
            name = String(name.unicodeScalars.dropLast(".zip".unicodeScalars.count))
        }
        guard let key = await keys.keyOf(file) else {
            // A read cut short by a cancel has no key either: that import was cancelled, it did
            // not fail (the caller's catch cleans up).
            try Task.checkCancellation()
            await clean(cleanup)
            return .failed(message: "Cannot open file")
        }
        guard try await addBook.canAddNew(key) else {
            await clean(cleanup)
            return .limitReached
        }
        // Always through adopt, even when the key is owned already: it keeps that copy, discards
        // the temp and dates the kept copy now, so the orphan sweep leaves it to this import.
        cleanup.key = key // before the move: a cancelled adopt may have moved it already
        let ext = storedExtension(forDisplayName: name, supported: parse.supportedExtensions)
        // An orphan copy under another extension (an import under a wrong name, killed after its
        // adopt) goes, so this one is kept under its own name: kept, it would be opened by its stored
        // name later. A library book's copy is never replaced (nor when the library cannot say).
        if let existing = await files.bookFile(for: key),
           !scalarsEqual(existing.lastPathComponent, "\(key).\(ext)"),
           (try? await library.exists(key)) == false {
            await files.deleteFor(key)
        }
        let owned = try await files.adopt(file, key: key, ext: ext)
        cleanup.temps = []
        switch try await parse(BookSource(file: owned, fileName: name, key: key)) {
        case .error(let message):
            // A parse cut short by a cancel may fail with an error of its own: that import was
            // cancelled, it did not fail (the caller's catch cleans up).
            try Task.checkCancellation()
            await clean(cleanup)
            return .failed(message: message)
        case .success(let book):
            switch try await addBook.addHoldingLock(book) {
            case .limitReached:
                await clean(cleanup)
                return .limitReached
            case .added:
                return .opened(uri: key)
            }
        }
    }

    /// Discards the temps; deletes the key's owned files unless the book is in the library. A
    /// library that cannot say keeps the files: the orphan sweep removes them if they are orphans.
    ///
    /// Runs in an unstructured task, so a cancelled import still cleans up: in the cancelled task
    /// itself the library's reads throw `CancellationError` (GRDB's async accesses do), and the
    /// adopted file of a new book would be kept.
    private func clean(_ cleanup: Cleanup) async {
        let files = files, library = library
        await Task {
            for temp in cleanup.temps { await files.discard(temp) }
            if let key = cleanup.key, (try? await library.exists(key)) == false {
                await files.deleteFor(key)
            }
        }.value
    }
}
