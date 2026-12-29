import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// EPUBs are re-parsed on every open, and a parse writes its cover/pictures to paths that are
/// deterministic per book key -- the SAME files an owned book's cover and chapter images point at.
/// A failed or cancelled re-parse must never touch those files; only a successful parse replaces them.
@Suite struct EpubParserOwnedFilesTests {
    private let oldBytes = Data("OLD-PICTURE".utf8)
    private let png = Data(EpubFixtures.png)
    private var newCover: Data { png + Data("newcover".utf8) }
    private var newImage: Data { png + Data("newimage".utf8) }
    private let fm = FileManager.default

    /// The last entry of `epub(_:bulk:damagedTail:)` when `damagedTail` is set: stored, with one
    /// byte flipped after the zip is written, so reading it fails its checksum.
    private let tail = Data(repeating: 0x5A, count: 4096)

    /// An EPUB with cover `cover.png` and one chapter showing `pic.png`.
    private func epub(_ dir: URL, bulk: Int = 0, damagedTail: Bool = false) throws -> URL {
        let f = EpubFixtures.bookFile(in: dir)
        var entries = [
            EpubFixtures.mimetype, EpubFixtures.container,
            ZipEntrySpec("OEBPS/c0.xhtml", #"<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body><h1>One</h1><p>Hello there, a paragraph with enough words.</p><img src="pic.png" alt="x"/><p>More words in a second paragraph.</p></body></html>"#),
            ZipEntrySpec("OEBPS/cover.png", newCover),
            ZipEntrySpec("OEBPS/pic.png", newImage),
        ]
        // Incompressible filler pictures, so the file is much longer than one read.
        for i in 0..<bulk { entries.append(ZipEntrySpec("OEBPS/bulk\(i).png", pseudoRandomBytes(16 * 1024, seed: i))) }
        entries.append(EpubFixtures.opf(
            manifest: #"<item id="c0" href="c0.xhtml" media-type="application/xhtml+xml"/><item id="cv" href="cover.png" media-type="image/png" properties="cover-image"/><item id="p" href="pic.png" media-type="image/png"/>"#,
            spine: #"<itemref idref="c0"/>"#
        ))
        if damagedTail { entries.append(ZipEntrySpec("OEBPS/tail.png", tail, stored: true)) }
        try writeZip(f, entries)
        if damagedTail {
            var bytes = try Data(contentsOf: f)
            let at = try #require(bytes.range(of: tail)).lowerBound
            bytes[at] ^= 0xFF
            try bytes.write(to: f)
        }
        return f
    }

    private func key(_ file: URL) -> String { file.absoluteString }
    private func coverFile(_ env: ParserEnvironment, _ key: String) -> URL {
        env.filesDir.appendingPathComponent("covers/\(stableId(key)).png")
    }
    private func imageFile(_ env: ParserEnvironment, _ key: String) -> URL {
        env.filesDir.appendingPathComponent("images/\(stableId(key))_pic.png.png")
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
        #expect((isFile(coverFile(env, key)) ? try? Data(contentsOf: coverFile(env, key)) : nil) == oldBytes, "owned cover keeps its original bytes")
        #expect((isFile(imageFile(env, key)) ? try? Data(contentsOf: imageFile(env, key)) : nil) == oldBytes, "owned picture keeps its original bytes")
        #expect(tempFilesOf(env, key) == [], "no temp files left")
    }

    private func expectNoScratchFolder(_ env: ParserEnvironment) {
        let scratch = ((try? fm.contentsOfDirectory(atPath: env.cacheDir.path)) ?? []).filter { $0.hasPrefix("epub-") }
        #expect(scratch == [], "no scratch folder left")
    }

    private struct BrokenLater: Error {}

    private func failingParser() -> EpubParser { EpubParser(afterPictures: { throw BrokenLater() }) }

    /// Runs `parse` in its own task and returns what it threw (nil on success).
    private func thrown(_ parse: @escaping @Sendable () async throws -> Void) async -> (any Error)? {
        let task = Task { try await parse() }
        if case .failure(let e) = await task.result { return e }
        return nil
    }

    @Test("the expected final paths are the ones a parse writes")
    func expectedFinalPaths() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try epub(dir)
            let book = try await EpubParser().parse(EpubFixtures.source(file), in: env)
            #expect(book.coverPath == coverFile(env, key(file)).path)
            #expect(book.chapters.count == 1)
            #expect(book.chapters.first?.images.map(\.path) == [imageFile(env, key(file)).path])
        }
    }

    @Test("a re-parse that fails after the pictures keeps the owned book's cover and pictures")
    func failedReparseKeepsOwnedFiles() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try epub(dir)
            try ownBook(env, key(file))

            await #expect(throws: BrokenLater.self) { try await failingParser().parse(EpubFixtures.source(file), in: env) }

            expectOwnedFilesIntact(env, key(file))
            expectNoScratchFolder(env)
        }
    }

    @Test("a re-parse cancelled after the pictures keeps the owned book's cover and pictures")
    func cancelledReparseKeepsOwnedFiles() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try epub(dir)
            try ownBook(env, key(file))
            let parser = EpubParser(afterPictures: { withUnsafeCurrentTask { $0?.cancel() } })

            let caught = await thrown { _ = try await parser.parse(EpubFixtures.source(file), in: env) }

            expectOwnedFilesIntact(env, key(file))
            #expect(caught is CancellationError, "CancellationError must propagate, was \(String(describing: caught))")
        }
    }

    @Test("a picture whose temp write fails keeps the owned file and the book still opens")
    func failedTempWriteKeepsOwnedFile() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try epub(dir)
            let k = key(file)
            try ownBook(env, k)
            try newImage.write(to: imageFile(env, k)) // the picture itself: only that may stay
            // A directory squatting on the temp path makes the temp write throw (like a disk-full write).
            let tempName = "blocked.part-test"
            for f in [coverFile(env, k), imageFile(env, k)] {
                let blocker = f.deletingLastPathComponent().appendingPathComponent(tempName, isDirectory: true)
                try fm.createDirectory(at: blocker, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: blocker.appendingPathComponent("keep"))
            }

            let crashes = FakeCrashReporter()
            let book = try await EpubParser(crashReporter: crashes, tempNameFor: { _ in tempName }).parse(EpubFixtures.source(file), in: env)

            #expect(book.chapters.count == 1)
            for (f, bytes) in [(coverFile(env, k), oldBytes), (imageFile(env, k), newImage)] {
                #expect(isFile(f) && (try? Data(contentsOf: f)) == bytes, "owned \(f.lastPathComponent) must still be a file with its original bytes")
            }
            for f in [coverFile(env, k), imageFile(env, k)] {
                try? fm.removeItem(at: f.deletingLastPathComponent().appendingPathComponent(tempName))
            }
            // The owned files are intact: the book keeps showing them (they used to vanish for the session).
            #expect(book.coverPath == coverFile(env, k).path, "the owned cover is still the book's cover")
            #expect(book.chapters.first?.images.map(\.path) == [imageFile(env, k).path], "the owned picture is still in the chapter")
            // Dropped pictures used to vanish without a trace. One non-fatal per parse, however many were lost.
            #expect(crashes.calls.map(\.message) == ["2 pictures of an EPUB book could not be saved"])
        }
    }

    @Test("a first import whose temp writes fail opens without the cover and the picture")
    func firstImportFailedTempWrites() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try epub(dir)
            let k = key(file)
            let tempName = "blocked.part-test"
            for f in [coverFile(env, k), imageFile(env, k)] {
                let blocker = f.deletingLastPathComponent().appendingPathComponent(tempName, isDirectory: true)
                try fm.createDirectory(at: blocker, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: blocker.appendingPathComponent("keep"))
            }

            let book = try await EpubParser(tempNameFor: { _ in tempName }).parse(EpubFixtures.source(file), in: env)
            for f in [coverFile(env, k), imageFile(env, k)] {
                try? fm.removeItem(at: f.deletingLastPathComponent().appendingPathComponent(tempName))
            }

            #expect(book.coverPath == nil)
            #expect(book.chapters.first?.images.map(\.path) == [])
            #expect(!(fm.fileExists(atPath: coverFile(env, k).path) || fm.fileExists(atPath: imageFile(env, k).path)))
        }
    }

    /// One picture that cannot be moved into place at the end used to fail the whole open, every time.
    @Test("a picture that cannot be moved into place is dropped and the book still opens")
    func unmovablePictureDropped() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try epub(dir)
            let k = key(file)
            // A non-empty directory squatting on the picture's final path: the move throws.
            try fm.createDirectory(at: imageFile(env, k), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: imageFile(env, k).appendingPathComponent("keep"))
            let crashes = FakeCrashReporter()

            let book = try await EpubParser(crashReporter: crashes).parse(EpubFixtures.source(file), in: env)
            try fm.removeItem(at: imageFile(env, k))

            #expect(book.chapters.first?.images.map(\.path) == [], "the lost picture must not be referenced")
            #expect(book.coverPath == coverFile(env, k).path)
            #expect(try Data(contentsOf: coverFile(env, k)) == newCover)
            #expect(tempFilesOf(env, k) == [])
            #expect(crashes.calls.map(\.message) == ["1 picture of an EPUB book could not be saved"])
        }
    }

    @Test("a book whose pictures are all saved reports nothing")
    func allSavedReportsNothing() async throws {
        try await withTempDir { dir in
            let crashes = FakeCrashReporter()
            _ = try await EpubParser(crashReporter: crashes).parse(EpubFixtures.source(try epub(dir)), in: EpubFixtures.environment(dir))
            #expect(crashes.calls.map(\.message) == [])
        }
    }

    /// The zip is read in one loop before any chapter is looked at -- up to hundreds of MB. It had no
    /// cancellation check: closing the reader mid-open kept reading (and spilling pictures to the
    /// cache) to the end of the file.
    ///
    /// Kotlin cancels from a stream registered in Robolectric's ContentResolver at the first read and
    /// counts the bytes read after it. Swift reads a file URL, so the task is cancelled when the parse
    /// first asks the environment for "now" (just before the zip is opened), and the archive's LAST
    /// entry is damaged: a read that went on after the cancellation would end in that entry's checksum
    /// error (`ZipException`) instead of `CancellationError`.
    @Test("a re-parse cancelled while the file is being read stops reading and keeps the owned book's files")
    func cancelledWhileReading() async throws {
        try await withTempDir { dir in
            let file = try epub(dir, bulk: 64, damagedTail: true)
            let k = "content://books/cancelled-\(DispatchTime.now().uptimeNanoseconds).epub"
            let env = try EpubFixtures.environment(dir, now: { withUnsafeCurrentTask { $0?.cancel() }; return Date() })
            try ownBook(env, k)
            // Without the cancellation the read fails at the damaged tail: the probe is armed.
            let uncancelled = try EpubFixtures.environment(dir.appendingPathComponent("control", isDirectory: true))
            await #expect(throws: ZipException.self) {
                try await EpubParser().parse(BookSource(file: file, fileName: file.lastPathComponent, key: k), in: uncancelled)
            }

            let caught = await thrown {
                _ = try await EpubParser().parse(BookSource(file: file, fileName: file.lastPathComponent, key: k), in: env)
            }

            #expect(caught is CancellationError, "CancellationError must propagate, was \(String(describing: caught))")
            expectOwnedFilesIntact(env, k)
            expectNoScratchFolder(env)
        }
    }

    @Test("a successful re-parse replaces the files at the same paths and leaves no temp files")
    func successfulReparseReplaces() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try epub(dir)
            let k = key(file)
            try ownBook(env, k)

            let book = try await EpubParser().parse(EpubFixtures.source(file), in: env)

            #expect(book.coverPath == coverFile(env, k).path)
            #expect(book.chapters.first?.images.map(\.path) == [imageFile(env, k).path])
            #expect(try Data(contentsOf: coverFile(env, k)) == newCover)
            #expect(try Data(contentsOf: imageFile(env, k)) == newImage)
            #expect(tempFilesOf(env, k) == [], "no temp files left")
            expectNoScratchFolder(env)
        }
    }

    @Test("a first import that fails leaves no files behind")
    func failedFirstImportLeavesNothing() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try epub(dir)
            let k = key(file)

            await #expect(throws: BrokenLater.self) { try await failingParser().parse(EpubFixtures.source(file), in: env) }

            #expect(!fm.fileExists(atPath: coverFile(env, k).path), "no cover from a failed first import")
            #expect(!fm.fileExists(atPath: imageFile(env, k).path), "no picture from a failed first import")
            #expect(tempFilesOf(env, k) == [], "no temp files left")
        }
    }
}
