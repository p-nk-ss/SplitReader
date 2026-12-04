import MirrolitCore
import NaturalLanguage

/// What the reader list shows: the book with its unreadable pictures dropped, the row list for the
/// current "Show illustrations", every picture's size (read once, at load: no row changes height
/// when a bitmap decodes), and one guess at the book's language for hyphenation.
struct ReaderContent: Sendable {
    /// The book, unreadable pictures already dropped (`keepingImages`; paragraphs untouched).
    let book: Book
    /// The rows for `showIllustrations`.
    let index: BookItemIndex
    /// Whether `index` has the pictures' rows.
    let showIllustrations: Bool
    /// Every remaining picture's upright size, by path.
    let pictureSizes: [String: PixelSize]
    /// BCP-47 tag of the book's dominant language; nil when none could be told.
    let hyphenationLanguage: String?

    /// The most text sampled for the language guess.
    static let languageSampleCharacters = 2_000
    /// How many paragraphs, spread through the book, the sample is taken from.
    static let languageSampleParagraphs = 8

    /// Loads `book` for the list, off the main actor: every picture's size read concurrently, the
    /// pictures without one dropped, and the hyphenation language guessed.
    static func make(book: Book, showIllustrations: Bool, sizes: PictureSizes) async -> ReaderContent {
        let paths = Set(book.chapters.flatMap { $0.images.map(\.path) })
        async let language = Task.detached(priority: .userInitiated) { dominantLanguage(of: book) }.value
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
            pictureSizes: found,
            hyphenationLanguage: await language)
    }

    /// The same book with the rows for `showIllustrations`.
    func with(showIllustrations: Bool) -> ReaderContent {
        ReaderContent(
            book: book, index: BookItemIndex(book: book, showIllustrations: showIllustrations),
            showIllustrations: showIllustrations, pictureSizes: pictureSizes, hyphenationLanguage: hyphenationLanguage)
    }

    /// The dominant language of up to `languageSampleCharacters` characters taken in equal parts
    /// from `languageSampleParagraphs` paragraphs spread evenly through the book; nil when the book
    /// has no text or NaturalLanguage cannot tell.
    static func dominantLanguage(of book: Book) -> String? {
        let paragraphs = book.chapters.flatMap(\.paragraphs).filter { !$0.isEmpty }
        guard !paragraphs.isEmpty else { return nil }
        let count = min(languageSampleParagraphs, paragraphs.count)
        let share = languageSampleCharacters / count - 1  // one character left for the line break
        var sample = ""
        for i in 0..<count {
            sample += paragraphs[i * paragraphs.count / count].prefix(share)
            sample += "\n"
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language.rawValue
    }
}
