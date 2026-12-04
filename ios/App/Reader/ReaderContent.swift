import MirrolitCore

/// What the reader list shows: the book with its unreadable pictures dropped, the row list for the
/// current "Show illustrations", and every picture's size (read once, at load: no row changes height
/// when a bitmap decodes). The book's language (hyphenation, the side of the original column) is
/// the detected one the list is given (`ReaderListController.sourceLanguage`), not a guess made here.
struct ReaderContent: Sendable {
    /// The book, unreadable pictures already dropped (`keepingImages`; paragraphs untouched).
    let book: Book
    /// The rows for `showIllustrations`.
    let index: BookItemIndex
    /// Whether `index` has the pictures' rows.
    let showIllustrations: Bool
    /// Every remaining picture's upright size, by path.
    let pictureSizes: [String: PixelSize]

    /// Loads `book` for the list, off the main actor: every picture's size read concurrently, and
    /// the pictures without one dropped.
    static func make(book: Book, showIllustrations: Bool, sizes: PictureSizes) async -> ReaderContent {
        let paths = Set(book.chapters.flatMap { $0.images.map(\.path) })
        let found = await withTaskGroup(of: (String, PixelSize?).self) { group in
            for path in paths {
                group.addTask { (path, sizes.size(of: path)) }
            }
            var found: [String: PixelSize] = [:]
            for await (path, size) in group {
                if let size { found[path] = size }
            }
            return found
        }
        let kept = book.keepingImages { found[$0.path] != nil }
        return ReaderContent(
            book: kept,
            index: BookItemIndex(book: kept, showIllustrations: showIllustrations),
            showIllustrations: showIllustrations,
            pictureSizes: found)
    }

    /// The same book with the rows for `showIllustrations`.
    func with(showIllustrations: Bool) -> ReaderContent {
        ReaderContent(
            book: book, index: BookItemIndex(book: book, showIllustrations: showIllustrations),
            showIllustrations: showIllustrations, pictureSizes: pictureSizes)
    }
}
