import Foundation

/// Imports a book file the reader picked (Files, "Open in Mirrolit") into the library and says
/// whether to open it. iOS only: Android reads a picked file where it is (`HomeViewModel.openBook`
/// gates, parses and adds); iOS owns a copy, so a book is keyed by its content from the start and
/// the same file is the same book by construction (see `CONTEXT.md` "Same book").
///
/// The sequence: copy the file into the container (unwrapping a `.fb2.zip`), key it by content,
/// refuse it at the free limit before any parse, keep the owned copy `books/<key>.<ext>` (an
/// existing one wins), parse it, add it. A failed or cancelled import of a book that is not in the
/// library leaves nothing behind; of a library book, it touches nothing of it.
///
/// One import runs at a time: a second call waits for the first, so the same file imported twice
/// at once is one card and one file.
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
    private let mutex = AsyncMutex()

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
    }

    /// Imports `source`, named `displayName` (the name the reader sees; it picks the parser and the
    /// stored extension). Throws only `CancellationError`, after cleaning up.
    public func callAsFunction(_ source: URL, displayName: String) async throws -> Outcome {
        try await mutex.withLock {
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
        var name = displayName
        var file = try await files.copyIncoming(source)
        cleanup.temps = [file]
        if name.kotlinHasSuffixIgnoringCase(".fb2.zip") {
            let unwrapped = files.newTemp()
            cleanup.temps.append(unwrapped)
            try unwrapFb2Zip(file, to: unwrapped, maxBytes: maxUnwrappedBytes)
            await files.discard(file)
            cleanup.temps = [unwrapped]
            file = unwrapped
            name = String(name.unicodeScalars.dropLast(".zip".unicodeScalars.count))
        }
        guard let key = await keys.keyOf(file) else {
            await clean(cleanup)
            return .failed(message: "Cannot open file")
        }
        guard try await addBook.canAddNew(key) else {
            await clean(cleanup)
            return .limitReached
        }
        let owned: URL
        if let existing = await files.bookFile(for: key) {
            await clean(cleanup)
            cleanup.temps = []
            owned = existing
        } else {
            cleanup.key = key // before the move: a cancelled adopt may have moved it already
            owned = try await files.adopt(file, key: key, ext: storedExtension(forDisplayName: name, supported: parse.supportedExtensions))
            cleanup.temps = []
        }
        cleanup.key = key
        switch try await parse(BookSource(file: owned, fileName: name, key: key)) {
        case .error(let message):
            await clean(cleanup)
            return .failed(message: message)
        case .success(let book):
            switch try await addBook.add(book) {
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
