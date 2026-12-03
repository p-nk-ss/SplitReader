import Foundation

/// The one lock of the library's writes: an import (`ImportBookUseCase`, for its whole body), an
/// add (`AddBookToLibraryUseCase.add`) and a delete (`DeleteBookUseCase`, for its whole body) run
/// one at a time, in arrival order. Without it a delete could run while an import of the same book
/// parses -- the row and the book file go, then the import writes the row back over no file.
///
/// The composition root creates one and hands the same instance to all three use cases.
///
/// Not reentrant: an import calls the add's lock-free entry, never `add` itself. A waiter is not
/// woken by cancellation: it gets the lock in its turn and its body sees the cancellation then (a
/// delete that has started runs to its end).
public final class LibraryLock: Sendable {
    private let mutex = AsyncMutex()

    public init() {}

    /// Runs `body` alone, in the caller's isolation.
    func withLock<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        try await mutex.withLock(isolation: isolation, body)
    }
}
