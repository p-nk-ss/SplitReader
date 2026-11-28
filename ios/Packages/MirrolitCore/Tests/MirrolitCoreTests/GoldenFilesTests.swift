import Foundation
import Testing
@testable import MirrolitCore

private func goldenDirectory(from path: String = #filePath) -> URL {
    var url = URL(fileURLWithPath: path)
    while url.path != "/" {
        url.deleteLastPathComponent()
        let candidate = url.appendingPathComponent("golden", isDirectory: true)
        if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("README.md").path) {
            return candidate
        }
    }
    fatalError("golden/ directory not found above \(path)")
}

private func loadAll() throws -> [GoldenBook] {
    try GoldenFiles.load(from: goldenDirectory())
}

@Suite struct GoldenFilesTests {
    @Test func everyGoldenFileDecodes() throws {
        let dir = goldenDirectory()
        let jsonCount = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".json") }.count
        let books = try loadAll()
        #expect(books.count == jsonCount)
        #expect(books.count > 20)
        #expect(books.map(\.file) == books.map(\.file).sorted())
    }

    @Test func failingBooksCarryNothingElse() throws {
        let failing = try loadAll().filter(\.fails)
        #expect(!failing.isEmpty)
        for book in failing {
            #expect(book.chapters == nil, "\(book.file)")
            #expect(book.title == nil, "\(book.file)")
        }
    }

    @Test func parsedBooksCarryTheirFields() throws {
        let parsed = try loadAll().filter { !$0.fails }
        #expect(!parsed.isEmpty)
        for book in parsed {
            #expect(book.chapters != nil, "\(book.file)")
            #expect(book.title != nil, "\(book.file)")
            #expect(book.author != nil, "\(book.file)")
            #expect(book.hasCover != nil, "\(book.file)")
            for chapter in book.chapters ?? [] {
                let blank = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                #expect(!blank, "\(book.file) chapter \(chapter.index)")
            }
        }
    }

    @Test func aCoverIsIdentifiedByItsHash() throws {
        let parsed = try loadAll().filter { !$0.fails }
        #expect(parsed.contains { $0.hasCover == true }, "no golden book has a cover")
        let hex = Set("0123456789abcdef")
        for book in parsed {
            if book.hasCover == true {
                let hash = book.coverSha256 ?? ""
                #expect(hash.count == 64 && hash.allSatisfy(hex.contains), "\(book.file): \(hash)")
            } else {
                #expect(book.coverSha256 == nil, "\(book.file)")
            }
        }
    }

    @Test func emptyBooksParseToZeroChapters() throws {
        let books = try loadAll()
        for name in ["empty.epub", "empty-book.epub"] {
            let book = try #require(books.first { $0.file == name })
            #expect(book.fails == false, "\(name)")
            #expect(book.chapters == [], "\(name)")
        }
    }

    @Test func japaneseSurvivesDecoding() throws {
        let book = try #require(try loadAll().first { $0.file == "ja-novel.epub" })
        let kana = Unicode.Scalar(0x3040)!...Unicode.Scalar(0x30FF)!
        let found = (book.chapters ?? []).flatMap(\.paragraphs).contains { paragraph in
            paragraph.unicodeScalars.contains { kana.contains($0) }
        }
        #expect(found)
    }

    @Test func chapterIndicesRunInOrder() throws {
        for book in try loadAll() {
            let indices = (book.chapters ?? []).map(\.index)
            #expect(indices == Array(0..<indices.count), "\(book.file)")
        }
    }

    @Test func loadOrderFollowsTheFileField() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("golden-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // File names sort a < b, but their `file` values sort the other way round.
        try Data(#"{"file":"zebra.epub","fails":true}"#.utf8).write(to: dir.appendingPathComponent("a.json"))
        try Data(#"{"file":"apple.epub","fails":true}"#.utf8).write(to: dir.appendingPathComponent("b.json"))
        let books = try GoldenFiles.load(from: dir)
        #expect(books.map(\.file) == ["apple.epub", "zebra.epub"])
    }

    @Test func loaderNamesTheBrokenFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("golden-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{ nope".utf8).write(to: dir.appendingPathComponent("broken.epub.json"))
        try Data("ignored".utf8).write(to: dir.appendingPathComponent("README.md"))
        do {
            _ = try GoldenFiles.load(from: dir)
            Issue.record("expected a throw")
        } catch {
            #expect("\(error)".contains("broken.epub.json"))
        }
    }
}
