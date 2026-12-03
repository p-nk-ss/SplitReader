import Foundation
import Testing
@testable import MirrolitCore

/// Edits a one-entry zip in place, in both its local header and its central-directory record.
private enum ZipPatch {
    private static let local: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    private static let central: [UInt8] = [0x50, 0x4B, 0x01, 0x02]

    private static func offset(of signature: [UInt8], in bytes: [UInt8]) throws -> Int {
        let start = (0...(bytes.count - signature.count)).first { Array(bytes[$0..<($0 + 4)]) == signature }
        return try #require(start, "signature \(signature) not found")
    }

    private static func putUInt32(_ value: UInt32, at index: Int, in bytes: inout [UInt8]) {
        for i in 0..<4 { bytes[index + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(i))) }
    }

    /// Declares `size` as the entry's uncompressed size (the data stays as it is): a lying header.
    static func declareUncompressedSize(_ size: UInt32, in zip: URL) throws {
        var bytes = [UInt8](try Data(contentsOf: zip))
        putUInt32(size, at: try offset(of: local, in: bytes) + 22, in: &bytes)
        putUInt32(size, at: try offset(of: central, in: bytes) + 24, in: &bytes)
        try Data(bytes).write(to: zip)
    }

    /// Replaces the entry's name bytes with `name` (same length) and clears the UTF-8 flag: a name
    /// written by an archiver in a legacy code page.
    static func renameRaw(_ name: [UInt8], in zip: URL) throws {
        var bytes = [UInt8](try Data(contentsOf: zip))
        for (header, flags, nameAt) in [(local, 6, 30), (central, 8, 46)] {
            let start = try offset(of: header, in: bytes)
            bytes[start + flags + 1] &= ~0x08 // bit 11
            bytes.replaceSubrange((start + nameAt)..<(start + nameAt + name.count), with: name)
        }
        try Data(bytes).write(to: zip)
    }
}

@Suite struct Fb2ZipTests {
    private let notSingle = IllegalArgumentException(message: "This archive doesn't contain a single FB2 book.")

    @Test("an entry that declares a small size but inflates past the budget is too large, and nothing is left")
    func lyingSize() throws {
        try withTempDir { dir in
            let zip = dir.appendingPathComponent("a.fb2.zip")
            let out = dir.appendingPathComponent("out")
            try writeZip(zip, [ZipEntrySpec("book.fb2", Data(repeating: 0x41, count: 64 * 1024))])
            try ZipPatch.declareUncompressedSize(10, in: zip)

            #expect(throws: BookTooLargeException(message: "Book is too large to open safely.")) {
                try unwrapFb2Zip(zip, to: out, maxBytes: 1024)
            }
            #expect(!FileManager.default.fileExists(atPath: out.path))
        }
    }

    @Test("an entry named in CP866 (not UTF-8) is found by its .fb2")
    func legacyCodePageName() throws {
        try withTempDir { dir in
            let zip = dir.appendingPathComponent("a.fb2.zip")
            let out = dir.appendingPathComponent("out")
            try writeZip(zip, [ZipEntrySpec("XXXXX.fb2", "<FictionBook/>")])
            // "Книга.fb2" in CP866: not valid UTF-8.
            try ZipPatch.renameRaw([0x8A, 0xAD, 0xA8, 0xA3, 0xA0] + Array(".fb2".utf8), in: zip)

            try unwrapFb2Zip(zip, to: out, maxBytes: 1024)

            #expect(try Data(contentsOf: out) == Data("<FictionBook/>".utf8))
        }
    }

    @Test("the one .fb2 entry is unwrapped, whatever else the archive holds")
    func oneEntry() throws {
        try withTempDir { dir in
            let zip = dir.appendingPathComponent("a.fb2.zip")
            let out = dir.appendingPathComponent("out")
            try writeZip(zip, [
                ZipEntrySpec("readme.txt", "not a book"),
                ZipEntrySpec("books/", Data()),
                ZipEntrySpec("books/Book.FB2", "<FictionBook/>"),
            ])

            try unwrapFb2Zip(zip, to: out, maxBytes: 1024)

            #expect(try Data(contentsOf: out) == Data("<FictionBook/>".utf8))
        }
    }

    @Test("an archive with no .fb2 entry is refused")
    func noEntry() throws {
        try withTempDir { dir in
            let zip = dir.appendingPathComponent("a.fb2.zip")
            let out = dir.appendingPathComponent("out")
            try writeZip(zip, [ZipEntrySpec("book.fb2.txt", "x")])

            #expect(throws: notSingle) { try unwrapFb2Zip(zip, to: out, maxBytes: 1024) }
            #expect(!FileManager.default.fileExists(atPath: out.path))
        }
    }

    @Test("an archive with two .fb2 entries is refused")
    func twoEntries() throws {
        try withTempDir { dir in
            let zip = dir.appendingPathComponent("a.fb2.zip")
            let out = dir.appendingPathComponent("out")
            try writeZip(zip, [ZipEntrySpec("one.fb2", "1"), ZipEntrySpec("two.fb2", "2")])

            #expect(throws: notSingle) { try unwrapFb2Zip(zip, to: out, maxBytes: 1024) }
            #expect(!FileManager.default.fileExists(atPath: out.path))
        }
    }

    @Test("an entry over the budget is too large, and nothing is left")
    func overBudget() throws {
        try withTempDir { dir in
            let zip = dir.appendingPathComponent("a.fb2.zip")
            let out = dir.appendingPathComponent("out")
            try writeZip(zip, [ZipEntrySpec("book.fb2", Data(repeating: 0x41, count: 1025))])

            #expect(throws: BookTooLargeException(message: "Book is too large to open safely.")) {
                try unwrapFb2Zip(zip, to: out, maxBytes: 1024)
            }
            #expect(!FileManager.default.fileExists(atPath: out.path))
            // Exactly the budget fits.
            try unwrapFb2Zip(zip, to: out, maxBytes: 1025)
            #expect(try Data(contentsOf: out).count == 1025)
        }
    }

    @Test("a file that is not a zip is refused like an archive without a book")
    func notAZip() throws {
        try withTempDir { dir in
            let zip = dir.appendingPathComponent("a.fb2.zip")
            let out = dir.appendingPathComponent("out")
            try Data("<FictionBook/> but not zipped".utf8).write(to: zip)

            #expect(throws: notSingle) { try unwrapFb2Zip(zip, to: out, maxBytes: 1024) }
            #expect(!FileManager.default.fileExists(atPath: out.path))
        }
    }
}
