import CryptoKit
import Foundation
import MirrolitCore

/// `BookContentKeys` over a local file: the SHA-256 of its content, streamed in 64 KiB reads off the
/// caller's actor. A port of `ContentResolverBookContentKeys.kt`.
public struct FileBookContentKeys: BookContentKeys {
    public init() {}

    @concurrent
    public func keyOf(_ file: URL) async -> String? {
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var digest = SHA256()
            // One pool per buffer, as the import's copy: the reads' autoreleased storage goes
            // with each buffer, not at the end of the file.
            while try autoreleasepool(invoking: { () throws -> Bool in
                try Task.checkCancellation()
                guard let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty else { return false }
                digest.update(data: chunk)
                return true
            }) {}
            return digest.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            // A file that cannot be read is a book without a key, never a failed open (a cancelled
            // read has no key either: the protocol cannot throw).
            return nil
        }
    }
}
