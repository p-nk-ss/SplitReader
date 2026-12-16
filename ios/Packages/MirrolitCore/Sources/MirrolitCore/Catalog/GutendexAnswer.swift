import Foundation

/// Gutendex, the Gutenberg tab's fallback while gutenberg.org is down (Kotlin
/// `GutendexCatalogClient`, `GutendexApi`): metadata from gutendex.com, covers and EPUBs from the
/// gutenberg.pglaf.org mirror. Same source and ids as `GutenbergFeed`, so a book listed by either
/// is the same book.
public enum GutendexAnswer {

    /// `books/?search=<trimmed query>&page=<n>`; no `search` item for a blank query (the popular list).
    public static func booksURL(search: String, page: Int) -> URL {
        let trimmed = search.kotlinTrim()
        var items: [URLQueryItem] = []
        if !trimmed.kotlinIsBlank { items.append(URLQueryItem(name: "search", value: trimmed)) }
        items.append(URLQueryItem(name: "page", value: String(page)))
        return catalogURL("https://gutendex.com/books/", items)
    }

    /// The mirror's copy of gutenberg.org's `ebooks/<id>.epub.images` (the same file).
    public static func mirrorEpubURL(id: String) -> URL {
        URL(string: "https://gutenberg.pglaf.org/cache/epub/\(id)/pg\(id)-images.epub")!
    }

    public static func mirrorCoverURL(id: String) -> URL {
        URL(string: "https://gutenberg.pglaf.org/cache/epub/\(id)/pg\(id).cover.medium.jpg")!
    }

    /// The page's text books that are not under copyright and have an EPUB. Throws
    /// `CatalogAnswerError` only for an answer that is not a JSON object (or whose `results` is not
    /// a list); a book that cannot be read is skipped and the rest listed.
    public static func page(fromJSON data: Data) throws -> CatalogPage {
        let answer: Page
        do {
            answer = try JSONDecoder().decode(Page.self, from: data)
        } catch {
            throw CatalogAnswerError()
        }
        return CatalogPage(
            books: answer.results.compactMap { $0.book.flatMap(book) },
            hasNext: answer.hasNext
        )
    }

    /// Kotlin `GutendexBook.toCatalogBook`: text, not under copyright, with an EPUB — otherwise nil.
    private static func book(_ dto: Book) -> CatalogBook? {
        guard let number = dto.id else { return nil }
        let id = String(number)
        if dto.copyright == true || dto.mediaType != "Text" { return nil }
        guard let epub = dto.formats?["application/epub+zip"] ?? nil, !epub.kotlinIsBlank else { return nil }
        guard let title = dto.title, !title.kotlinIsBlank else { return nil }
        return CatalogBook(
            source: .gutenberg,
            id: id,
            title: title,
            author: authorLine((dto.authors ?? []).compactMap(\.name)),
            // gutenberg.org's OPDS rows carry no languages: a row looks the same from either backend.
            languages: [],
            coverUrl: mirrorCoverURL(id: id),
            epubUrl: mirrorEpubURL(id: id)
        )
    }

    /// Catalogue-style names as gutenberg.org's OPDS rows show them (libgutenberg
    /// `make_pretty_name` per name, joined by `strunk`): "A", "A and B", "A, B, and C";
    /// "Unknown author" for none.
    static func authorLine(_ catalogueNames: [String]) -> String {
        let names = catalogueNames.map(displayName).filter { !$0.kotlinIsBlank }
        switch names.count {
        case 0: return "Unknown author"
        case 1, 2: return names.joined(separator: " and ")
        default: return names.dropLast().joined(separator: ", ") + ", and " + names.last!
        }
    }

    /// `make_pretty_name`: reverse the ", "-separated parts, drop "(…)", squeeze spaces
    /// ("Tolstoy, Leo, graf" → "graf Leo Tolstoy").
    static func displayName(_ catalogueName: String) -> String {
        splitOnCommaSpace(catalogueName).reversed().joined(separator: " ")
            .droppingParentheses()
            .collapseASCIIWhitespace()
            .kotlinTrim()
    }

    /// Kotlin `split(", ")`, compared scalar by scalar.
    private static func splitOnCommaSpace(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = String.UnicodeScalarView()
        var pendingComma = false
        for scalar in text.unicodeScalars {
            if pendingComma {
                pendingComma = false
                if scalar == " " {
                    pieces.append(String(current))
                    current = String.UnicodeScalarView()
                    continue
                }
                current.append(",")
            }
            if scalar == "," { pendingComma = true } else { current.append(scalar) }
        }
        if pendingComma { current.append(",") }
        pieces.append(String(current))
        return pieces
    }

    // Gson DTOs on Android; every field optional, as there. Decoding is more lenient than one
    // `decode` of the whole page: a book that cannot be read becomes nil (skipped), and `next`
    // counts when it is present and not null, whatever its type.
    private struct Page: Decodable {
        let hasNext: Bool
        let results: [LenientBook]

        enum CodingKeys: String, CodingKey { case next, results }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            hasNext = container.contains(.next) ? !(try container.decodeNil(forKey: .next)) : false
            results = try container.decodeIfPresent([LenientBook].self, forKey: .results) ?? []
        }
    }

    /// One element of `results`: the book, or nil when it cannot be read as one.
    private struct LenientBook: Decodable {
        let book: Book?

        init(from decoder: any Decoder) throws {
            book = try? Book(from: decoder)
        }
    }

    private struct Book: Decodable {
        let id: Int64?
        let title: String?
        let authors: [Person]?
        let copyright: Bool?
        let mediaType: String?
        /// A null value is kept as nil (Gson's map does the same).
        let formats: [String: String?]?

        enum CodingKeys: String, CodingKey {
            case id, title, authors, copyright, formats
            case mediaType = "media_type"
        }
    }

    private struct Person: Decodable {
        let name: String?
    }
}

private extension String {
    /// Kotlin `replace(Regex("""\(.*\)"""), "")`: Java's greedy `.` stops at a line terminator
    /// (`\n`, `\r`, U+0085, U+2028, U+2029), so each match runs from a "(" to the last ")" of its line.
    func droppingParentheses() -> String {
        let scalars = Array(unicodeScalars)
        let terminators: Set<Unicode.Scalar> = ["\n", "\r", "\u{85}", "\u{2028}", "\u{2029}"]
        var out = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            if scalars[i] == "(" {
                var lineEnd = i + 1
                while lineEnd < scalars.count, !terminators.contains(scalars[lineEnd]) { lineEnd += 1 }
                if let close = scalars[(i + 1)..<lineEnd].lastIndex(of: ")") {
                    i = close + 1
                    continue
                }
            }
            out.append(scalars[i])
            i += 1
        }
        return String(out)
    }
}
