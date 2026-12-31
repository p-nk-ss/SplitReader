import Foundation
import SwiftSoup

/// Standard Ebooks' public listing HTML (`/ebooks?query=…`; its OPDS feed is for patrons only),
/// as Kotlin `StandardEbooksCatalogClient.parseListing`, except that an item is matched by one
/// `typeof` token (see `bookItems`). Each `<li typeof="schema:Book">` gives an
/// `author/title` slug; the book's page and the default cover are built from it. The app never asks
/// for the EPUB: the site answers a download with a human check, so the reader gets it in the browser.
public enum StandardEbooksListing {
    private static let host = "https://standardebooks.org"

    /// `typeof` holds a list of types: each selector takes one whitespace-separated token of it,
    /// ignoring case as `=` did. SwiftSoup's `~=` is a regular expression (Jsoup's), not CSS's
    /// word match, so the token's edges are spelled out. This differs from Android on purpose:
    /// Kotlin's `li[typeof=schema:Book]` matches only a value that is exactly that one type, so an
    /// item listing several types (`typeof="schema:Book schema:CreativeWork"`) is found here and
    /// skipped there (Android has no results-markup check).
    private static let bookItems = #"li[typeof~=(?i)(^|\s)schema:Book(\s|$)]"#
    private static let resultsMarkup = #"[typeof~=(?i)(^|\s)schema:SearchResultsPage(\s|$)]"#

    /// The listing, with `?query=<q>` when the query is not blank.
    public static func searchURL(_ query: String) -> URL {
        query.kotlinIsBlank
            ? URL(string: "\(host)/ebooks")!
            : catalogURL("\(host)/ebooks", [URLQueryItem(name: "query", value: query)])
    }

    /// The book's own page, `https://standardebooks.org/ebooks/<slug>`. The slug comes from a web page, so
    /// it is taken only as two or more plain segments (ASCII letters, digits, "-", "_", as every real
    /// one); anything else (another host, "..", a query, an escape) is nil.
    public static func pageURL(slug: String) -> URL? {
        let segments = slug.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count >= 2, segments.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isPlain) }) else { return nil }
        return URL(string: "\(host)/ebooks/\(slug)")
    }

    private static func isPlain(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "-", "_": true
        default: false
        }
    }

    /// The listing's books in page order; an item without a usable slug or a title is skipped. Throws
    /// `CatalogAnswerError` when the text has no `<html` root at all, and when a page has no book
    /// items and no results markup (`typeof="schema:SearchResultsPage"`, which a real search with
    /// no results carries): a Wi-Fi portal's login page or a redesigned site is a failed search,
    /// not "No books found".
    public static func books(fromHTML html: String) throws -> [CatalogBook] {
        guard html.range(of: "<html", options: [.caseInsensitive, .literal]) != nil,
              let doc = try? SwiftSoup.parse(html, host),
              let items = try? doc.select(bookItems)
        else { throw CatalogAnswerError() }
        if items.isEmpty() {
            guard let marker = try? doc.select(resultsMarkup), !marker.isEmpty()
            else { throw CatalogAnswerError() }
        }
        return items.array().compactMap(book)
    }

    private static func book(_ li: Element) -> CatalogBook? {
        // The `about` attribute is the stable slug; else the title link's href (the thumbnail
        // link's text is empty — not that one).
        let about = (try? li.attr("about")) ?? ""
        let raw = about.kotlinIsBlank
            ? ((try? li.select("p a[property=schema:url]").first()?.attr("href")) ?? "")
            : about
        let slug = raw.removingScalarPrefix(host).removingScalarPrefix("/ebooks/").kotlinTrim(["/"])
        guard let page = pageURL(slug: slug) else { return nil }
        // The first schema:name in the item is the title; the author's sits in p.author.
        guard let title = try? li.select("[property=schema:name]").first()?.text(), !title.kotlinIsBlank
        else { return nil }
        let authorText = (try? li.select("p.author [property=schema:name]").first()?.text()) ?? ""
        let author = authorText.kotlinIsBlank ? "Unknown author" : authorText
        let thumbnail = (try? li.select("img[property=schema:image]").first()?.absUrl("src")) ?? ""
        let cover = (thumbnail.kotlinIsBlank ? nil : URL(string: thumbnail))
            ?? URL(string: "\(host)/ebooks/\(slug)/downloads/cover.jpg")
        return CatalogBook(
            source: .standardEbooks, id: slug, title: title, author: author,
            languages: ["en"], coverUrl: cover, pageUrl: page
        )
    }
}

private extension String {
    /// Kotlin `removePrefix`, compared scalar by scalar.
    func removingScalarPrefix(_ prefix: String) -> String {
        unicodeScalars.starts(with: prefix.unicodeScalars)
            ? String(unicodeScalars.dropFirst(prefix.unicodeScalars.count))
            : self
    }
}
