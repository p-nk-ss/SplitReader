import Foundation
import Testing
@testable import MirrolitCore

/// A port of `SweepOrphanBookFilesUseCaseTest.kt`.
@Suite struct SweepOrphanBookFilesUseCaseTests {
    private let library = FakeBookLibraryRepository()
    private let files = FakeBookFiles()

    init() {
        library.put("content://books/x")
        library.put("content://books/y")
    }

    private var sweep: SweepOrphanBookFilesUseCase { SweepOrphanBookFilesUseCase(library: library, files: files) }

    @Test("the sweep keeps the books the library shows")
    func keepsLibraryBooks() async {
        await sweep()
        #expect(files.sweeps == [["content://books/x", "content://books/y"]])
    }

    /// Its files were deleted when it was removed; whatever is there now was written by a parse that outlived it.
    @Test("a removed book is not kept -- only its reading data is")
    func removedBookNotKept() async throws {
        try await library.removeBook("content://books/x")
        await sweep()
        #expect(files.sweeps == [["content://books/y"]])
    }

    @Test("a sweep that fails is not an error -- it runs again on the next start")
    func failingSweep() async {
        files.failSweep = true
        await sweep()
        #expect(files.sweeps == [])
    }

    /// No list, no sweep: with an empty list every book's files would count as orphans. (iOS: the
    /// library stream ends without a value only when the sweeping task is cancelled — a failed read
    /// is observed again — and it cannot throw; the fake ends at once.)
    @Test("a library that can not be read sweeps nothing")
    func unreadableLibrary() async {
        library.unreadable = true
        await sweep()
        #expect(files.sweeps == [])
    }
}
