import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// A reader is pushed, and stays pushed, only in the selected tab: `SelectedTab`, and the Catalog's and
/// the Library's view models that ask it. A book that is ready under another tab is said in the app's
/// notice and never opened, neither then nor on the return.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SelectedTabTests {
    // MARK: - The owner

    @Test("the Library is selected first; another tab's selection runs what the left tab registered, once, before the new tab counts as selected; the same tab again runs nothing")
    func leaving() {
        let tabs = SelectedTab()
        var log: [String] = []
        tabs.onLeave(.library) { [unowned tabs] in log.append("library left, selected \(tabs.tab)") }
        tabs.onLeave(.catalog) { log.append("catalog left") }
        #expect(tabs.isSelected(.library) && !tabs.isSelected(.catalog))

        tabs.select(.library)
        #expect(log.isEmpty)
        tabs.select(.catalog)
        #expect(log == ["library left, selected library"])
        #expect(tabs.isSelected(.catalog))
        tabs.select(.settings)
        #expect(log == ["library left, selected library", "catalog left"])
    }

    // MARK: - The Catalog

    /// Taps Read on `book` and leaves its download waiting at the returned gate.
    private func reading(_ h: CatalogHarness, _ book: CatalogBook) async throws -> (Task<Void, Never>, Gate) {
        let gate = Gate()
        h.catalog.downloadGate = gate
        let download = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        return (download, gate)
    }

    @Test("a download that ends while another tab is selected opens nothing, then or on the return; the notice says the book is in the library, for 4 s")
    func downloadEndsUnderAnotherTab() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        let book = catalogBook()
        let (download, gate) = try await reading(h, book)
        h.tabs.select(.settings)
        gate.open()
        await download.value

        #expect(try await h.library.exists(h.uri(of: book)), "precondition: the book is in the library")
        #expect(h.viewModel.openedBook == nil, "a reader was pushed into a tab that is not selected")
        #expect(h.viewModel.downloadingKey == nil)
        #expect(h.notice.text == "“The Adventures of Sherlock Holmes” is in your library")
        #expect(h.announced.texts == ["“The Adventures of Sherlock Holmes” is in your library"])

        h.tabs.select(.catalog)
        #expect(h.viewModel.openedBook == nil, "the return opened it late")

        await eventually { h.noticeClock.sleeperCount == 1 }
        h.noticeClock.advance(by: .milliseconds(3900))
        #expect(h.noticeClock.sleeperCount == 1, "the notice's time ended before 4 s")
        h.noticeClock.advance(by: .milliseconds(100))
        await eventually { h.notice.text == nil }
    }

    @Test("a download that ends with the Catalog selected opens its book, with no notice; also when the tab was left and selected again before", arguments: [false, true])
    func downloadEndsInTheCatalog(afterATrip: Bool) async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        let book = catalogBook()
        let (download, gate) = try await reading(h, book)
        if afterATrip {
            h.tabs.select(.library)
            h.tabs.select(.catalog)
        }
        gate.open()
        await download.value

        #expect(h.viewModel.openedBook == h.uri(of: book))
        #expect(h.announced.texts.isEmpty)
    }

    @Test("a download that ends at the limit while another tab is selected asks for the alert only once the Catalog is selected again; dismissed there it is gone, and Read asks again while the library is full and opens the book when it is not")
    func limitUnderAnotherTab() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        try await h.fill(to: 2)
        let book = catalogBook()
        let (download, gate) = try await reading(h, book)
        h.library.put("last") // another import took the last free place meanwhile
        h.tabs.select(.settings)
        gate.open()
        await download.value

        #expect(!h.viewModel.showLimitReached, "the alert is asked for over another tab")
        #expect(h.announced.texts.isEmpty)
        h.tabs.select(.catalog)
        #expect(h.viewModel.showLimitReached, "the return does not tell that the library is full")
        h.viewModel.showLimitReached = false
        h.tabs.select(.words)
        h.tabs.select(.catalog)
        #expect(!h.viewModel.showLimitReached, "told twice")

        await h.viewModel.downloadAndOpen(book)?.value
        #expect(h.viewModel.showLimitReached)
        h.viewModel.showLimitReached = false
        _ = try await h.library.deleteBook("last")
        await h.viewModel.downloadAndOpen(book)?.value
        #expect(!h.viewModel.showLimitReached)
        #expect(h.viewModel.openedBook == h.uri(of: book))
    }

    @Test("leaving the Catalog closes its reader's destination; its own tab selected again does not")
    func leavingTheCatalog() throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.viewModel.openedBook = "book"
        h.tabs.select(.catalog)
        #expect(h.viewModel.openedBook == "book")
        h.tabs.select(.library)
        #expect(h.viewModel.openedBook == nil)
    }

    // MARK: - The Library

    @Test("an import that ends while another tab is selected opens nothing, then or on the return; the notice names the book by its title")
    func importEndsUnderAnotherTab() async throws {
        let gate = Gate()
        let h = try LibraryHarness(parser: FakeBookParser(gate: gate))
        defer { h.close() }
        let importing = h.viewModel.importBook(try h.incoming(), displayName: "import.epub")
        await eventually { gate.reached }
        h.tabs.select(.words)
        gate.open()
        await importing.value

        #expect(h.viewModel.books.map(\.title) == ["T"], "precondition: the book is in the library")
        #expect(h.viewModel.openedBook == nil, "a reader was pushed into a tab that is not selected")
        #expect(h.announced.texts == ["“T” is in your library"])
        h.tabs.select(.library)
        #expect(h.viewModel.openedBook == nil, "the return opened it late")
    }

    @Test("an import that ends with the Library selected opens its book, with no notice")
    func importEndsInTheLibrary() async throws {
        let h = try LibraryHarness()
        defer { h.close() }
        await h.viewModel.importBook(try h.incoming(), displayName: "import.epub").value

        #expect(h.viewModel.openedBook == h.viewModel.books.first?.uri)
        #expect(h.viewModel.openedBook != nil)
        #expect(h.announced.texts.isEmpty)
    }

    @Test("an import that ends at the limit while another tab is selected asks for the alert only once the Library is selected again, once")
    func importLimitUnderAnotherTab() async throws {
        let library = FakeBookLibraryRepository()
        for i in 1...3 { library.put(key(i)) }
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        h.tabs.select(.almanac)
        await h.viewModel.importBook(try h.incoming(), displayName: "import.epub").value

        #expect(!h.viewModel.showLimitReached, "the alert is asked for over another tab")
        h.tabs.select(.library)
        #expect(h.viewModel.showLimitReached, "the return does not tell that the library is full")
        h.viewModel.showLimitReached = false
        h.tabs.select(.almanac)
        h.tabs.select(.library)
        #expect(!h.viewModel.showLimitReached, "told twice")
    }

    @Test("an import or a delete that fails while another tab is selected asks for its alert only once the Library is selected again, once; a later failure asks again", arguments: [true, false])
    func errorUnderAnotherTab(deleting: Bool) async throws {
        let library = FakeBookLibraryRepository(failDelete: FakeFailure("The disk is busy."))
        library.put(key(1))
        let h = try LibraryHarness(library: library, parser: FakeBookParser(failure: FakeFailure("This book is broken.")))
        defer { h.close() }
        @MainActor func fail() async throws {
            if deleting { await h.viewModel.deleteBook(key(1), alsoReadingData: false).value }
            else { await h.viewModel.importBook(try h.incoming(), displayName: "import.epub").value }
        }
        h.tabs.select(.almanac)
        try await fail()

        #expect(!h.viewModel.showsError, "the alert is asked for over another tab")
        h.tabs.select(.library)
        #expect(h.viewModel.showsError, "the return does not tell of the failure")
        #expect(h.viewModel.errorTitle == (deleting ? "Can't delete this book" : "Can't open this book"))
        #expect(h.viewModel.errorMessage == (deleting ? "The disk is busy." : "This book is broken."))
        h.viewModel.dismissError()
        h.tabs.select(.almanac)
        h.tabs.select(.library)
        #expect(!h.viewModel.showsError, "told twice")
        try await fail()
        #expect(h.viewModel.showsError)
    }

    @Test("under another tab, an import that was not to open its book, one a later import replaced and one that failed say nothing")
    func silentImports() async throws {
        let h = try LibraryHarness()
        defer { h.close() }
        h.tabs.select(.almanac)
        await h.viewModel.importBook(try h.incoming(), displayName: "import.epub", opensBook: false).value
        #expect(h.announced.texts.isEmpty)

        let replaced = h.viewModel.importBook(try h.incoming("one.epub", content: Data("one".utf8)), displayName: "one.epub")
        let last = h.viewModel.importBook(try h.incoming("two.epub", content: Data("two".utf8)), displayName: "two.epub")
        await replaced.value
        #expect(h.announced.texts.isEmpty)
        await last.value
        #expect(h.announced.texts.count == 1)

        let broken = try LibraryHarness(parser: FakeBookParser(failure: FakeFailure("This book is broken.")))
        defer { broken.close() }
        broken.tabs.select(.almanac)
        await broken.viewModel.importBook(try broken.incoming(), displayName: "import.epub").value
        #expect(broken.viewModel.errorMessage == "This book is broken.")
        #expect(broken.announced.texts.isEmpty)
    }

    enum Trip: CaseIterable { case none, left, leftAndBack }

    @Test("a tapped library book opens unless the Library was left before it was ready, also when the reader is back by then; no message", arguments: Trip.allCases)
    func tappedBook(_ trip: Trip) async throws {
        let library = FakeBookLibraryRepository()
        library.put(key(1))
        let h = try LibraryHarness(library: library)
        defer { h.close() }

        let opening = h.viewModel.openBookFromLibrary(key(1)) // runs from this test's next suspension
        if trip != .none { h.tabs.select(.settings) }
        if trip == .leftAndBack { h.tabs.select(.library) }
        await opening.value

        #expect(h.viewModel.openedBook == (trip == .none ? key(1) : nil))
        #expect(library.touched == [key(1)])
        #expect(h.announced.texts.isEmpty)
    }

    @Test("leaving the Library closes its reader's destination")
    func leavingTheLibrary() throws {
        let h = try LibraryHarness()
        defer { h.close() }
        h.viewModel.openedBook = "book"
        h.tabs.select(.library)
        #expect(h.viewModel.openedBook == "book")
        h.tabs.select(.catalog)
        #expect(h.viewModel.openedBook == nil)
    }
}
