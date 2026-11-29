import CryptoKit
import Foundation

/// Stable, collision-resistant id for a resource key (e.g. a book uri), used to name cover / image
/// files on disk. Returns the first 16 hex chars (64 bits) of the SHA-256 of `key`'s UTF-8 bytes.
public func stableId(_ key: String) -> String {
    let digest = SHA256.hash(data: Data(key.utf8))
    return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
}
