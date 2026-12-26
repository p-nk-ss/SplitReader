import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// The Library's view model over the fakes. Ports of `HomeImportLoadingTest.kt`, `HomeErrorTest.kt`
/// (the error case) and `HomeDeleteBookTest.kt`, plus the shelves, search, the free limit and the
/// startup sweep.
@MainActor
struct LibraryViewModelTests {
    // ── Import ──────────────────────────────────────────────────────────────

    /// Importing a book must not flash "Your library is empty" between the parse and the reader:
    /// loading ends only once the book is in the library list.
    @Test("the screen stays in loading until the imported book is saved")
    func loadingUntilListed() async throws {
        let gate = Gate()
        let h = try LibraryHarness(library: FakeBookLibraryRepository(saveGate: gate, listsSaves: false))
        defer { h.close() }
        let file = try h.incoming()

        let task = h.viewModel.importBook(file, displayName: "import.epub")
        // The import is held at the save; loading is the count of running imports, so it lasts until
        // that import ends.
        await eventually { gate.reached }
        #expect(
            h.viewModel.isLoading,
            "The book is still being saved, so the library is still empty: the screen must keep its loading state.")

        gate.open()
        // No signal: nothing says the import has gone from the save to its wait for the list (seam: a
        // probe of the import's phase).
        await settle()
        #expect(h.viewModel.isLoading, "The book is saved but not in the library list yet: the screen must stay in loading.")
        #expect(h.viewModel.openedBook == nil)

        let uri = contentKey(try Data(contentsOf: file))
        h.library.put(uri)
        await task.value
        #expect(!h.viewModel.isLoading)
        #expect(h.viewModel.openedBook == uri)
    }

    @Test("an imported book that never shows in the list ends loading after the wait", .timeLimit(.minutes(1)))
    func loadingIsBounded() async throws {
        let h = try LibraryHarness(library: FakeBookLibraryRepository(listsSaves: false), libraryWait: .milliseconds(200))
        defer { h.close() }
        let file = try h.incoming()

        await h.viewModel.importBook(file, displayName: "import.epub").value

        #expect(!h.viewModel.isLoading)
        #expect(h.viewModel.openedBook == contentKey(try Data(contentsOf: file)))
    }

    /// The later import is refused (the free tier is full after the first): the first book must not
    /// open either, since a later import was asked for while it ran.
    @Test("of two queued imports only the later one may open its book")
    func laterImportOpens() async throws {
        let library = FakeBookLibraryRepository()
        library.put(key(1))
        library.put(key(2))
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        let first = try h.incoming("first.epub", content: Data("first".utf8))
        let second = try h.incoming("second.epub", content: Data("second".utf8))

        let firstTask = h.viewModel.importBook(first, displayName: "first.epub")
        let secondTask = h.viewModel.importBook(second, displayName: "second.epub")
        await firstTask.value
        await secondTask.value

        #expect(h.viewModel.books.contains { $0.uri == contentKey(Data("first".utf8)) })
        #expect(h.viewModel.showLimitReached)
        #expect(h.viewModel.openedBook == nil, "a later import was queued: the first book must not open")
    }

    /// Two imports asked for at once must not overtake each other: with one free slot left, the
    /// first one asked for gets it. Both wait for the startup sweep, whose waiters are not resumed in
    /// the order they came; several rounds run.
    @Test("imports run in the order they were asked for")
    func importsKeepTheirOrder() async throws {
        for round in 0..<10 {
            let library = FakeBookLibraryRepository()
            library.put(key(1))
            library.put(key(2))
            let sweepGate = Gate()
            let h = try LibraryHarness(library: library, startupSweep: Task { await sweepGate.wait() })
            defer { h.close() }
            let first = try h.incoming("first.epub", content: Data("first \(round)".utf8))
            let second = try h.incoming("second.epub", content: Data("second \(round)".utf8))

            let firstTask = h.viewModel.importBook(first, displayName: "first.epub")
            let secondTask = h.viewModel.importBook(second, displayName: "second.epub")
            // Not before a rule: time for both imports to queue behind the sweep; one that queues late
            // takes the slot second and fails the test, never passes it.
            await settle(.milliseconds(50))
            sweepGate.open()
            await firstTask.value
            await secondTask.value

            let uris = Set(h.viewModel.books.map(\.uri))
            #expect(uris.contains(contentKey(Data("first \(round)".utf8))), "round \(round): the first import must get the slot")
            #expect(!uris.contains(contentKey(Data("second \(round)".utf8))), "round \(round)")
        }
    }

    @Test("an import asked not to open its book only adds it")
    func importWithoutOpening() async throws {
        let h = try LibraryHarness()
        defer { h.close() }
        let file = try h.incoming()

        await h.viewModel.importBook(file, displayName: "import.epub", opensBook: false).value

        #expect(h.viewModel.openedBook == nil)
        #expect(h.viewModel.books.map(\.uri) == [contentKey(try Data(contentsOf: file))])
        #expect(!h.viewModel.isLoading)
    }

    @Test("an import waits for the startup sweep before it touches the files")
    func importWaitsForTheSweep() async throws {
        let sweepGate = Gate()
        let sweep = Task { await sweepGate.wait() }
        let h = try LibraryHarness(startupSweep: sweep)
        defer { h.close() }

        let task = h.viewModel.importBook(try h.incoming(), displayName: "import.epub")
        await eventually { sweepGate.reached }
        // No signal: the import waits for the sweep task's value; nothing says it has reached that wait
        // rather than not started (seam: a probe of the import's phase).
        await settle()
        #expect(h.files.copies == 0, "the sweep is still running: the import must not have copied anything")
        #expect(h.viewModel.isLoading)

        sweepGate.open()
        await task.value
        #expect(h.files.copies == 1)
        #expect(h.viewModel.books.map(\.uri) == [h.viewModel.openedBook])
    }

    // ── Cancel ──────────────────────────────────────────────────────────────

    @Test("cancel ends loading, opens nothing, shows no error")
    func cancelEndsLoading() async throws {
        let gate = Gate()
        let h = try LibraryHarness(parser: FakeBookParser(gate: gate))
        defer { h.close() }

        let task = h.viewModel.importBook(try h.incoming(), displayName: "import.epub")
        await eventually { gate.reached }
        #expect(h.viewModel.isLoading)
        h.viewModel.cancelImports()
        await eventually { !h.viewModel.isLoading }
        gate.open() // a cancel that did not reach the parse must not hang the test
        await task.value

        #expect(h.viewModel.openedBook == nil)
        #expect(h.viewModel.errorMessage == nil)
        #expect(!h.viewModel.showLimitReached)
        #expect(h.viewModel.books.isEmpty)
        #expect(h.bookFiles == [], "nothing kept: no temp, no owned copy")
    }

    @Test("cancel with two imports queued ends both")
    func cancelEndsQueuedImports() async throws {
        let gate = Gate()
        let h = try LibraryHarness(parser: FakeBookParser(gate: gate))
        defer { h.close() }

        let first = h.viewModel.importBook(try h.incoming("first.epub", content: Data("first".utf8)), displayName: "first.epub")
        let second = h.viewModel.importBook(try h.incoming("second.epub", content: Data("second".utf8)), displayName: "second.epub")
        await eventually { gate.reached }
        h.viewModel.cancelImports()
        await eventually { !h.viewModel.isLoading }
        gate.open()
        await first.value
        await second.value

        #expect(h.files.copies == 1, "the queued import never started")
        #expect(h.viewModel.openedBook == nil)
        #expect(h.viewModel.errorMessage == nil)
        #expect(h.viewModel.books.isEmpty)
        #expect(h.bookFiles == [])
    }

    @Test("after a cancel the screen says cancelling until the imports have ended")
    func cancellingUntilEnded() async throws {
        let gate = Gate()
        let h = try LibraryHarness(parser: FakeBookParser(gate: gate))
        defer { h.close() }
        #expect(!h.viewModel.isCancelling)
        h.viewModel.cancelImports()
        #expect(!h.viewModel.isCancelling, "nothing to cancel")

        let task = h.viewModel.importBook(try h.incoming(), displayName: "import.epub")
        await eventually { gate.reached }
        h.viewModel.cancelImports()
        #expect(h.viewModel.isCancelling)
        #expect(h.viewModel.isLoading, "the cancelled import has not ended yet")
        await eventually { !h.viewModel.isLoading }
        gate.open()
        await task.value

        #expect(!h.viewModel.isCancelling)
    }

    /// The book is added, but the list has not shown it yet: the import waits for the list and is
    /// cancelled there.
    @Test("a cancel while the import waits for the list opens nothing and ends loading")
    func cancelWhileAwaitingTheList() async throws {
        let gate = Gate()
        let h = try LibraryHarness(
            library: FakeBookLibraryRepository(saveGate: gate, listsSaves: false), libraryWait: .seconds(30))
        defer { h.close() }

        let task = h.viewModel.importBook(try h.incoming(), displayName: "import.epub")
        await eventually { gate.reached }
        gate.open()
        // No signal: the cancel must land while the import waits for the list; nothing says it has
        // reached that wait (seam: a probe of the import's phase). Landing earlier, it also opens nothing.
        await settle(.milliseconds(100))
        #expect(h.viewModel.isLoading)
        h.viewModel.cancelImports()
        await eventually { !h.viewModel.isLoading }
        await task.value

        #expect(h.viewModel.openedBook == nil)
        #expect(h.viewModel.errorMessage == nil)
        #expect(!h.viewModel.isCancelling)
    }

    /// A parse that fails as it is cancelled returns a failure, not a cancellation: the cancel wins.
    @Test("an import that fails as it is cancelled shows no error")
    func failureAfterCancelIsQuiet() async throws {
        let gate = Gate()
        let parser = FakeBookParser(failure: FakeFailure("This book is broken."), gate: gate, checksCancellation: false)
        let h = try LibraryHarness(parser: parser)
        defer { h.close() }

        let task = h.viewModel.importBook(try h.incoming(), displayName: "import.epub")
        await eventually { gate.reached }
        h.viewModel.cancelImports()
        await task.value

        #expect(h.viewModel.errorMessage == nil)
        #expect(!h.viewModel.isLoading)
    }

    @Test("an import started after a cancel runs normally")
    func importAfterCancel() async throws {
        let gate = Gate()
        let h = try LibraryHarness(parser: FakeBookParser(gate: gate))
        defer { h.close() }
        let first = h.viewModel.importBook(try h.incoming("first.epub", content: Data("first".utf8)), displayName: "first.epub")
        await eventually { gate.reached }
        h.viewModel.cancelImports()
        gate.open()
        await first.value

        let second = try h.incoming("second.epub", content: Data("second".utf8))
        await h.viewModel.importBook(second, displayName: "second.epub").value

        let key = contentKey(Data("second".utf8))
        #expect(h.viewModel.openedBook == key)
        #expect(h.viewModel.books.map(\.uri) == [key])
        #expect(!h.viewModel.isLoading)
    }

    @Test("an error is shown, and OK dismisses it")
    func errorShownAndDismissed() async throws {
        let h = try LibraryHarness(parser: FakeBookParser(failure: FakeFailure("This book is broken.")))
        defer { h.close() }

        await h.viewModel.importBook(try h.incoming(), displayName: "import.epub").value

        #expect(h.viewModel.errorMessage == "This book is broken.")
        #expect(h.viewModel.errorTitle == "Can't open this book")
        #expect(!h.viewModel.isLoading)
        #expect(h.viewModel.openedBook == nil)
        h.viewModel.dismissError()
        #expect(h.viewModel.errorMessage == nil)
    }

    @Test("the limit shows the Library is full alert and no error")
    func limitShowsAlert() async throws {
        let library = FakeBookLibraryRepository()
        for n in 1...3 { library.put(key(n)) }
        let h = try LibraryHarness(library: library)
        defer { h.close() }

        await h.viewModel.importBook(try h.incoming(), displayName: "import.epub").value

        #expect(h.viewModel.showLimitReached)
        #expect(h.viewModel.errorMessage == nil)
        #expect(!h.viewModel.isLoading)
        #expect(h.viewModel.openedBook == nil)
        #expect(try await library.bookCount() == 3)
    }

    @Test("a book opened from the library is touched, then opened")
    func openFromLibrary() async throws {
        let library = FakeBookLibraryRepository()
        library.put(key(1))
        let h = try LibraryHarness(library: library)
        defer { h.close() }

        await h.viewModel.openBookFromLibrary(key(1)).value

        #expect(library.touched == [key(1)])
        #expect(h.viewModel.openedBook == key(1))
    }

    // ── Delete (HomeDeleteBookTest.kt) ──────────────────────────────────────

    @Test("deleting a book from the library keeps its position and deletes its files")
    func deleteKeepsPosition() async throws {
        let library = FakeBookLibraryRepository()
        library.put(key(1))
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        h.preferences.saveReadingPosition(key(1), ReadingPosition(chapter: 3, paragraph: 7, offset: 42))

        await h.viewModel.deleteBook(key(1), alsoReadingData: false).value

        #expect(try await library.exists(key(1)) == false)
        #expect(h.preferences.getReadingPosition(key(1)) == ReadingPosition(chapter: 3, paragraph: 7, offset: 42))
        #expect(h.files.deleted == [key(1)])
    }

    @Test("deleting a book with its reading data forgets its position and deletes its files")
    func deleteForgetsPosition() async throws {
        let library = FakeBookLibraryRepository()
        library.put(key(1))
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        h.preferences.saveReadingPosition(key(1), ReadingPosition(chapter: 3, paragraph: 7, offset: 42))

        await h.viewModel.deleteBook(key(1), alsoReadingData: true).value

        #expect(try await library.exists(key(1)) == false)
        #expect(h.preferences.getReadingPosition(key(1)) == .START)
        #expect(h.files.deleted == [key(1)])
    }

    // ── Failures (ruling R13) ───────────────────────────────────────────────

    @Test("a failed delete is shown as Can't delete this book and reported; the book stays")
    func failedDelete() async throws {
        let library = FakeBookLibraryRepository(failDelete: FakeFailure("The disk is busy."))
        library.put(key(1))
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        await eventually { h.viewModel.books.count == 1 }

        await h.viewModel.deleteBook(key(1), alsoReadingData: false).value

        #expect(h.viewModel.errorTitle == "Can't delete this book")
        #expect(h.viewModel.errorMessage == "The disk is busy.")
        #expect(h.viewModel.books.map(\.uri) == [key(1)])
        #expect(h.crashReporter.calls.map { ($0.error as? FakeFailure)?.message } == ["The disk is busy."])
        #expect(h.files.deleted == [])
    }

    @Test("a cancelled delete or touch is neither shown nor reported")
    func cancellationIsQuiet() async throws {
        let library = FakeBookLibraryRepository(failDelete: CancellationError(), failTouch: CancellationError())
        library.put(key(1))
        let h = try LibraryHarness(library: library)
        defer { h.close() }

        await h.viewModel.deleteBook(key(1), alsoReadingData: true).value
        await h.viewModel.openBookFromLibrary(key(1)).value

        #expect(h.viewModel.errorMessage == nil)
        #expect(h.crashReporter.calls.isEmpty)
    }

    @Test("a failed touch is reported and the book still opens")
    func failedTouch() async throws {
        let library = FakeBookLibraryRepository(failTouch: FakeFailure("locked"))
        library.put(key(1))
        let h = try LibraryHarness(library: library)
        defer { h.close() }

        await h.viewModel.openBookFromLibrary(key(1)).value

        #expect(h.viewModel.openedBook == key(1))
        #expect(h.viewModel.errorMessage == nil)
        #expect(h.crashReporter.calls.map { ($0.error as? FakeFailure)?.message } == ["locked"])
    }

    @Test("a file picker failure shows Can't open this book with its text")
    func pickerFailure() async throws {
        let h = try LibraryHarness()
        defer { h.close() }

        h.viewModel.pickerFailed(FakeFailure("The file is not available."))

        #expect(h.viewModel.errorTitle == "Can't open this book")
        #expect(h.viewModel.errorMessage == "The file is not available.")
        h.viewModel.dismissError()
        #expect(h.viewModel.errorMessage == nil)
    }

    // ── Shelves and search ──────────────────────────────────────────────────

    /// A database still opening, or one whose first read failed (Data observes it again): no list
    /// yet is "still loading", never "empty" (the user's answer of 2026-12-25, Q5).
    @Test("no list yet: still loading, neither the empty state nor the grid, until the first list arrives")
    func noListYetIsLoading() async throws {
        let library = FakeBookLibraryRepository(quietUntilPut: true)
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        // The view model's follow has subscribed (on the main actor, straight into its first wait); the
        // quiet stream yields nothing, and only a list sets `hasLoaded`.
        await eventually { library.observerCount == 1 }
        #expect(!h.viewModel.hasLoaded, "no list yet: neither the empty state nor the grid")

        library.put(key(1))
        await eventually { h.viewModel.hasLoaded }
        #expect(h.viewModel.books.count == 1)
    }

    @Test("an empty shelf says so; a search with no match says no books match")
    func shelfContent() async throws {
        let library = FakeBookLibraryRepository()
        library.put(key(1), title: "Emma")
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        let vm = h.viewModel
        await eventually { vm.books.count == 1 }

        #expect(vm.shelfContent == .books(vm.books))
        vm.shelf = .finished
        #expect(vm.shelfContent == .emptyShelf)
        vm.shelf = .all
        vm.query = "  zzz "
        #expect(vm.shelfContent == .noMatch(query: "zzz"))
        vm.shelf = .finished
        #expect(vm.shelfContent == .noMatch(query: "zzz"))
    }

    @Test("the shelf filters split started, finished and unread")
    func shelves() async throws {
        let library = FakeBookLibraryRepository()
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        h.preferences.markFinished(key(1))
        h.preferences.saveProgress(key(2), 0.3)
        h.preferences.saveExcerpt(key(4), "It was") // started, at 0%
        // Saved B4 first, B1 last: the library is most recently opened first, so it shows B1 … B4.
        for n in (1...4).reversed() { library.put(key(n), title: "B\(n)") }
        let vm = h.viewModel
        await eventually { vm.books.count == 4 }

        #expect(vm.visibleBooks.map(\.title) == ["B1", "B2", "B3", "B4"])
        vm.shelf = .reading
        #expect(vm.visibleBooks.map(\.title) == ["B2", "B4"])
        vm.shelf = .finished
        #expect(vm.visibleBooks.map(\.title) == ["B1"])
        vm.shelf = .unread
        #expect(vm.visibleBooks.map(\.title) == ["B3"])
        #expect(ShelfFilter.allCases.map(vm.count) == [4, 2, 1, 1])
        // The Continue reading card: the first started book that is not finished.
        #expect(vm.continueReading?.title == "B2")
    }

    @Test("search matches title or author, ignoring case")
    func search() async throws {
        let library = FakeBookLibraryRepository()
        library.put(key(1), title: "Emma", author: "Jane Austen")
        library.put(key(2), title: "Dracula", author: "Bram Stoker")
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        let vm = h.viewModel
        await eventually { vm.books.count == 2 }

        vm.query = "emma"
        #expect(vm.visibleBooks.map(\.title) == ["Emma"])
        vm.query = "STOKER"
        #expect(vm.visibleBooks.map(\.title) == ["Dracula"])
        vm.query = "  austen "
        #expect(vm.visibleBooks.map(\.title) == ["Emma"])
        vm.query = "zzz"
        #expect(vm.visibleBooks.isEmpty)
        // Search and shelf together: Emma is unread.
        vm.query = "a"
        vm.shelf = .reading
        #expect(vm.visibleBooks.isEmpty)
    }
}
