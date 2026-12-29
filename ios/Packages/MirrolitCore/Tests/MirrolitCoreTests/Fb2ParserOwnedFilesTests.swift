import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// A port of `Fb2ParserOwnedFilesTest.kt`. FB2 books are re-parsed on every open, and a parse writes
/// its cover/pictures to paths that are deterministic per book key -- the SAME files an owned book's
/// cover and chapter images point at. A failed or cancelled re-parse must therefore never delete (or
/// half-overwrite) those files; only a successful parse replaces them.
@Suite struct Fb2ParserOwnedFilesTests {
    private let oldBytes = Data("OLD-PICTURE".utf8)
    private let fm = FileManager.default

    // base64 of "newcover" / "newimage" (no magic bytes -> both sniff as jpg)
    private let newCover = "bmV3Y292ZXI="
    private let newImage = "bmV3aW1hZ2U="

    private func fb2(_ tail: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <FictionBook>
          <description><title-info>
            <book-title>T</book-title>
            <coverpage><image l:href="#cover.jpg"/></coverpage>
          </title-info></description>
          <body><section><title><p>Ch</p></title><p>Hello</p><image l:href="#img1"/></section></body>
          <binary id="cover.jpg" content-type="image/jpeg">\(newCover)</binary>
          <binary id="img1" content-type="image/jpeg">\(newImage)</binary>
        """ + tail
    }

    private func bookFile(_ dir: URL, _ content: String) throws -> URL {
        let f = dir.appendingPathComponent("b\(DispatchTime.now().uptimeNanoseconds).fb2")
        try Data(content.utf8).write(to: f)
        return f
    }

    private func key(_ file: URL) -> String { file.absoluteString }
    private func coverFile(_ env: ParserEnvironment, _ key: String) -> URL {
        env.filesDir.appendingPathComponent("covers/\(stableId(key)).jpg")
    }
    private func imageFile(_ env: ParserEnvironment, _ key: String) -> URL {
        env.filesDir.appendingPathComponent("images/\(stableId(key))_img1.jpg")
    }

    private func ownBook(_ env: ParserEnvironment, _ key: String) throws {
        for f in [coverFile(env, key), imageFile(env, key)] {
            try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try oldBytes.write(to: f)
        }
    }

    private func tempFilesOf(_ env: ParserEnvironment, _ key: String) -> [String] {
        let hash = stableId(key)
        return ["covers", "images"].flatMap { d in
            ((try? fm.contentsOfDirectory(atPath: env.filesDir.appendingPathComponent(d).path)) ?? [])
                .filter { $0.hasPrefix(hash) && $0.kotlinContains(".part") }
        }
    }

    private func isFile(_ f: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: f.path, isDirectory: &isDir) && !isDir.boolValue
    }

    private func expectOwnedFilesIntact(_ env: ParserEnvironment, _ key: String) {
        #expect(isFile(coverFile(env, key)), "owned cover must survive a failed re-parse")
        #expect(isFile(imageFile(env, key)), "owned picture must survive a failed re-parse")
        #expect((try? Data(contentsOf: coverFile(env, key))) == oldBytes, "owned cover keeps its original bytes")
        #expect((try? Data(contentsOf: imageFile(env, key))) == oldBytes, "owned picture keeps its original bytes")
        #expect(tempFilesOf(env, key) == [], "no temp files left")
    }

    /// Runs `parse` in its own task and returns what it threw (nil on success).
    private func thrown(_ parse: @escaping @Sendable () async throws -> Void) async -> (any Error)? {
        let task = Task { try await parse() }
        if case .failure(let e) = await task.result { return e }
        return nil
    }

    @Test("a re-parse that fails after the pictures keeps the owned book's cover and pictures")
    func failedReparseKeepsOwnedFiles() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            // Truncated file (e.g. a broken re-download): the binaries parse, then the XML breaks.
            let file = try bookFile(dir, fb2("\n  <binary id=\"x\">AAAA</wrong>\n</FictionBook>\n"))
            try ownBook(env, key(file))

            let caught = await thrown { _ = try await Fb2Parser().parse(EpubFixtures.source(file), in: env) }
            #expect(caught != nil && !(caught is CancellationError), "expected the truncated FB2 to fail, was \(String(describing: caught))")

            expectOwnedFilesIntact(env, key(file))
        }
    }

    /// A stream that cancels the parse's task at the first read after every byte up to the end of
    /// the binaries has been handed out (like leaving the reader while a large FB2 is still parsing).
    /// Kotlin registers such a stream in Robolectric's ContentResolver; here it is `openInput`.
    private final class CancellingStream: InputStream {
        private let all: [UInt8]
        private let headCount: Int
        private var served = 0
        private var status = Stream.Status.notOpen

        init(head: [UInt8], padding: [UInt8]) {
            all = head + padding
            headCount = head.count
            super.init(data: Data())
        }

        override func open() { status = .open }
        override func close() { status = .closed }
        override var streamStatus: Stream.Status { status }
        override var hasBytesAvailable: Bool { served < all.count }
        override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
            if served >= headCount { withUnsafeCurrentTask { $0?.cancel() } }
            let n = min(len, all.count - served)
            for i in 0..<n { buffer[i] = all[served + i] }
            served += n
            return n
        }
    }

    @Test("a re-parse cancelled after the pictures keeps the owned book's cover and pictures")
    func cancelledReparseKeepsOwnedFiles() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let head = Array(fb2("\n").utf8)
            let padding = Array(("<!-- " + String(repeating: "p", count: 200_000) + " -->\n</FictionBook>\n").utf8)
            let k = "content://test/cancel\(DispatchTime.now().uptimeNanoseconds).fb2"
            try ownBook(env, k)
            let parser = Fb2Parser(openInput: { _ in CancellingStream(head: head, padding: padding) })
            let source = BookSource(file: dir.appendingPathComponent("unused.fb2"), fileName: "cancel.fb2", key: k)

            let caught = await thrown { _ = try await parser.parse(source, in: env) }

            #expect(caught is CancellationError, "CancellationError must propagate, was \(String(describing: caught))")
            expectOwnedFilesIntact(env, k)
        }
    }

    @Test("a successful re-parse replaces the files at the same paths and leaves no temp files")
    func successfulReparseReplaces() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try bookFile(dir, fb2("\n</FictionBook>\n"))
            let k = key(file)
            try ownBook(env, k)

            let book = try await Fb2Parser().parse(EpubFixtures.source(file), in: env)

            #expect(book.coverPath == coverFile(env, k).path)
            try #require(book.chapters.count == 1)
            try #require(book.chapters[0].images.count == 1)
            #expect(book.chapters[0].images[0].path == imageFile(env, k).path)
            #expect(try Data(contentsOf: coverFile(env, k)) == Data("newcover".utf8))
            #expect(try Data(contentsOf: imageFile(env, k)) == Data("newimage".utf8))
            #expect(tempFilesOf(env, k) == [], "no temp files left")
        }
    }

    @Test("a picture whose temp write fails keeps the owned file and the book still opens")
    func failedTempWriteKeepsOwnedFile() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try bookFile(dir, fb2("\n</FictionBook>\n"))
            let k = key(file)
            try ownBook(env, k)
            try Data("newimage".utf8).write(to: imageFile(env, k)) // the picture itself: only that may stay
            // A directory squatting on the temp path makes the temp write throw (like a disk-full write).
            let tempName = "blocked.part-test"
            for f in [coverFile(env, k), imageFile(env, k)] {
                let blocker = f.deletingLastPathComponent().appendingPathComponent(tempName, isDirectory: true)
                try fm.createDirectory(at: blocker, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: blocker.appendingPathComponent("keep"))
            }

            let crashes = FakeCrashReporter()
            let book: Book
            do {
                book = try await Fb2Parser(crashReporter: crashes, tempNameFor: { _ in tempName }).parse(EpubFixtures.source(file), in: env)
            } catch {
                Issue.record("the book must still open when a picture can't be written, but: \(error)")
                return
            }

            #expect(book.chapters.count == 1)
            for (f, bytes) in [(coverFile(env, k), oldBytes), (imageFile(env, k), Data("newimage".utf8))] {
                #expect(isFile(f) && (try? Data(contentsOf: f)) == bytes, "owned \(f.lastPathComponent) must still be a file with its original bytes")
            }
            #expect(book.coverPath == coverFile(env, k).path, "the owned cover is still the book's cover")
            #expect(book.chapters.flatMap { $0.images.map(\.path) } == [imageFile(env, k).path], "the owned picture is still in the book")
            #expect(crashes.calls.map(\.message) == ["2 pictures of an FB2 book could not be saved"])
        }
    }

    private func setModified(_ f: URL, _ date: Date) throws {
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: f.path)
    }

    @Test("a parse sweeps stale temp files but keeps fresh ones and symlinks")
    func sweepsStaleTemps() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let images = env.filesDir.appendingPathComponent("images", isDirectory: true)
            let covers = env.filesDir.appendingPathComponent("covers", isDirectory: true)
            try fm.createDirectory(at: images, withIntermediateDirectories: true)
            try fm.createDirectory(at: covers, withIntermediateDirectories: true)
            let hourAgo = Date().addingTimeInterval(-2 * 60 * 60)
            let n = DispatchTime.now().uptimeNanoseconds
            let uuid = { UUID().uuidString.asciiLowercased() }
            let staleImage = images.appendingPathComponent("s\(n)_a.jpg.part-\(uuid())")
            let staleCover = covers.appendingPathComponent("s\(n).jpg.part-\(uuid())")
            let fresh = images.appendingPathComponent("f\(n)_a.jpg.part-\(uuid())")
            let outside = dir.appendingPathComponent("outside.jpg")
            for f in [staleImage, staleCover, fresh, outside] { try Data("x".utf8).write(to: f) }
            for f in [staleImage, staleCover, outside] { try setModified(f, hourAgo) }
            let link = images.appendingPathComponent("l\(n)_a.jpg.part-\(uuid())")
            try fm.createSymbolicLink(at: link, withDestinationURL: outside)

            _ = try await Fb2Parser().parse(EpubFixtures.source(try bookFile(dir, fb2("\n</FictionBook>\n"))), in: env)

            #expect(!fm.fileExists(atPath: staleImage.path), "stale image temp swept")
            #expect(!fm.fileExists(atPath: staleCover.path), "stale cover temp swept")
            #expect(fm.fileExists(atPath: fresh.path), "fresh temp (a running parse's) kept")
            #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil, "symlink left alone")
            #expect(fm.fileExists(atPath: outside.path), "symlink target untouched")
        }
    }

    @Test("sweep matches only real temp names, not a picture whose binary id contains part-")
    func sweepMatchesOnlyRealTempNames() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let images = env.filesDir.appendingPathComponent("images", isDirectory: true)
            try fm.createDirectory(at: images, withIntermediateDirectories: true)
            let hourAgo = Date().addingTimeInterval(-2 * 60 * 60)
            // A final picture file whose fb2 binary id happened to contain ".part-1" (e.g. an id like
            // "pic.part-1"), not a temp file: it must survive the sweep even though it is old and its
            // name contains the literal substring ".part-".
            let ownedPicture = images.appendingPathComponent("\(DispatchTime.now().uptimeNanoseconds)_pic.part-1.jpg")
            try Data("owned".utf8).write(to: ownedPicture)
            try setModified(ownedPicture, hourAgo)
            // A real stale temp file (the shape tempNameFor actually produces) in the same directory,
            // to confirm the sweep still removes genuine leftovers.
            let realStaleTemp = images.appendingPathComponent("\(DispatchTime.now().uptimeNanoseconds)_other.jpg.part-\(UUID().uuidString.asciiLowercased())")
            try Data("x".utf8).write(to: realStaleTemp)
            try setModified(realStaleTemp, hourAgo)

            _ = try await Fb2Parser().parse(EpubFixtures.source(try bookFile(dir, fb2("\n</FictionBook>\n"))), in: env)

            #expect(fm.fileExists(atPath: ownedPicture.path), "a final picture named like a temp file must survive the sweep")
            #expect(!fm.fileExists(atPath: realStaleTemp.path), "a real stale temp file must still be swept")
        }
    }

    /// Swift-only: the adapter rules `readDocument` applies that no Kotlin test pins -- element names
    /// lowercased, the id trimmed, any attribute ending in "href" with a leading "#" removed, then trimmed (so " #x" keeps its "#").
    @Test("element names are lowercased, ids trimmed, an xlink:href's # removed")
    func adapterRules() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try bookFile(dir, """
                <FictionBook><BODY><Section><Title><P>Ch</P></Title><P>Hello</P><IMAGE xlink:href="#img1 "/><IMAGE l:href=" #img1"/></Section></BODY>
                <BINARY id="  img1 ">\(newImage)</BINARY></FictionBook>
                """)
            let book = try await Fb2Parser().parse(EpubFixtures.source(file), in: env)
            try #require(book.chapters.count == 1)
            #expect(scalarsEqual(book.chapters[0].title, "Ch"))
            #expect(scalarsEqual(book.chapters[0].paragraphs, ["Hello"]))
            #expect(book.chapters[0].images.map(\.path) == [imageFile(env, key(file)).path])
        }
    }

    @Test("a first import that fails leaves no files behind")
    func failedFirstImportLeavesNothing() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try bookFile(dir, fb2("\n  <binary id=\"x\">AAAA</wrong>\n</FictionBook>\n"))
            let k = key(file)

            let caught = await thrown { _ = try await Fb2Parser().parse(EpubFixtures.source(file), in: env) }
            #expect(caught != nil && !(caught is CancellationError), "expected the truncated FB2 to fail, was \(String(describing: caught))")

            #expect(!fm.fileExists(atPath: coverFile(env, k).path), "no cover from a failed first import")
            #expect(!fm.fileExists(atPath: imageFile(env, k).path), "no picture from a failed first import")
            #expect(tempFilesOf(env, k) == [], "no temp files left")
        }
    }

    // Kotlin's "a parse that runs out of memory keeps the owned files" has no counterpart: Swift cannot
    // catch that; the budgets are there to keep a parse from it.
    @Test("a book of pictures alone opens when one can be read, and not otherwise")
    func picturesAlone() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            func book(_ binary: String) throws -> BookSource {
                EpubFixtures.source(try bookFile(dir, "<FictionBook><body><section><image l:href=\"#img1\"/></section></body>\(binary)</FictionBook>"))
            }
            let read = try await Fb2Parser().parse(try book("<binary id=\"img1\">\(newImage)</binary>"), in: env)
            try #require(read.chapters.count == 1)
            #expect(scalarsEqual(read.chapters[0].title, "Chapter 1"))
            #expect(read.chapters[0].images.count == 1)
            let empty = try book("")
            let error = await thrown { _ = try await Fb2Parser().parse(empty, in: env) }
            #expect((error as? IllegalStateException)?.errorDescription == "No chapters found in fb2 file")
        }
    }
}
