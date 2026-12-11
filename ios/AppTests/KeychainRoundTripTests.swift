import Foundation
import MirrolitCore
import MirrolitData
import Security
import Testing

/// The one test that writes to the real Keychain (hosted by the app, which a package test bundle is
/// not). Its own service name, never the production one; it removes what it wrote even when an
/// expectation fails, and ends by reading nil.
@Suite(.serialized)
struct KeychainRoundTripTests {
    private static let service = "io.mirrolit.translator-keys.round-trip-test"
    /// A second test service, to show that deleting all of one service spares another.
    private static let otherService = "io.mirrolit.translator-keys.round-trip-test.other"

    @Test("SecItemKeychain adds, updates, reads, deletes, and a missing item reads nil and deletes fine")
    func items() throws {
        let items = SecItemKeychain()
        defer { Self.removeEverything() }
        Self.removeEverything()

        #expect(try items.read(service: Self.service, account: "a") == nil)
        try items.write(service: Self.service, account: "a", Data("one".utf8))
        #expect(try items.read(service: Self.service, account: "a") == Data("one".utf8))
        try items.write(service: Self.service, account: "a", Data("two".utf8))
        #expect(try items.read(service: Self.service, account: "a") == Data("two".utf8))
        let attributes = try #require(Self.attributes(account: "a"))
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        try items.write(service: Self.service, account: "b", Data("other".utf8))
        try items.write(service: Self.otherService, account: "b", Data("kept".utf8))

        try items.delete(service: Self.service, account: "a")
        #expect(try items.read(service: Self.service, account: "a") == nil)
        #expect(try items.read(service: Self.service, account: "b") == Data("other".utf8))
        try items.delete(service: Self.service, account: "a")

        try items.deleteAll(service: Self.service)
        #expect(try items.read(service: Self.service, account: "b") == nil)
        #expect(try items.read(service: Self.otherService, account: "b") == Data("kept".utf8))
        try items.deleteAll(service: Self.otherService)
        #expect(try items.read(service: Self.otherService, account: "b") == nil)
    }

    @Test("a written item is not synchronisable")
    func notSynchronisable() throws {
        let items = SecItemKeychain()
        defer { Self.removeEverything() }
        Self.removeEverything()
        // One write only: a second one would look for a non-synchronisable item and fail first if
        // the item were synchronisable (the upsert is pinned by the other tests).
        try items.write(service: Self.service, account: "s", Data("one".utf8))
        // Read with any synchronisable state, so a synchronisable item is found and this is what fails.
        let attributes = try #require(Self.attributes(account: "s"))
        #expect(attributes[kSecAttrSynchronizable as String] as? Bool == false)
        Self.removeEverything()
        #expect(Self.attributes(account: "s") == nil)
    }

    @Test("writing over an item stored with other attributes replaces its value and re-applies this device only")
    func upsertReappliesAttributes() throws {
        let items = SecItemKeychain()
        defer { Self.removeEverything() }
        Self.removeEverything()
        // An item as some other writer (an older build) might have left it.
        let added = SecItemAdd([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: "c",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
            kSecValueData as String: Data("old".utf8),
        ] as CFDictionary, nil)
        try #require(added == errSecSuccess)

        try items.write(service: Self.service, account: "c", Data("new".utf8))

        #expect(try items.read(service: Self.service, account: "c") == Data("new".utf8))
        let attributes = try #require(Self.attributes(account: "c"))
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        try items.deleteAll(service: Self.service)
        #expect(try items.read(service: Self.service, account: "c") == nil)
    }

    @Test("the key store writes, reads and removes under its service, leaving nothing behind")
    func store() throws {
        let items = SecItemKeychain()
        defer { Self.removeEverything() }
        let store = KeychainKeyStore(items: items, service: Self.service)

        store.setKey(.deepl, "  round-trip:fx ")
        store.setKey(.azure, "azure-key")
        // A new object reads the Keychain, not a memory copy.
        let fresh = KeychainKeyStore(items: items, service: Self.service)
        #expect(fresh.getKey(.deepl) == "round-trip:fx")
        #expect(fresh.getKey(.azure) == "azure-key")
        #expect(try items.read(service: Self.service, account: "deepl_key") == Data("round-trip:fx".utf8))

        store.setKey(.deepl, nil)
        #expect(KeychainKeyStore(items: items, service: Self.service).getKey(.deepl) == nil)

        store.removeAll()
        #expect(KeychainKeyStore(items: items, service: Self.service).getKey(.azure) == nil)
        #expect(try items.read(service: Self.service, account: "azure_key") == nil)
    }

    /// Deletes every generic password of both test services, synchronisable or not, straight through
    /// `SecItemDelete` (so a broken `SecItemKeychain` cannot leave anything behind).
    private static func removeEverything() {
        for service in [service, otherService] {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ] as CFDictionary)
        }
    }

    /// The item's attributes, read straight from the Keychain (any synchronisable state).
    private static func attributes(account: String) -> [String: Any]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }
}
