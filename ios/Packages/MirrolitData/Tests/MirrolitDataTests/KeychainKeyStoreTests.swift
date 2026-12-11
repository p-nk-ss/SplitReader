import Foundation
import MirrolitCore
import Synchronization
import Testing
@testable import MirrolitData

/// The Keychain as a dictionary of (service, account) → value, with switches that make a call fail.
final class FakeKeychainItems: KeychainItems {
    struct Failure: Error {}
    struct State {
        var items: [String: [String: Data]] = [:]
        var failRead = false
        var failWrite = false
        var failDelete = false
        var writes = 0
    }

    let state = Mutex(State())

    func read(service: String, account: String) throws -> Data? {
        try state.withLock { state in
            if state.failRead { throw Failure() }
            return state.items[service]?[account]
        }
    }

    func write(service: String, account: String, _ value: Data) throws {
        try state.withLock { state in
            if state.failWrite { throw Failure() }
            state.writes += 1
            state.items[service, default: [:]][account] = value
        }
    }

    func delete(service: String, account: String) throws {
        try state.withLock { state in
            if state.failDelete { throw Failure() }
            state.items[service]?[account] = nil
        }
    }

    func deleteAll(service: String) throws {
        try state.withLock { state in
            if state.failDelete { throw Failure() }
            state.items[service] = nil
        }
    }

    func stored(_ account: String, service: String = KeychainKeyStore.service) -> String? {
        state.withLock { $0.items[service]?[account] }.map { String(decoding: $0, as: UTF8.self) }
    }

    func set(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
}

struct KeychainKeyStoreTests {
    private static let keyProviders: [(TranslationProvider, String)] = [
        (.googleCloud, "google_cloud_key"), (.deepl, "deepl_key"), (.azure, "azure_key"),
    ]

    @Test("each key provider is stored under its own account and read back")
    func setGet() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        for (p, account) in Self.keyProviders {
            store.setKey(p, "key-\(account)")
            #expect(store.getKey(p) == "key-\(account)")
            #expect(items.stored(account) == "key-\(account)")
        }
        #expect(KeychainKeyStore(items: items).getKey(.deepl) == "key-deepl_key")
    }

    @Test("a new value replaces the old one; nil deletes it")
    func overwriteAndNilDeletes() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        store.setKey(.deepl, "one")
        store.setKey(.deepl, "two")
        #expect(store.getKey(.deepl) == "two")
        store.setKey(.deepl, nil)
        #expect(store.getKey(.deepl) == nil)
        #expect(items.stored("deepl_key") == nil)
    }

    @Test("a value is trimmed; a blank one deletes the key")
    func trimmedAndBlankDeletes() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        store.setKey(.azure, "  abc \n")
        #expect(items.stored("azure_key") == "abc")
        #expect(store.getKey(.azure) == "abc")
        store.setKey(.azure, " \t\n ")
        #expect(items.stored("azure_key") == nil)
        #expect(store.getKey(.azure) == nil)
    }

    @Test("a stored blank or whitespace-only value reads as nil")
    func storedBlankReadsNil() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        for value in ["", "   ", "\n\t"] {
            try? items.write(service: KeychainKeyStore.service, account: "google_cloud_key", Data(value.utf8))
            #expect(store.getKey(.googleCloud) == nil)
        }
    }

    @Test("other providers read nil and write nothing")
    func otherProviders() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        for p in [TranslationProvider.bergamot, .system, .quickTranslate] {
            store.setKey(p, "secret")
            #expect(store.getKey(p) == nil)
        }
        #expect(items.state.withLock { $0.items.isEmpty && $0.writes == 0 })
    }

    @Test("a failing write keeps the key for this object's life only; a new object reads nil")
    func failingWriteIsSessionOnly() {
        let items = FakeKeychainItems()
        items.set { $0.failWrite = true }
        let store = KeychainKeyStore(items: items)
        store.setKey(.deepl, " session ")
        #expect(store.getKey(.deepl) == "session")
        #expect(items.stored("deepl_key") == nil)
        #expect(KeychainKeyStore(items: items).getKey(.deepl) == nil)
    }

    @Test("a successful write drops the memory copy of an earlier failed one")
    func successfulWriteDropsMemoryCopy() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        items.set { $0.failWrite = true }
        store.setKey(.deepl, "memory")
        items.set { $0.failWrite = false }
        store.setKey(.deepl, "keychain")
        // The Keychain loses the item behind the store's back: no stale memory copy comes back.
        items.set { $0.items = [:] }
        #expect(store.getKey(.deepl) == nil)
    }

    @Test("a failing read falls back to the memory copy")
    func failingReadFallsBackToMemory() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        items.set { $0.failWrite = true }
        store.setKey(.azure, "remembered")
        items.set { $0.failRead = true }
        #expect(store.getKey(.azure) == "remembered")
        #expect(store.getKey(.deepl) == nil)
    }

    @Test("a failing delete still drops the memory copy")
    func failingDeleteDropsMemory() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        items.set { $0.failWrite = true }
        store.setKey(.googleCloud, "remembered")
        items.set { $0.failDelete = true }
        store.setKey(.googleCloud, nil)
        #expect(store.getKey(.googleCloud) == nil)
    }

    @Test("removeAll clears the three accounts, any other account of the service, and the memory copies")
    func removeAll() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        for (p, _) in Self.keyProviders { store.setKey(p, "k") }
        // An account an earlier version might have used, and another service left alone.
        try? items.write(service: KeychainKeyStore.service, account: "old_account", Data("x".utf8))
        try? items.write(service: "other.service", account: "deepl_key", Data("y".utf8))
        items.set { $0.failWrite = true }
        store.setKey(.deepl, "memory-only")
        items.set { $0.failWrite = false }

        #expect(store.removeAll(), "the Keychain delete succeeded")

        for (p, account) in Self.keyProviders {
            #expect(store.getKey(p) == nil)
            #expect(items.stored(account) == nil)
        }
        #expect(items.stored("old_account") == nil)
        #expect(items.stored("deepl_key", service: "other.service") == "y")
    }

    @Test("removeAll drops the memory copies even when the Keychain refuses the delete, and says it failed")
    func removeAllFailingDelete() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        items.set { $0.failWrite = true }
        store.setKey(.azure, "memory-only")
        items.set { $0.failDelete = true }
        #expect(!store.removeAll(), "the Keychain delete failed")
        #expect(store.getKey(.azure) == nil)
    }

    @Test("the store uses the service it is given")
    func ownService() {
        let items = FakeKeychainItems()
        KeychainKeyStore(items: items, service: "test.service").setKey(.deepl, "k")
        #expect(items.stored("deepl_key", service: "test.service") == "k")
        #expect(items.stored("deepl_key") == nil)
        #expect(KeychainKeyStore.service == "io.mirrolit.translator-keys")
    }

    @Test("two threads writing the same account leave one of the two values")
    func concurrentWrites() async {
        for _ in 0..<50 {
            let items = FakeKeychainItems()
            let store = KeychainKeyStore(items: items)
            await withTaskGroup(of: Void.self) { group in
                group.addTask { store.setKey(.deepl, "first") }
                group.addTask { store.setKey(.deepl, "second") }
            }
            let value = store.getKey(.deepl)
            #expect(value == "first" || value == "second")
            #expect(items.stored("deepl_key") == value)
        }
    }

    @Test("a failed write after a stored key: the newer memory copy is read, not the older item")
    func memoryCopyIsNewerThanTheItem() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        store.setKey(.deepl, "older")
        items.set { $0.failWrite = true }
        store.setKey(.deepl, "newer")
        #expect(store.getKey(.deepl) == "newer")
        #expect(KeychainKeyStore(items: items).getKey(.deepl) == "older")
    }

    @Test("nothing a store or its error prints shows a key")
    func noKeyInDescriptions() {
        let items = FakeKeychainItems()
        let store = KeychainKeyStore(items: items)
        items.set { $0.failWrite = true }
        store.setKey(.deepl, "SECRET-MEMORY")
        items.set { $0.failWrite = false }
        store.setKey(.azure, "SECRET-KEYCHAIN")
        var dumped = ""
        dump(store, to: &dumped)
        for text in [String(describing: store), String(reflecting: store), dumped, "\(store)"] {
            #expect(!text.contains("SECRET"), "\(text)")
        }
        let error = KeychainError(status: -25300)
        #expect(String(describing: error) == "Keychain error -25300")
        var dumpedError = ""
        dump(error, to: &dumpedError)
        #expect(dumpedError.contains("-25300"))
    }
}
