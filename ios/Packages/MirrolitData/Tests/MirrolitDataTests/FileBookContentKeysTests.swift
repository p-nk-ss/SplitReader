import CryptoKit
import Foundation
import Testing
@testable import MirrolitData

/// A port of `ContentResolverBookContentKeysTest.kt`: the key is the SHA-256 of the whole file, in
/// lower-case hex; a file that cannot be read has none.
struct FileBookContentKeysTests {
    private let keys = FileBookContentKeys()

    @Test("the key is the SHA-256 of the file's content")
    func keyIsSha256() async throws {
        try await withTempDir { dir in
            let file = dir.appendingPathComponent("hello.epub")
            try Data("hello".utf8).write(to: file)
            #expect(await keys.keyOf(file) == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        }
    }

    @Test("a file larger than one read buffer is hashed whole")
    func largeFileIsHashedWhole() async throws {
        try await withTempDir { dir in
            let a = dir.appendingPathComponent("a.epub")
            let b = dir.appendingPathComponent("b.epub")
            try Data(repeating: 1, count: 200_000).write(to: a)
            try (Data(repeating: 1, count: 200_000) + Data([2])).write(to: b)
            let ka = await keys.keyOf(a)
            let kb = await keys.keyOf(b)
            #expect(ka?.utf8.count == 64)
            #expect(ka != kb)
            // The streamed digest is the one-shot digest of the whole content.
            let whole = SHA256.hash(data: try Data(contentsOf: b)).map { String(format: "%02x", $0) }.joined()
            #expect(kb == whole)
        }
    }

    @Test("a file that cannot be read has no key")
    func unreadableHasNoKey() async throws {
        try await withTempDir { dir in
            #expect(await keys.keyOf(dir.appendingPathComponent("gone.epub")) == nil)
            #expect(await keys.keyOf(dir) == nil) // a folder
        }
    }

    @Test("a cancelled read has no key")
    func cancelledReadHasNoKey() async throws {
        try await withTempDir { dir in
            let file = dir.appendingPathComponent("big.epub")
            try Data(repeating: 1, count: 200_000).write(to: file)
            let keys = keys
            let key = await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return await keys.keyOf(file)
            }.value
            #expect(key == nil)
        }
    }

    @Test("an empty file has the key of no bytes")
    func emptyFileHasKey() async throws {
        try await withTempDir { dir in
            let file = dir.appendingPathComponent("empty.epub")
            try Data().write(to: file)
            #expect(await keys.keyOf(file) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        }
    }
}
