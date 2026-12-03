import MirrolitCore
import Testing
@testable import Mirrolit

/// The Library card's progress and Reading/Unread state, from what the reader saved. A port of
/// `BookItemMappingTest.kt`.
struct BookItemMappingTests {
    private let book = LibraryBook(
        uri: "b", title: "T", author: "A", coverPath: nil, lastOpenedAt: 0, chapterCount: 10, synopsis: nil)

    @Test("a finished book reads 100 percent whatever was saved")
    func finished() {
        #expect(bookItemOf(book: book, finished: true, chapter: 3, savedProgress: 0.4, excerpt: "x").progress == 1)
    }

    @Test("the saved paragraph progress is shown")
    func savedProgress() {
        #expect(bookItemOf(book: book, finished: false, chapter: 3, savedProgress: 0.42, excerpt: "x").progress == 0.42)
    }

    @Test("a book read before progress was saved falls back to the chapter ratio")
    func chapterRatio() {
        #expect(bookItemOf(book: book, finished: false, chapter: 3, savedProgress: nil, excerpt: nil).progress == 0.3)
        var noChapters = book
        noChapters.chapterCount = 0
        #expect(bookItemOf(book: noChapters, finished: false, chapter: 0, savedProgress: nil, excerpt: nil).progress == 0)
    }

    @Test("scrolled into the first paragraph, the book is started, as its excerpt says")
    func excerptStarts() {
        // Progress is 0 inside paragraph 0, but the reader saved the excerpt once it left the start.
        #expect(bookItemOf(book: book, finished: false, chapter: 0, savedProgress: 0, excerpt: "It was").isStarted)
    }

    @Test("a book only opened is not started")
    func onlyOpened() {
        #expect(!bookItemOf(book: book, finished: false, chapter: 0, savedProgress: 0, excerpt: nil).isStarted)
    }
}
