import Foundation
import Testing
@testable import MirrolitCore

/// A port of `PictureNamesTest.kt`. Two pictures of one book whose file names come out the same must not
/// overwrite each other, and a picture that had its name to itself keeps it: books are parsed again on
/// every open, and the files of an owned book are found by name.
@Suite struct PictureNamesTests {
    private let fm = FileManager.default

    /// One chapter per picture (its path under OEBPS); a picture's content is that path.
    private func epub(_ dir: URL, _ paths: [String], uses: [String]? = nil, cover: String? = nil) throws -> URL {
        let uses = uses ?? paths
        return try TestEpub.write(
            dir,
            uses.enumerated().map { ("OEBPS/c\($0.offset).xhtml", Data(TestEpub.html(#"<h1>C\#($0.offset)</h1><p>Text.</p><div><img src="\#($0.element)" alt="a picture"/></div>"#).utf8)) }
                + paths.map { ("OEBPS/\($0)", TestEpub.picture($0)) },
            manifest: uses.indices.map { TestEpub.doc("c\($0)", "c\($0).xhtml") }.joined()
                + (cover.map { #"<item id="cover-image" href="\#($0)" media-type="image/png"/>"# } ?? ""),
            spine: uses.indices.map { "c\($0)" }
        )
    }

    private func fb2(_ dir: URL, _ ids: [String]) throws -> URL {
        let f = dir.appendingPathComponent("b\(DispatchTime.now().uptimeNanoseconds).fb2")
        let sections = ids.map { ##"<section><p>Text.</p><image l:href="#\##($0)"/></section>"## }.joined()
        let binaries = ids.map { #"<binary id="\#($0)" content-type="image/png">\#(TestEpub.picture($0).base64EncodedString())</binary>"# }.joined()
        try Data(#"<?xml version="1.0" encoding="utf-8"?><FictionBook xmlns:l="http://www.w3.org/1999/xlink"><body>\#(sections)</body>\#(binaries)</FictionBook>"#.utf8).write(to: f)
        return f
    }

    private func parse(_ file: URL, _ dir: URL) async throws -> Book {
        let parser: any BookParser = file.pathExtension == "fb2" ? Fb2Parser() : EpubParser()
        return try await parser.parse(EpubFixtures.source(file), in: EpubFixtures.environment(dir))
    }

    private func shown(_ book: Book) throws -> [String] {
        try book.chapters.map { ch in
            try #require(ch.images.count == 1)
            return try TestEpub.content(ch.images[0].path)
        }
    }

    /// The picture files of `file` on disk, without the book's own prefix.
    private func files(_ file: URL, _ dir: URL) throws -> Set<String> {
        let prefix = stableId(file.absoluteString) + "_"
        let images = try EpubFixtures.environment(dir).filesDir.appendingPathComponent("images")
        return Set(((try? fm.contentsOfDirectory(atPath: images.path)) ?? []).filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    @Test("pictures with names of their own keep them")
    func ownNames() async throws {
        try await withTempDir { dir in
            let file = try epub(dir, ["a/p1.png", "b/p2.png"])
            #expect(try shown(try await parse(file, dir)) == ["a/p1.png", "b/p2.png"])
            #expect(try files(file, dir) == ["p1.png.png", "p2.png.png"])
        }
    }

    @Test("one name in two folders - each picture is shown, the first keeps the plain name")
    func twoFolders() async throws {
        try await withTempDir { dir in
            let file = try epub(dir, ["a/p.png", "b/p.png"])
            #expect(try shown(try await parse(file, dir)) == ["a/p.png", "b/p.png"])
            #expect(try files(file, dir) == ["p.png.png", "p.png_\(stableId("OEBPS/b/p.png")).png"])
        }
    }

    @Test("names that differ only in letters a file name cannot keep")
    func lettersLost() async throws {
        try await withTempDir { dir in
            let paths = ["\u{440}\u{438}\u{441}.png", "\u{434}\u{43E}\u{43C}.png", "a b.png", "a_b.png"]
            for file in [try epub(dir, paths), try fb2(dir, paths)] {
                #expect(try shown(try await parse(file, dir)) == paths)
            }
        }
    }

    @Test("names equal as far as a file name goes")
    func longNames() async throws {
        try await withTempDir { dir in
            let paths = (1...3).map { String(repeating: "x", count: 90) + "\($0).png" }
            let file = try epub(dir, paths)
            #expect(try shown(try await parse(file, dir)) == paths)
            #expect(try files(file, dir).allSatisfy { $0.count + 17 <= 104 }, "a name has got longer")
        }
    }

    @Test("an fb2 whose binaries have names of their own keeps them")
    func fb2OwnNames() async throws {
        try await withTempDir { dir in
            let file = try fb2(dir, ["one", "two"])
            #expect(try shown(try await parse(file, dir)) == ["one", "two"])
            #expect(try files(file, dir) == ["one.png", "two.png"])
        }
    }

    @Test("a picture already named like the replacement gets another name")
    func namedLikeTheReplacement() async throws {
        try await withTempDir { dir in
            let crafted = "a_b_\(stableId("a_b"))"
            for ids in [[crafted, "a b", "a_b"], ["a b", "a_b", crafted]] {
                let file = try fb2(dir, ids)
                #expect(try shown(try await parse(file, dir)) == ids)
            }
        }
    }

    @Test("another parse gives every picture the same file and leaves no other")
    func parsedAgain() async throws {
        try await withTempDir { dir in
            for file in [try epub(dir, ["a/p.png", "b/p.png", "c/p.png"]), try fb2(dir, ["a b", "a_b", "a-b"])] {
                let first = try await parse(file, dir)
                let firstFiles = try files(file, dir)
                let second = try await parse(file, dir)
                #expect(first.chapters.map(\.images) == second.chapters.map(\.images))
                #expect(try files(file, dir) == firstFiles)
                #expect(firstFiles.count == 3)
            }
        }
    }

    @Test("a picture used many times is one file, also beside another of its name")
    func usedManyTimes() async throws {
        try await withTempDir { dir in
            let uses = ["a/p.png", "b/p.png", "a/p.png", "b/p.png"]
            let file = try epub(dir, ["a/p.png", "b/p.png"], uses: uses)
            #expect(try shown(try await parse(file, dir)) == uses)
            #expect(try files(file, dir).count == 2)
        }
    }

    /// The file of a plain name may be another picture's: the last one of that name of an older version,
    /// or the only one while the chapter with the first was not found. When the new file cannot be
    /// written, a picture may keep only its own.
    @Test("a picture that cannot be written does not show another's file of that name")
    func cannotBeWritten() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let images = env.filesDir.appendingPathComponent("images")
            // A directory in the temp's place: the write throws, as on a full disk.
            try fm.createDirectory(at: images.appendingPathComponent("blocked.part-test"), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: images.appendingPathComponent("blocked.part-test/keep"))
            for (file, plainName, first, second) in [
                (try epub(dir, ["b/p.png", "a/p.png"]), "p.png.png", "b/p.png", "a/p.png"),
                (try fb2(dir, ["a b", "a_b"]), "a_b.png", "a b", "a_b"),
            ] {
                let plain = images.appendingPathComponent("\(stableId(file.absoluteString))_\(plainName)")
                func shownWithNoSpace() async throws -> [String?] {
                    let blocked: @Sendable (URL) -> String = { _ in "blocked.part-test" }
                    let parser: any BookParser = file.pathExtension == "fb2" ? Fb2Parser(tempNameFor: blocked) : EpubParser(tempNameFor: blocked)
                    return try await parser.parse(EpubFixtures.source(file), in: env).chapters.map { try $0.images.first.map { try TestEpub.content($0.path) } }
                }
                try TestEpub.picture(second).write(to: plain)
                let others = try await shownWithNoSpace()
                #expect(others == [nil, nil], "the second picture's file")
                try TestEpub.picture(first).write(to: plain)
                let own = try await shownWithNoSpace()
                #expect(own == [first, nil], "its own")
            }
        }
    }

    @Test("the cover is its own picture when another has its name")
    func coverHasItsOwn() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, ["a/p.png", "b/p.png"], cover: "b/p.png"), dir)
            #expect(try TestEpub.content(try #require(book.coverPath)) == "b/p.png")
            #expect(try shown(book) == ["a/p.png", "b/p.png"])
        }
    }

    // Kotlin's "still a file of its book for the sweep and the delete" is the `<stableId>_` prefix `files`
    // asks for in every test above; the sweep and the delete themselves are `LibraryFiles`' own tests.

    /// Swift only: names are compared scalar by scalar, as Kotlin's map does.
    @Test("two ids that differ only by normalization are two pictures")
    func normalization() {
        let names = PictureNames()
        #expect(names.name(for: "b_caf\u{E9}", extension: "png", source: "caf\u{E9}") == "b_caf_.png")
        #expect(names.name(for: "b_caf\u{E9}", extension: "png", source: "caf\u{E9}") == "b_caf_.png")
        #expect(names.name(for: "b_caf\u{E9}", extension: "png", source: "cafe\u{301}") == "b_caf__\(stableId("cafe\u{301}")).png")
    }
}
