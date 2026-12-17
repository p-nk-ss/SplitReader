import Foundation
import SwiftSoup

/// gutenberg.org's OPDS feed (Kotlin `GutenbergCatalogClient.parseOpds`, `GutenbergOpdsApi`):
/// the search and popular URLs, the deterministic EPUB and cover URLs, and feed → books.
public enum GutenbergFeed {

    /// The search feed; a blank query is the most-downloaded list. The trailing slash on
    /// `search.opds/` matters (without it the server answers with a slow 301).
    public static func searchURL(_ query: String) -> URL {
        let base = "https://www.gutenberg.org/ebooks/search.opds/"
        return query.kotlinIsBlank
            ? catalogURL(base, [URLQueryItem(name: "sort_order", value: "downloads")])
            : catalogURL(base, [URLQueryItem(name: "query", value: query)])
    }

    /// gutenberg.org's EPUB for "older e-readers" (`pg<id>-images.epub`); the mirror serves the same file.
    public static func epubURL(id: String) -> URL {
        URL(string: "https://www.gutenberg.org/ebooks/\(id).epub.images")!
    }

    static func coverURL(id: String) -> URL? {
        URL(string: "https://www.gutenberg.org/cache/epub/\(id)/pg\(id).cover.medium.jpg")
    }

    /// Each `<entry>` with a numeric ebook id and a title, in feed order. The feed's navigation
    /// entries ("Authors", "Subjects") have no numeric id and drop out. Throws `CatalogAnswerError`
    /// only when the text has no `<feed>` root at all.
    public static func books(fromFeed xml: String) throws -> [CatalogBook] {
        guard let doc = try? SwiftSoup.parse(xml, "", Parser.xmlParser()),
              doc.children().array().contains(where: { $0.tagName() == "feed" })
        else { throw CatalogAnswerError() }
        guard let entries = try? doc.select("entry") else { throw CatalogAnswerError() }
        return entries.array().compactMap { entry -> CatalogBook? in
            guard let id = ebookId(in: text(of: "id", in: entry) ?? "") else { return nil }
            guard let title = text(of: "title", in: entry), !title.kotlinIsBlank else { return nil }
            let content = text(of: "content", in: entry) ?? ""
            let author = content.kotlinIsBlank ? "Unknown author" : content
            return CatalogBook(
                source: .gutenberg, id: id, title: title, author: author,
                languages: [], coverUrl: coverURL(id: id), epubUrl: epubURL(id: id)
            )
        }
    }

    /// Jsoup `selectFirst(query)?.text()`.
    private static func text(of query: String, in element: Element) -> String? {
        try? element.select(query).first()?.text()
    }

    /// Kotlin `Regex("""ebooks/(\d+)""").find(text)?.groupValues[1]` (Java `\d` is ASCII).
    static func ebookId(in text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        let marker = Array("ebooks/".unicodeScalars)
        var start = 0
        while start + marker.count < scalars.count {
            if Array(scalars[start..<start + marker.count]) == marker {
                var end = start + marker.count
                while end < scalars.count, ("0"..."9").contains(scalars[end]) { end += 1 }
                if end > start + marker.count {
                    var digits = String.UnicodeScalarView()
                    digits.append(contentsOf: scalars[(start + marker.count)..<end])
                    return String(digits)
                }
            }
            start += 1
        }
        return nil
    }
}

/// `base` with `items` as its query, each value arriving exactly as given: URLComponents encodes
/// `&`, `=`, `#` and `%` in a value but leaves `+`, which servers read as a space.
func catalogURL(_ base: String, _ items: [URLQueryItem]) -> URL {
    var components = URLComponents(string: base)!
    components.queryItems = items
    components.percentEncodedQuery = components.percentEncodedQuery?
        .replacingOccurrences(of: "+", with: "%2B")
    return components.url!
}
