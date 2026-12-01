import Foundation
import Testing
@testable import MirrolitCore

@Suite struct Fb2ZipTests {
    private let notSingle = IllegalArgumentException(message: "This archive doesn't contain a single FB2 book.")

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
