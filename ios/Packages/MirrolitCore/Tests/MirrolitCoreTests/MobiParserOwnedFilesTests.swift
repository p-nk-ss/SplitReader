import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// A port of `MobiParserOwnedFilesTest.kt`. MOBIs are re-parsed on every open, and the cover goes to
/// `filesDir/covers/<stableId(key)>.<ext>` -- the SAME file an owned book's cover is. A failed or
/// cancelled re-parse must never touch it; only a successful parse replaces it.
@Suite struct MobiParserOwnedFilesTests {
    private let oldBytes = Data("OLD-PICTURE".utf8)
    private static let newCover = Data([0xFF, 0xD8, 0xFF]) + Data("newcover".utf8)
    private let fm = FileManager.default

    private struct BrokenLater: Error {}

    static func u16(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
    static func u32(_ v: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
    }

    /// A classic uncompressed MOBI 6: record 0 (PalmDOC + MOBI + EXTH with cover offset 0), one text
    /// record, the cover image.
    static func mobiBytes(_ html: String = "<h1>One</h1><p>Hello there, a paragraph with enough words.</p>") -> Data {
        let mobiHeaderLength = 0x74
        var rec0: [UInt8] = []
        // PalmDOC header: compression 1, unused, text length, 1 text record, record size, encryption 0, unused
        rec0 += u16(1) + u16(0) + u32(0) + u16(1) + u16(4096) + u16(0) + u16(0)
        var mobi = [UInt8](repeating: 0, count: mobiHeaderLength)
        func put(_ bytes: [UInt8], _ at: Int) { mobi.replaceSubrange(at..<(at + bytes.count), with: bytes) }
        put(Array("MOBI".utf8), 0)
        put(u32(mobiHeaderLength), 4)
        put(u32(65001), 12)        // text encoding (rec0 offset 28)
        put(u32(6), 20)            // file version (rec0 offset 36)
        put(u32(2), 108 - 16)      // first image record
        put(u32(0x40), 0x80 - 16)  // EXTH present
        rec0 += mobi
        // EXTH: one record, type 201 (cover offset) = 0
        rec0 += Array("EXTH".utf8) + u32(12 + 12) + u32(1)
        rec0 += u32(201) + u32(12) + u32(0)
        let records: [[UInt8]] = [rec0, Array(html.utf8), Array(newCover)]
        var header = [UInt8](repeating: 0, count: 78)
        header.replaceSubrange(0..<4, with: Array("test".utf8))
        header.replaceSubrange(60..<68, with: Array("BOOKMOBI".utf8))
        header.replaceSubrange(76..<78, with: u16(records.count))
        var out = header
        var offset = 78 + records.count * 8 + 2
        for (i, r) in records.enumerated() { out += u32(offset) + u32(i); offset += r.count }
        out += u16(0)
        for r in records { out += r }
        return Data(out)
    }

    private func mobi(_ dir: URL, _ html: String = "<h1>One</h1><p>Hello there, a paragraph with enough words.</p>") throws -> URL {
        let f = dir.appendingPathComponent("b\(DispatchTime.now().uptimeNanoseconds).mobi")
        try Self.mobiBytes(html).write(to: f)
        return f
    }

    private func key(_ file: URL) -> String { file.absoluteString }
    private func coverFile(_ env: ParserEnvironment, _ key: String) -> URL {
        env.filesDir.appendingPathComponent("covers/\(stableId(key)).jpg")
    }

    private func ownBook(_ env: ParserEnvironment, _ key: String) throws {
        let f = coverFile(env, key)
        try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try oldBytes.write(to: f)
    }

    private func tempFilesOf(_ env: ParserEnvironment, _ key: String) -> [String] {
        let hash = stableId(key)
        return ((try? fm.contentsOfDirectory(atPath: env.filesDir.appendingPathComponent("covers").path)) ?? [])
            .filter { $0.hasPrefix(hash) && $0.kotlinContains(".part") }
    }

    private func isFile(_ f: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: f.path, isDirectory: &isDir) && !isDir.boolValue
    }

    private func expectOwnedCoverIntact(_ env: ParserEnvironment, _ key: String) {
        let f = coverFile(env, key)
        #expect((isFile(f) ? try? Data(contentsOf: f) : nil) == oldBytes, "owned cover keeps its original bytes")
        #expect(tempFilesOf(env, key) == [], "no temp files left")
    }

    private func failingParser() -> MobiParser { MobiParser(afterPictures: { throw BrokenLater() }) }

    /// Runs `parse` in its own task and returns what it threw (nil on success).
    private func thrown(_ parse: @escaping @Sendable () async throws -> Void) async -> (any Error)? {
        let task = Task { try await parse() }
        if case .failure(let e) = await task.result { return e }
        return nil
    }

    @Test("the fixture parses with its cover at the expected path")
    func fixtureParses() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try mobi(dir)
            let book = try await MobiParser().parse(EpubFixtures.source(file), in: env)
            #expect(book.chapters.count == 1)
            #expect(book.coverPath == coverFile(env, key(file)).path)
        }
    }

    // PRS-016: text before a heading is a chapter named by its number, never left blank.
    @Test("text before a heading is a chapter named by its number")
    func textBeforeHeading() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try mobi(dir,
                "<h1>One</h1><p>Hello there, a paragraph with enough words.</p><mbp:pagebreak/>" +
                    "<p>A lead paragraph with enough words to count as text.</p><h1>Two</h1><p>Second chapter with enough words.</p>")
            let book = try await MobiParser().parse(EpubFixtures.source(file), in: env)
            #expect(scalarsEqual(book.chapters.map(\.title), ["One", "Chapter 2", "Two"]))
        }
    }

    @Test("a re-parse that fails after the cover keeps the owned book's cover")
    func failedReparseKeepsCover() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try mobi(dir)
            try ownBook(env, key(file))

            let parser = failingParser()
            let caught = await thrown { _ = try await parser.parse(EpubFixtures.source(file), in: env) }
            #expect(caught is BrokenLater, "expected the parse to fail, was \(String(describing: caught))")

            expectOwnedCoverIntact(env, key(file))
        }
    }

    @Test("a re-parse cancelled after the cover keeps the owned book's cover")
    func cancelledReparseKeepsCover() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try mobi(dir)
            try ownBook(env, key(file))
            let parser = MobiParser(afterPictures: { withUnsafeCurrentTask { $0?.cancel() } })

            let caught = await thrown { _ = try await parser.parse(EpubFixtures.source(file), in: env) }

            expectOwnedCoverIntact(env, key(file))
            #expect(caught is CancellationError, "CancellationError must propagate, was \(String(describing: caught))")
        }
    }

    @Test("a cover whose temp write fails keeps the owned file and the book still opens")
    func failedTempWriteKeepsCover() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try mobi(dir)
            let k = key(file)
            try ownBook(env, k)
            let tempName = "blocked.part-test"
            let blocker = coverFile(env, k).deletingLastPathComponent().appendingPathComponent(tempName, isDirectory: true)
            try fm.createDirectory(at: blocker, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: blocker.appendingPathComponent("keep"))

            let crashes = FakeCrashReporter()
            let book: Book
            do {
                book = try await MobiParser(crashReporter: crashes, tempNameFor: { _ in tempName }).parse(EpubFixtures.source(file), in: env)
            } catch {
                Issue.record("the book must still open when the cover can't be written, but: \(error)")
                return
            }

            #expect(book.chapters.count == 1)
            #expect(isFile(coverFile(env, k)) && (try? Data(contentsOf: coverFile(env, k))) == oldBytes,
                    "owned cover must still be a file with its original bytes")
            // Kotlin `blocker.deleteRecursively()`. (StagedFiles' cleanup of the failed temp already
            // removed it: `FileManager.removeItem` deletes a non-empty directory, Kotlin's `File.delete` does not.)
            try? fm.removeItem(at: blocker)
            #expect(book.coverPath == coverFile(env, k).path, "the owned cover is still the book's cover")
            #expect(crashes.calls.map(\.message) == ["1 picture of a MOBI book could not be saved"])
        }
    }

    @Test("a successful re-parse replaces the cover at the same path and leaves no temp files")
    func successfulReparseReplaces() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try mobi(dir)
            let k = key(file)
            try ownBook(env, k)

            let book = try await MobiParser().parse(EpubFixtures.source(file), in: env)

            #expect(book.coverPath == coverFile(env, k).path)
            #expect(try Data(contentsOf: coverFile(env, k)) == Self.newCover)
            #expect(tempFilesOf(env, k) == [], "no temp files left")
        }
    }

    @Test("a first import that fails leaves no files behind")
    func failedFirstImportLeavesNothing() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let file = try mobi(dir)
            let k = key(file)

            let parser = failingParser()
            let caught = await thrown { _ = try await parser.parse(EpubFixtures.source(file), in: env) }
            #expect(caught is BrokenLater, "expected the parse to fail, was \(String(describing: caught))")

            #expect(!fm.fileExists(atPath: coverFile(env, k).path), "no cover from a failed first import")
            #expect(tempFilesOf(env, k) == [], "no temp files left")
        }
    }
}
