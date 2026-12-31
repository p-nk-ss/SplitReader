import Foundation

/// Turns a catalog book into a library book and says which one to open (Kotlin
/// `CatalogViewModel.downloadAndOpen`, without its UI state).
///
/// Differs from Android on purpose: the EPUB is fetched to a temp file and handed to
/// `ImportBookUseCase` (which keys it by content and keeps its own copy), then the temp is
/// discarded; there is no `catalog/` folder. Which library book a catalog book became is remembered
/// (`CatalogDownloads`), so "Read" on a book in the library opens it without the network and
/// without counting against the limit. The limit is checked before the download with
/// `canAddNew(nil)`: at the limit nothing is fetched. A download that is no ZIP never reaches the
/// import (`CatalogNotABookError`).
///
/// A book its source gives only in the browser (`CatalogBook.pageUrl`, Standard Ebooks) is never
/// downloaded: in the library (an earlier version downloaded it) it opens as any owned book, else its
/// page is the outcome. The limit is not asked for it; the import of the file the reader then opens asks.
///
/// The library's lock is not held around the download (it can run for minutes). The import takes
/// it and checks the limit again itself, so a slot taken by another add during the download makes
/// the import's `.limitReached`, with no row and no file.
public struct OpenCatalogBookUseCase: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// The book is in the library under `uri`: open it.
        case opened(uri: String)
        /// The book is not in the library and its source gives it only in the browser: open `page`.
        case getInBrowser(page: URL)
        /// The free tier is full and the book is not in the library.
        case limitReached
        /// A user-facing message.
        case failed(message: String)
        /// The system cut the download in the background (`CatalogDownloadCutError`): no file, no
        /// row, nothing to tell; the Catalog starts it again as `CutDownloadRule` decides.
        case cut
    }

    private let catalog: any CatalogRepository
    private let downloads: any CatalogDownloads
    private let importBook: ImportBookUseCase
    private let addBook: AddBookToLibraryUseCase
    private let library: any BookLibraryRepository
    private let files: any BookFiles
    private let crashReporter: any CrashReporter

    public init(
        catalog: any CatalogRepository, downloads: any CatalogDownloads, importBook: ImportBookUseCase,
        addBook: AddBookToLibraryUseCase, library: any BookLibraryRepository, files: any BookFiles,
        crashReporter: any CrashReporter
    ) {
        self.catalog = catalog
        self.downloads = downloads
        self.importBook = importBook
        self.addBook = addBook
        self.library = library
        self.files = files
        self.crashReporter = crashReporter
    }

    /// Throws only `CancellationError`: every other failure is an outcome.
    public func callAsFunction(_ book: CatalogBook) async throws -> Outcome {
        do {
            if let key = downloads.libraryKey(of: book), try await library.exists(key) {
                // Bookkeeping only (the library's order): a failed write does not keep the book shut.
                try? await library.touchBook(key)
                return .opened(uri: key)
            }
            if let page = book.pageUrl { return .getInBrowser(page: page) }
            // A book not known to be in the library is new: at the limit it is not fetched.
            guard try await addBook.canAddNew(nil) else { return .limitReached }
        } catch {
            return try outcome(of: error, book)
        }

        let temp = files.newTemp()
        let imported: Result<ImportBookUseCase.Outcome, any Error>
        do {
            try await catalog.downloadEpub(book, to: temp)
            guard try Self.isZip(temp) else { throw CatalogNotABookError() }
            imported = .success(try await importBook(temp, displayName: Self.displayName(of: book)))
        } catch {
            imported = .failure(error)
        }
        // On every path, a cancelled one too (`discard` never throws).
        await files.discard(temp)

        switch imported {
        case .success(.opened(let uri)):
            downloads.remember(uri, for: book)
            return .opened(uri: uri)
        case .success(.limitReached):
            return .limitReached
        case .success(.failed(let message)):
            return .failed(message: message)
        case .failure(let error):
            return try outcome(of: error, book)
        }
    }

    /// A cancellation (also a step of a cancelled task failing with an error of its own) is
    /// rethrown; a download the system cut is `.cut`, not reported; a source that is down is its
    /// neutral text, and so is a web page sent as the book, not reported; anything else is reported and told in fixed words.
    private func outcome(of error: any Error, _ book: CatalogBook) throws -> Outcome {
        if error is CancellationError || Task.isCancelled { throw CancellationError() }
        if error is CatalogDownloadCutError { return .cut }
        if !(error is CatalogUnavailableError || error is CatalogNotABookError) {
            crashReporter.recordNonFatal(error, message: "Catalog download failed: \(book.id)")
        }
        return .failed(message: CatalogMessages.text(for: error, .download))
    }

    /// `file` starts with a ZIP's "PK".
    private static func isZip(_ file: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try handle.read(upToCount: 2) == Data("PK".utf8)
    }

    /// The name the import sees (Kotlin `EpubDownloader`'s file name): the id with every character
    /// outside `[A-Za-z0-9._-]` replaced by `_` (one per Unicode scalar, as Java's regex goes by
    /// code point), plus ".epub".
    static func displayName(of book: CatalogBook) -> String {
        var name = String.UnicodeScalarView()
        for scalar in book.id.unicodeScalars {
            switch scalar {
            case "A"..."Z", "a"..."z", "0"..."9", ".", "_", "-": name.append(scalar)
            default: name.append("_")
            }
        }
        return String(name) + ".epub"
    }
}
