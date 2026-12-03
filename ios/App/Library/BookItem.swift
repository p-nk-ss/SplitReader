import Foundation
import MirrolitCore

/// A Library card: the library row with what the reader saved for it. A port of `BookItem`
/// (`HomeUiState.kt`).
struct BookItem: Equatable, Identifiable, Sendable {
    var uri: String
    var title: String
    var author: String
    var coverPath: String?
    var chapterCount: Int
    var lastChapterIndex: Int = 0
    var isFinished: Bool = false
    var lastOpenedAt: Int64 = 0
    var synopsis: String?
    var excerpt: String?
    /// 0...1 by paragraph (`Book.progressAt`), 1 once finished; the chapter ratio for books read
    /// before it was saved.
    var progress: Float = 0

    var id: String { uri }

    /// Read into: "Reading" vs "Unread" on the shelf. The excerpt counts: the reader saves it as
    /// soon as the position leaves the very start (`Book.isAtStart`), and paragraph progress is
    /// still 0 inside the first paragraph.
    var isStarted: Bool { progress > 0 || lastChapterIndex > 0 || excerpt != nil }
}

/// A library card from what the reader saved for `book`: `finished` reads 100%; otherwise the
/// paragraph `savedProgress`, or for books read before it was saved, the chapter ratio.
func bookItemOf(book: LibraryBook, finished: Bool, chapter: Int, savedProgress: Float?, excerpt: String?) -> BookItem {
    let progress: Float = if finished {
        1
    } else {
        savedProgress ?? (book.chapterCount > 0 ? Float(chapter) / Float(book.chapterCount) : 0)
    }
    return BookItem(
        uri: book.uri,
        title: book.title,
        author: book.author,
        coverPath: book.coverPath,
        chapterCount: book.chapterCount,
        lastChapterIndex: chapter,
        isFinished: finished,
        lastOpenedAt: book.lastOpenedAt,
        synopsis: book.synopsis,
        excerpt: excerpt,
        progress: progress)
}

/// The shelf filter above the grid (`HomeScreen.kt`'s 0=All, 1=Reading, 2=Finished, 3=Unread).
enum ShelfFilter: CaseIterable, Hashable, Sendable {
    case all, reading, finished, unread

    var label: String {
        switch self {
        case .all: "All"
        case .reading: "Reading"
        case .finished: "Finished"
        case .unread: "Unread"
        }
    }

    func includes(_ book: BookItem) -> Bool {
        switch self {
        case .all: true
        case .reading: book.isStarted && !book.isFinished
        case .finished: book.isFinished
        case .unread: !book.isStarted && !book.isFinished
        }
    }
}
