import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// Which library book a catalog book became, on the in-memory key-value store.
@Suite struct CatalogDownloadsStoreTests {
    private static func book(_ source: CatalogSource, _ id: String) -> CatalogBook {
        CatalogBook(
            source: source, id: id, title: "T", author: "A", languages: [], coverUrl: nil,
            epubUrl: URL(string: "https://example.invalid/\(id).epub")!
        )
    }

    @Test("the suite name")
    func suiteName() {
        #expect(CatalogDownloadsStore.suiteName == "catalog_downloads")
    }

    @Test("remember, then read")
    func rememberThenRead() {
        let store = InMemoryKeyValueStore()
        let downloads = CatalogDownloadsStore(store: store)
        let book = Self.book(.gutenberg, "1342")
        #expect(downloads.libraryKey(of: book) == nil)

        downloads.remember("key-a", for: book)

        #expect(downloads.libraryKey(of: book) == "key-a")
        #expect(store.storedKeys == ["GUTENBERG/1342"])
        #expect(downloads.libraryKey(of: Self.book(.gutenberg, "1343")) == nil)
    }

    @Test("two sources with the same id do not collide")
    func sourcesDoNotCollide() {
        let downloads = CatalogDownloadsStore(store: InMemoryKeyValueStore())
        let gutenberg = Self.book(.gutenberg, "7")
        let standard = Self.book(.standardEbooks, "7")

        downloads.remember("key-g", for: gutenberg)
        downloads.remember("key-s", for: standard)

        #expect(downloads.libraryKey(of: gutenberg) == "key-g")
        #expect(downloads.libraryKey(of: standard) == "key-s")
    }

    @Test("a new store over the same key-value store reads what the first wrote")
    func keptAcrossInstances() {
        let store = InMemoryKeyValueStore()
        let book = Self.book(.standardEbooks, "charles-dickens/the-mystery-of-edwin-drood")
        CatalogDownloadsStore(store: store).remember("key-d", for: book)

        #expect(CatalogDownloadsStore(store: store).libraryKey(of: book) == "key-d")
    }
}
