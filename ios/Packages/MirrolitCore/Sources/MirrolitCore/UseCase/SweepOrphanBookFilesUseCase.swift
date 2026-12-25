import Foundation

/// Removes the book files, covers and pictures in the container that belong to no book the library
/// shows (see `BookFiles.sweepOrphans`). A port of `SweepOrphanBookFilesUseCase.kt`. Such files are
/// left by a parse that was still running when its book was deleted, by an import that was refused
/// (the free limit) or interrupted (the app killed between the copy and the row).
///
/// A Removed book is not in the library: its files went when it was removed, so whatever carries
/// its id now is an orphan too.
///
/// Run once per app start, off the main actor. A start whose library read fails waits for the first
/// good read (the library stream observes again by itself); cancelled before it, it sweeps nothing,
/// and the next start tries again.
public struct SweepOrphanBookFilesUseCase: Sendable {
    private let library: any BookLibraryRepository
    private let files: any BookFiles

    public init(library: any BookLibraryRepository, files: any BookFiles) {
        self.library = library
        self.files = files
    }

    public func callAsFunction() async {
        // No list (only when this task is cancelled), no sweep: with an empty list every book's files
        // would count as orphans.
        var books = library.getAllBooks().makeAsyncIterator()
        guard let current = await books.next() else { return }
        await files.sweepOrphans(current.map(\.uri))
    }
}
