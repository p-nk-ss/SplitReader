import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import MirrolitData

/// `CatalogDownloads`' rules, run against `FakeCatalogDownloads` and `CatalogDownloadsStore` over
/// `InMemoryKeyValueStore`. Not modelled by the fake: values read back by a new instance over the
/// same store (the fake has no store). Not run: the fake's `lookups` count and `forgetAll` (test seams).
struct CatalogDownloadsContractTests {
    private func downloads(_ adapter: PortAdapter) -> any CatalogDownloads {
        switch adapter {
        case .inMemory: FakeCatalogDownloads()
        case .real: CatalogDownloadsStore(store: InMemoryKeyValueStore())
        }
    }

    private func book(_ source: CatalogSource, _ id: String) -> CatalogBook {
        CatalogBook(
            source: source, id: id, title: "T", author: "A", languages: ["en"], coverUrl: nil,
            epubUrl: URL(string: "https://example.org/\(id).epub")!)
    }

    @Test("a book never remembered has no library key; a remembered one has its key", arguments: PortAdapter.allCases)
    func rememberAndRead(_ adapter: PortAdapter) {
        let d = downloads(adapter)
        #expect(d.libraryKey(of: book(.gutenberg, "1342")) == nil)
        d.remember("k1", for: book(.gutenberg, "1342"))
        #expect(d.libraryKey(of: book(.gutenberg, "1342")) == "k1")
    }

    @Test("the key is the book's source and id: another source's same id is another book", arguments: PortAdapter.allCases)
    func keyedBySourceAndId(_ adapter: PortAdapter) {
        let d = downloads(adapter)
        d.remember("k1", for: book(.gutenberg, "1"))
        #expect(d.libraryKey(of: book(.standardEbooks, "1")) == nil)
        #expect(d.libraryKey(of: book(.gutenberg, "2")) == nil)
    }

    @Test("a second remember replaces the first", arguments: PortAdapter.allCases)
    func rememberReplaces(_ adapter: PortAdapter) {
        let d = downloads(adapter)
        d.remember("k1", for: book(.gutenberg, "1"))
        d.remember("k2", for: book(.gutenberg, "1"))
        #expect(d.libraryKey(of: book(.gutenberg, "1")) == "k2")
    }
}
