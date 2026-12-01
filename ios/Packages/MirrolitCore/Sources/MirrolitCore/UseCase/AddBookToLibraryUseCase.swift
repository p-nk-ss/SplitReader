import Foundation

/// The single chokepoint for adding a book to the library, enforcing the free-tier limit. A port of
/// `AddBookToLibraryUseCase.kt`.
///
/// The limit is on the *current* number of books in the library (per device, not per account), so:
///  - re-opening a book already in the library never counts as "new" (it's an upsert) -- the same
///    file is the same book by construction on iOS (its uri is its content key),
///  - a deleted book is not in the library, even when its bookmarks and notes were kept: it frees its
///    slot, and adding it again is "new" and needs one (see `DeleteBookUseCase`), and
///  - a reinstall wipes books to zero and the count resets with them -- there's no lifetime tally to game.
///
/// Premium users (see `EntitlementRepository`) bypass the limit entirely.
///
/// One `add` runs at a time (Android: `SameBook.exclusive`): two adds at the last free slot must
/// not both count the books before either saves.
public actor AddBookToLibraryUseCase {
    public static let FREE_BOOK_LIMIT = 3

    /// Outcome of trying to add a book to the library.
    public enum AddResult: Equatable, Sendable {
        case added
        case limitReached
    }

    private let library: any BookLibraryRepository
    private let entitlement: any EntitlementRepository
    private let mutex = AsyncMutex()

    public init(library: any BookLibraryRepository, entitlement: any EntitlementRepository) {
        self.library = library
        self.entitlement = entitlement
    }

    /// Saves `book` if allowed, otherwise returns `.limitReached` without saving.
    public func add(_ book: Book) async throws -> AddResult {
        try await mutex.withLock {
            let inLibrary = try await library.stored(book.filePath).map { !$0.removed } ?? false
            if !inLibrary, await !entitlement.isPremium(), try await library.bookCount() >= Self.FREE_BOOK_LIMIT {
                return .limitReached
            }
            try await library.saveBook(book)
            return .added
        }
    }

    /// Cheap pre-check to avoid an expensive parse when already at the limit. `uri` is the target
    /// book's identity if known (so re-imports of an owned book are allowed); pass nil when it isn't
    /// yet known -- `add` re-checks authoritatively before saving either way.
    public func canAddNew(_ uri: String?) async throws -> Bool {
        if await entitlement.isPremium() { return true }
        if let uri, try await library.exists(uri) { return true }
        return try await library.bookCount() < Self.FREE_BOOK_LIMIT
    }
}
