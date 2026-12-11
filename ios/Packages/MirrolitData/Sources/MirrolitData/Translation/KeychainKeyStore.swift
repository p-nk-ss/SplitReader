import Foundation
import MirrolitCore
import Security
import Synchronization

/// Generic-password items of the Keychain, one per (service, account). The seam the key store is
/// tested through: package tests use a fake, the one real round trip runs hosted by the app.
public protocol KeychainItems: Sendable {
    /// The item's value; nil when there is no item.
    func read(service: String, account: String) throws -> Data?
    /// Creates the item or replaces its value.
    func write(service: String, account: String, _ value: Data) throws
    /// Removes the item; a missing item is success.
    func delete(service: String, account: String) throws
    /// Removes every item of `service`, whatever its account; none is success.
    func deleteAll(service: String) throws
}

/// A Keychain call that failed. Carries only the status: never a key, an account's value or a query.
public struct KeychainError: Error, Equatable, CustomStringConvertible {
    public let status: OSStatus
    public init(status: OSStatus) { self.status = status }
    public var description: String { "Keychain error \(status)" }
}

/// `SecItem*` over generic passwords, kept on this device only: readable after the first unlock,
/// never synchronised, so not in iCloud Keychain nor in a backup restored to another device.
public struct SecItemKeychain: KeychainItems {
    public init() {}

    public func read(service: String, account: String) throws -> Data? {
        var query = Self.query(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw KeychainError(status: status)
        }
    }

    /// An upsert: updates the item when it exists, adds it otherwise; both (re)apply the
    /// accessibility and the non-synchronisable attributes.
    public func write(service: String, account: String, _ value: Data) throws {
        let query = Self.query(service: service, account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            // Added by someone else in between: replace its value.
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete(service: String, account: String) throws {
        try Self.delete(Self.query(service: service, account: account))
    }

    public func deleteAll(service: String) throws {
        try Self.delete(Self.query(service: service, account: nil))
    }

    private static func delete(_ query: [String: Any]) throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    /// The item's identity. The data-protection keychain on macOS too (iOS has no other), so both
    /// platforms behave alike.
    private static func query(service: String, account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }
}

/// The translators' API keys (`data/local/ApiKeyManager.kt`): Google Cloud, DeepL and Azure, one
/// Keychain item each. A value is trimmed; nil or blank deletes. When the Keychain fails a write, the
/// key is kept in memory for this object's life only (never anywhere else); a failing read falls back
/// to that copy. Never returns a blank key. Callable from any thread: each call runs under one lock.
public final class KeychainKeyStore: TranslatorKeyStore, CustomStringConvertible, CustomDebugStringConvertible {
    public static let service = "io.mirrolit.translator-keys"

    private let items: any KeychainItems
    private let service: String
    /// Session-only copies of keys the Keychain refused (Android's `inMemory`).
    private let memory = Mutex<[String: String]>([:])

    public init(items: any KeychainItems = SecItemKeychain(), service: String = KeychainKeyStore.service) {
        self.items = items
        self.service = service
    }

    public func getKey(_ p: TranslationProvider) -> String? {
        guard let account = Self.account(p) else { return nil }
        return memory.withLock { memory in
            // A memory copy exists only when the Keychain refused a later write, so it is newer than
            // the item (Android reads the disk first: there a refused write means no readable disk).
            let value = memory[account] ?? (try? items.read(service: service, account: account)).flatMap { $0 }
                .map { String(decoding: $0, as: UTF8.self) }
            guard let value, !Self.isBlank(value) else { return nil }
            return value
        }
    }

    public func setKey(_ p: TranslationProvider, _ value: String?) {
        guard let account = Self.account(p) else { return }
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        memory.withLock { memory in
            guard let trimmed, !trimmed.isEmpty else {
                memory[account] = nil
                try? items.delete(service: service, account: account)
                return
            }
            do {
                try items.write(service: service, account: account, Data(trimmed.utf8))
                memory[account] = nil
            } catch {
                // The Keychain refused it: keep it for this session only, never written elsewhere.
                memory[account] = trimmed
            }
        }
    }

    /// Removes every item of this service, whatever its account, and the memory copies (a fresh
    /// install clears what an earlier install left: Keychain items outlive an uninstall). Returns
    /// whether the Keychain delete succeeded; the memory copies are dropped either way.
    @discardableResult
    public func removeAll() -> Bool {
        memory.withLock { memory in
            memory.removeAll()
            return (try? items.deleteAll(service: service)) != nil
        }
    }

    // A key is a secret: nothing about this object describes its contents (the Mutex is not reflected, so
    // dump shows no memory copy either: KeychainKeyStoreTests pins it).
    public var description: String { "KeychainKeyStore" }
    public var debugDescription: String { "KeychainKeyStore" }

    static func account(_ p: TranslationProvider) -> String? {
        switch p {
        case .googleCloud: "google_cloud_key"
        case .deepl: "deepl_key"
        case .azure: "azure_key"
        case .bergamot, .system, .quickTranslate: nil
        }
    }

    private static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
