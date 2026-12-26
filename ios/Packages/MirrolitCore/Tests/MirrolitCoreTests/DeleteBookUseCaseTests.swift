import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// A port of `DeleteBookUseCaseTest.kt`. A delete keeps what the reader made in the book -- place,
/// progress, bookmarks, notes -- unless the reader asks to delete that too; the book leaves the
/// library and its files go either way. (The source language the Kotlin test also checks is not in
/// the iOS port's `ReadingPreferences` yet.)
@Suite struct DeleteBookUseCaseTests {
    private let uri = "content://books/x"
    private let other = "content://books/y"
    private let log = CallLog()
    private let library: FakeBookLibraryRepository
    private let prefs = FakeReadingPreferences()
    private let files: FakeBookFiles
    private let useCase: DeleteBookUseCase

    init() {
        library = FakeBookLibraryRepository(log: log)
        library.put(uri)
        library.put(other)
        for u in [uri, other] {
            prefs.saveReadingPosition(u, ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
            prefs.saveProgress(u, 0.5)
            prefs.saveExcerpt(u, "excerpt")
            prefs.markFinished(u)
        }
        files = FakeBookFiles(log: log)
        useCase = DeleteBookUseCase(library: library, preferences: prefs, files: files)
    }

    @Test("a delete keeps the reader's place, progress and chosen language, and still removes the files")
    func keepsReadingData() async throws {
        try await useCase.delete(uri, alsoReadingData: false)

        #expect(try await !library.exists(uri))
        #expect(prefs.getReadingPosition(uri) == ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
        #expect(prefs.getProgress(uri) == 0.5)
        #expect(prefs.getExcerpt(uri) == "excerpt")
        #expect(prefs.isFinished(uri))
        #expect(prefs.forgotten == [])
        #expect(files.deleted == [uri])
    }

    @Test("a delete that keeps the reading data hides the row instead of deleting it")
    func hidesTheRow() async throws {
        try await useCase.delete(uri, alsoReadingData: false)

        #expect(log.entries == ["hide \(uri)", "files \(uri)"])
        #expect(library.removed == [uri])
    }

    @Test("a failed remove leaves the book whole")
    func failedRemove() async throws {
        library.failDelete = FakeFailure("db")

        await #expect(throws: FakeFailure("db")) { try await useCase.delete(uri, alsoReadingData: false) }
        #expect(try await library.exists(uri))
        #expect(files.deleted == [])
    }

    @Test("deleting a book with its reading data removes its row, everything remembered about it and its files")
    func deletesEverything() async throws {
        try await useCase.delete(uri, alsoReadingData: true)

        #expect(try await !library.exists(uri))
        #expect(library.removed == [])
        #expect(prefs.getReadingPosition(uri) == ReadingPosition.START)
        #expect(prefs.getProgress(uri) == nil)
        #expect(prefs.getExcerpt(uri) == nil)
        #expect(!prefs.isFinished(uri))
        #expect(files.deleted == [uri])
    }

    @Test("another book is untouched")
    func otherUntouched() async throws {
        try await useCase.delete(uri, alsoReadingData: true)

        #expect(try await library.exists(other))
        #expect(prefs.getReadingPosition(other) == ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
        #expect(prefs.isFinished(other))
        #expect(files.deleted == [uri])
    }

    @Test("the row goes first, so a failed delete leaves the book whole")
    func rowFirst() async throws {
        library.failDelete = FakeFailure("db")

        await #expect(throws: FakeFailure("db")) { try await useCase.delete(uri, alsoReadingData: true) }
        #expect(prefs.getReadingPosition(uri) == ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
        #expect(files.deleted == [])
    }

    @Test("files that cannot be removed do not fail the delete")
    func filesFailure() async throws {
        files.fail = true

        try await useCase.delete(uri, alsoReadingData: true)

        #expect(try await !library.exists(uri))
        #expect(prefs.forgotten == [uri])
    }

    @Test("a delete that has started finishes even when its caller is cancelled")
    func finishesWhenCancelled() async throws {
        // Cancels the caller from inside the first step: the rest must still run.
        let log = CallLog()
        let library = CancellingLibrary(log: log)
        library.put(uri)
        let files = FakeBookFiles(log: log)
        files.skipWhenCancelled = true
        let prefs = FakeReadingPreferences()
        let useCase = DeleteBookUseCase(library: library, preferences: prefs, files: files)
        let uri = self.uri

        let caller = Task { try await useCase.delete(uri, alsoReadingData: true) }
        library.onDelete = { caller.cancel() }
        library.start.open()
        try await caller.value

        #expect(caller.isCancelled)
        #expect(log.entries == ["row \(uri)", "files \(uri)"])
        #expect(prefs.forgotten == [uri])
    }

    @Test("a delete waits for the library's lock, and runs to its end when its caller is cancelled while it waits")
    func waitsForTheLockEvenWhenCancelled() async throws {
        let lock = LibraryLock()
        let useCase = DeleteBookUseCase(library: library, preferences: prefs, files: files, lock: lock)
        let holderGate = Gate()
        let holder = Task { await lock.withLock { await holderGate.wait() } }
        await eventually { holderGate.reached }
        let uri = self.uri

        let caller = Task { try await useCase.delete(uri, alsoReadingData: true) }
        // No signal: the delete queues in the lock inside its own unstructured task, and the lock
        // reports no waiter count (a production seam not added here).
        await settle(.milliseconds(50))
        #expect(log.entries == [], "the delete waits while the lock is held")
        caller.cancel()
        holderGate.open()
        await holder.value
        try await caller.value

        #expect(log.entries == ["row \(uri)", "files \(uri)"])
        #expect(prefs.forgotten == [uri])
    }

    @Test("two deletes at once both end")
    func twoDeletesAtOnce() async throws {
        let useCase = DeleteBookUseCase(library: library, preferences: prefs, files: files, lock: LibraryLock())
        let uri = self.uri, other = self.other

        async let first: Void = useCase.delete(uri, alsoReadingData: false)
        async let second: Void = useCase.delete(other, alsoReadingData: true)
        _ = try await (first, second)

        #expect(Set(log.entries) == ["hide \(uri)", "files \(uri)", "row \(other)", "files \(other)"])
        #expect(log.entries.count == 4)
        #expect(try await library.bookCount() == 0)
    }
}

/// A library whose `deleteBook` waits for `start`, then runs `onDelete` (the test cancels the
/// caller there) after deleting the row.
private final class CancellingLibrary: BookLibraryRepository, @unchecked Sendable {
    private let inner: FakeBookLibraryRepository
    let start = Gate()
    private let lock = NSLock()
    private var _onDelete: @Sendable () -> Void = {}

    var onDelete: @Sendable () -> Void {
        get { lock.withLock { _onDelete } }
        set { lock.withLock { _onDelete = newValue } }
    }

    init(log: CallLog) { inner = FakeBookLibraryRepository(log: log) }

    func put(_ uri: String) { inner.put(uri) }

    func getAllBooks() -> AsyncStream<[LibraryBook]> { inner.getAllBooks() }
    func allBooks() async throws -> [LibraryBook] { try await inner.allBooks() }
    func saveBook(_ book: Book) async throws { try await inner.saveBook(book) }
    func touchBook(_ uri: String) async throws { try await inner.touchBook(uri) }
    func removeBook(_ uri: String) async throws { try await inner.removeBook(uri) }
    func deleteBook(_ uri: String) async throws {
        await start.wait()
        try await inner.deleteBook(uri)
        onDelete()
    }
    func bookCount() async throws -> Int { try await inner.bookCount() }
    func exists(_ uri: String) async throws -> Bool { try await inner.exists(uri) }
    func stored(_ uri: String) async throws -> StoredBook? { try await inner.stored(uri) }
}
