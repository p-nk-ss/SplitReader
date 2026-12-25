import Foundation

/// Removes the book files, covers and pictures in the container that belong to no book the library
/// shows (see `BookFiles.sweepOrphans`). A port of `SweepOrphanBookFilesUseCase.kt`. Such files are
/// left by a parse that was still running when its book was deleted, by an import that was refused
/// (the free limit) or interrupted (the app killed between the copy and the row).
///
/// A Removed book is not in the library: its files went when it was removed, so whatever carries
/// its id now is an orphan too.
///
/// Run once per app start, off the main actor. The library is read once (`allBooks`, not the stream,
/// which waits through a failed read): imports and catalog downloads wait for this sweep, so a start
/// whose library read fails (or is cancelled) sweeps nothing and ends, and the next start tries again.
public struct SweepOrphanBookFilesUseCase: Sendable {
    private let library: any BookLibraryRepository
    private let files: any BookFiles

    public init(library: any BookLibraryRepository, files: any BookFiles) {
        self.library = library
        self.files = files
    }

    public func callAsFunction() async {
        // No list, no sweep: with an empty list every book's files would count as orphans.
        guard let current = try? await library.allBooks() else { return }
        await files.sweepOrphans(current.map(\.uri))
    }
}
