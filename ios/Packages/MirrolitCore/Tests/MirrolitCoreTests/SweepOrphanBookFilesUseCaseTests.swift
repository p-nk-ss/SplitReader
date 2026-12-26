import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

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
        // In the library's order: most recently opened (here: saved) first.
        #expect(files.sweeps == [["content://books/y", "content://books/x"]])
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

    /// No list, no sweep: with an empty list every book's files would count as orphans. The sweep
    /// reads the library once and does not wait for a database that cannot be read: the imports and
    /// the catalog downloads wait for the sweep.
    @Test("a library that can not be read sweeps nothing, and the sweep ends")
    func unreadableLibrary() async {
        library.failRead = FakeFailure("disk I/O error")
        let ended = CallLog()
        let task = Task { [sweep] in
            await sweep()
            ended.add("ended")
        }
        defer { task.cancel() }
        await eventually { ended.entries == ["ended"] }
        #expect(files.sweeps == [])
    }
}
