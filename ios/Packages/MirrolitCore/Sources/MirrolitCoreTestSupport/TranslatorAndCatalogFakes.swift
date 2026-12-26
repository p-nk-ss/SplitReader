import Foundation
import MirrolitCore

/// API keys in memory (`TranslatorKeyStore`): what `setKey` stores `getKey` reads back, nil deleting
/// it. `keys`: stored before anything else. With `log`, every `setKey` appends `"setKey <NAME>"`;
/// the subscript reads or stores a key without logging (a write behind the settings' back).
public final class FakeKeyStore: TranslatorKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [TranslationProvider: String]
    private let log: WriteLog?

    public init(_ keys: [TranslationProvider: String] = [:], log: WriteLog? = nil) {
        self.keys = keys
        self.log = log
    }

    public subscript(p: TranslationProvider) -> String? {
        get { lock.withLock { keys[p] } }
        set { lock.withLock { keys[p] = newValue } }
    }

    public func getKey(_ p: TranslationProvider) -> String? { self[p] }

    public func setKey(_ p: TranslationProvider, _ value: String?) {
        log?.append("setKey \(p.rawValue)")
        self[p] = value
    }
}

/// Which library book a catalog book became, in memory, following `CatalogDownloadsStore`'s rules
/// (its contract suite in Data's tests runs both): keyed by the book's `listKey` (another source's
/// book with the same id is another book); a second `remember` replaces the first. `lookups` counts every
/// `libraryKey(of:)`; `forgetAll()` forgets everything (a memory that never heard of the book).
public final class FakeCatalogDownloads: CatalogDownloads, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: String] = [:]

    /// Every lookup (the open use case's first step).
    public let lookups = Counter()

    public init() {}

    public func libraryKey(of book: CatalogBook) -> String? {
        lookups.add()
        return lock.withLock { keys[book.listKey] }
    }

    public func remember(_ libraryKey: String, for book: CatalogBook) {
        lock.withLock { keys[book.listKey] = libraryKey }
    }

    public func forgetAll() { lock.withLock { keys = [:] } }
}
