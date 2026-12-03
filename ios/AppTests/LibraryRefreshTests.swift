import Foundation
import MirrolitCore
import Testing
@testable import Mirrolit

/// The Library re-reads its cards' reading data when the reader closes.
@MainActor
struct LibraryRefreshTests {
    @Test("after the reader closes the Library card shows the saved progress")
    func cardShowsSavedProgress() async throws {
        let library = FakeBookLibraryRepository()
        library.put(key(1), chapterCount: 10)
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        await eventually { h.viewModel.books.count == 1 }
        #expect(h.viewModel.books.first?.progress == 0)

        // What the reader saves while it is open; the library list itself does not change.
        h.preferences.saveReadingPosition(key(1), ReadingPosition(chapter: 4, paragraph: 2, offset: 0))
        h.preferences.saveProgress(key(1), 0.42)
        h.preferences.saveExcerpt(key(1), "Where the reader stopped")
        h.viewModel.refreshReadingData()

        let card = try #require(h.viewModel.books.first)
        #expect(card.progress == 0.42)
        #expect(card.lastChapterIndex == 4)
        #expect(card.excerpt == "Where the reader stopped")
        #expect(h.viewModel.continueReading?.uri == key(1))
    }
}
