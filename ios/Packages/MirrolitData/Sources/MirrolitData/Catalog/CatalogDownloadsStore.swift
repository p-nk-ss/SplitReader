import Foundation
import MirrolitCore

/// Which library book a catalog book became, in a key-value store (the app: the `UserDefaults`
/// suite `suiteName`): the key is the book's `listKey` ("GUTENBERG/1342"), the value its library
/// key. An iOS addition (see `OpenCatalogBookUseCase`); Android gets the same effect from its
/// deterministic file path.
public struct CatalogDownloadsStore: CatalogDownloads {
    public static let suiteName = "catalog_downloads"

    private let store: any KeyValueStore

    public init(store: any KeyValueStore) {
        self.store = store
    }

    public func libraryKey(of book: CatalogBook) -> String? {
        store.object(forKey: book.listKey) as? String
    }

    public func remember(_ libraryKey: String, for book: CatalogBook) {
        store.set(libraryKey, forKey: book.listKey)
    }
}
