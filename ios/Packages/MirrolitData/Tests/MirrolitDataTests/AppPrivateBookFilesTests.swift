import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// Real files under a per-test `filesDir`, named exactly as the import and the parsers name them:
/// `books/<key>.<ext>`, `books/incoming-<UUID>.part`, `covers/<stableId(key)>.<ext>`,
/// `images/<stableId(key)>_<name>`, and the parsers' `.part-<UUID>` temps.
///
/// A port of `AppPrivateBookFilesTest.kt` plus the iOS import steps. Kotlin's "a catalog download is
/// deleted with its book", "a Drive download is deleted with its book", "a file outside the app's
/// download folders is never deleted" and "a picked file's persisted read grant is released" become
/// `the book's own copy is deleted with it` and `a file outside the books folder is never deleted`:
/// iOS owns one copy of every book, in `books/`, and has no catalog, Drive or read grants in 1B.
struct AppPrivateBookFilesTests {
    private let key = String(repeating: "ab", count: 32)
    private let other = String(repeating: "cd", count: 32)

    /// The files folder of one test: `root/files`, so a test can also put files beside it.
    private struct Fixture {
        let root: URL
        let filesDir: URL
        let files: AppPrivateBookFiles

        init(root: URL, filesDir: URL? = nil) throws {
            self.root = root
            self.filesDir = filesDir ?? root.appendingPathComponent("files", isDirectory: true)
            try FileManager.default.createDirectory(at: self.filesDir, withIntermediateDirectories: true)
            files = AppPrivateBookFiles(filesDir: self.filesDir)
        }

        /// Writes `filesDir/dir/name` ("x"), fresh.
        @discardableResult
        func file(_ dir: String, _ name: String, contents: String = "x") throws -> URL {
            let folder = filesDir.appendingPathComponent(dir, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name)
            try Data(contents.utf8).write(to: url)
            return url
        }

        /// Writes `filesDir/dir/name`, last modified two hours ago.
        @discardableResult
        func old(_ dir: String, _ name: String) throws -> URL {
            let url = try file(dir, name)
            try makeOld(url)
            return url
        }

        func names(_ dir: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: filesDir.appendingPathComponent(dir).path)) ?? []).sorted()
        }
    }

    private static func makeOld(_ url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 60 * 60)], ofItemAtPath: url.path)
    }

    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        try await withTempDir { root in try await body(try Fixture(root: root)) }
    }

    private func part() -> String { ".part-\(UUID().uuidString.lowercased())" }

    // ── Delete ──────────────────────────────────────────────────────────────

    @Test("the book's cover, pictures and their temp files are deleted, another book's are kept")
    func deleteForRemovesCoverAndPictures() async throws {
        try await withFixture { f in
            let id = stableId(key), otherId = stableId(other)
            try f.file("covers", "\(id).jpg")
            try f.old("covers", "\(id).png\(part())")
            try f.file("covers", "\(otherId).jpg")
            try f.file("images", "\(id)_plate1.png")
            try f.old("images", "\(id)_plate2.jpg\(part())")
            try f.file("images", "\(otherId)_plate1.png")

            await f.files.deleteFor(key)

            #expect(f.names("covers") == ["\(otherId).jpg"])
            #expect(f.names("images") == ["\(otherId)_plate1.png"])
        }
    }

    /// A parse of this very book may be running (it was opened, then deleted from another screen):
    /// its fresh temps are that parse's working files; the hourly sweep takes them if it died.
    @Test("temp files a running parse may still be writing are left for the sweep")
    func liveTempsAreLeft() async throws {
        try await withFixture { f in
            let id = stableId(key)
            let freshCover = "\(id).png\(part())"
            let freshPicture = "\(id)_plate2.jpg\(part())"
            try f.file("covers", "\(id).png")
            try f.file("covers", freshCover)
            try f.file("images", "\(id)_plate2.jpg")
            try f.file("images", freshPicture)
            // Not a temp, only named like one: a picture whose own name contains ".part-".
            try f.file("images", "\(id)_pic.part-1.jpg")

            await f.files.deleteFor(key)

            #expect(f.names("covers") == [freshCover])
            #expect(f.names("images") == [freshPicture])
        }
    }

    @Test("the book's own copy is deleted with it")
    func ownCopyIsDeleted() async throws {
        try await withFixture { f in
            try f.file("books", "\(key).epub")
            try f.file("books", "\(other).epub")

            await f.files.deleteFor(key)

            #expect(f.names("books") == ["\(other).epub"])
        }
    }

    @Test("a file outside the books folder is never deleted")
    func outsideBooksIsKept() async throws {
        try await withFixture { f in
            let outside = f.root.appendingPathComponent("\(key).epub")
            try Data("x".utf8).write(to: outside)
            try f.file(".", "\(key).epub")
            try f.file("catalog", "\(key).epub")
            try f.file("database", "\(key).epub")
            try f.file("covers", "\(key).epub") // a cover is named by stableId, never by the key

            await f.files.deleteFor(key)

            #expect(FileManager.default.fileExists(atPath: outside.path))
            #expect(f.names(".").contains("\(key).epub"))
            #expect(f.names("catalog") == ["\(key).epub"])
            #expect(f.names("database") == ["\(key).epub"])
            #expect(f.names("covers") == ["\(key).epub"])
        }
    }

    @Test("a book with nothing on disk deletes quietly")
    func deleteWithNothingIsQuiet() async throws {
        try await withFixture { f in
            await f.files.deleteFor(key)
            await f.files.deleteFor("not a uri at all")
            #expect(f.names(".") == [])
        }
    }

    /// The key is a content key; anything else (a path, a glob, an upper-case key) must not steer a
    /// delete, a lookup or a move anywhere.
    @Test("a malformed key steers nothing", arguments: ["../x", "a/b", "*", "\(String(repeating: "ab", count: 32).prefix(63))*", String(repeating: "AB", count: 32)])
    func malformedKeySteersNothing(_ bad: String) async throws {
        try await withFixture { f in
            let id = stableId(bad)
            try f.file("covers", "\(id).jpg")
            try f.file("images", "\(id)_plate1.png")
            try f.file("books", "\(bad.replacingOccurrences(of: "/", with: "_")).epub")

            await f.files.deleteFor(bad)
            let temp = try await f.files.copyIncoming(f.file(".", "source.epub"))
            await #expect(throws: (any Error).self) { try await f.files.adopt(temp, key: bad, ext: "epub") }

            #expect(f.names("covers") == ["\(id).jpg"])
            #expect(f.names("images") == ["\(id)_plate1.png"])
            #expect(await f.files.bookFile(for: bad) == nil)
            #expect(f.names(".").sorted() == ["books", "covers", "images", "source.epub"])
            #expect(f.names("books").filter { !$0.hasPrefix("incoming-") } == ["\(bad.replacingOccurrences(of: "/", with: "_")).epub"])
        }
    }

    // ── Import steps ────────────────────────────────────────────────────────

    @Test("copyIncoming copies the bytes and leaves the source")
    func copyIncomingCopies() async throws {
        try await withFixture { f in
            let source = f.root.appendingPathComponent("picked.epub")
            try Data("book bytes".utf8).write(to: source)

            let temp = try await f.files.copyIncoming(source)

            #expect(try Data(contentsOf: temp) == Data("book bytes".utf8))
            #expect(try Data(contentsOf: source) == Data("book bytes".utf8))
            #expect(temp.deletingLastPathComponent().lastPathComponent == "books")
            #expect(temp.lastPathComponent.hasPrefix("incoming-") && temp.lastPathComponent.hasSuffix(".part"))
        }
    }

    @Test("copying a file that is gone throws and leaves no temp")
    func copyingGoneFileThrows() async throws {
        try await withFixture { f in
            await #expect(throws: (any Error).self) {
                try await f.files.copyIncoming(f.root.appendingPathComponent("gone.epub"))
            }
            #expect(f.names("books") == [])
        }
    }

    @Test("a copy larger than one buffer copies every byte")
    func largeCopyIsWhole() async throws {
        try await withFixture { f in
            let source = f.root.appendingPathComponent("big.epub")
            let bytes = Data((0..<3_000_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            try bytes.write(to: source)

            let temp = try await f.files.copyIncoming(source)

            #expect(try Data(contentsOf: temp) == bytes)
        }
    }

    @Test("a cancelled copy throws CancellationError and leaves no temp")
    func cancelledCopy() async throws {
        try await withFixture { f in
            let source = f.root.appendingPathComponent("big.epub")
            try Data(repeating: 7, count: 3_000_000).write(to: source)
            let files = f.files

            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await files.copyIncoming(source)
            }

            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(f.names("books") == [])
        }
    }

    @Test("a zero-byte file is copied and adopted")
    func zeroByteFile() async throws {
        try await withFixture { f in
            let source = f.root.appendingPathComponent("empty.epub")
            try Data().write(to: source)

            let temp = try await f.files.copyIncoming(source)
            let owned = try await f.files.adopt(temp, key: key, ext: "epub")

            #expect(owned.lastPathComponent == "\(key).epub")
            #expect(try Data(contentsOf: owned) == Data())
            #expect(f.names("books") == ["\(key).epub"])
            #expect(await f.files.bookFile(for: key)?.lastPathComponent == "\(key).epub")
        }
    }

    @Test("adopt keeps the file already owned under that key")
    func adoptKeepsExisting() async throws {
        try await withFixture { f in
            let first = try await f.files.copyIncoming(f.file(".", "a.epub", contents: "first"))
            let owned = try await f.files.adopt(first, key: key, ext: "epub")
            let second = try await f.files.copyIncoming(f.file(".", "b.fb2", contents: "second"))

            let again = try await f.files.adopt(second, key: key, ext: "fb2")

            #expect(again.lastPathComponent == owned.lastPathComponent)
            #expect(try Data(contentsOf: again) == Data("first".utf8))
            #expect(f.names("books") == ["\(key).epub"])
        }
    }

    @Test("a temp from newTemp is in the books folder and is adopted")
    func newTempIsAdopted() async throws {
        try await withFixture { f in
            let temp = f.files.newTemp()
            #expect(!FileManager.default.fileExists(atPath: temp.path))
            try Data("unwrapped".utf8).write(to: temp)

            let owned = try await f.files.adopt(temp, key: key, ext: "fb2")

            #expect(f.names("books") == ["\(key).fb2"])
            #expect(try Data(contentsOf: owned) == Data("unwrapped".utf8))
        }
    }

    @Test("discard deletes a temp, and a temp that is gone quietly")
    func discardDeletesTemp() async throws {
        try await withFixture { f in
            let temp = try await f.files.copyIncoming(f.file(".", "a.epub"))
            await f.files.discard(temp)
            await f.files.discard(temp)
            #expect(f.names("books") == [])
        }
    }

    @Test("the owned file is only the one named <key>.<ext>")
    func lookupMatchesKeyAndDot() async throws {
        try await withFixture { f in
            let sibling = String(key.dropLast()) + "c" // shares 63 characters with the key
            try f.file("books", key) // no extension
            try f.file("books", "\(key)_old.epub")
            try f.file("books", "\(sibling).epub")
            try FileManager.default.createDirectory(
                at: f.filesDir.appendingPathComponent("books/\(key).d"), withIntermediateDirectories: true)
            #expect(await f.files.bookFile(for: key) == nil)

            try f.file("books", "\(key).epub")
            #expect(await f.files.bookFile(for: key)?.lastPathComponent == "\(key).epub")
        }
    }

    @Test("the owned file is found after the files folder moved")
    func foundAfterMove() async throws {
        try await withTempDir { root in
            let before = try Fixture(root: root, filesDir: root.appendingPathComponent("old/files"))
            let temp = try await before.files.copyIncoming(before.file(".", "a.epub"))
            _ = try await before.files.adopt(temp, key: key, ext: "epub")

            let moved = root.appendingPathComponent("new/files")
            try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: before.filesDir, to: moved)
            let after = AppPrivateBookFiles(filesDir: moved)

            let found = try #require(await after.bookFile(for: key))
            #expect(found.standardizedFileURL.path == moved.appendingPathComponent("books/\(key).epub").standardizedFileURL.path)
            #expect(FileManager.default.fileExists(atPath: found.path))
            #expect(await after.bookFile(for: other) == nil)
        }
    }

    // ── Orphan sweep ────────────────────────────────────────────────────────

    /// A parse still running when its book is deleted commits its pictures after the delete removed
    /// them: files of a book the library no longer has, which nothing would ever delete.
    @Test("old covers and pictures of a book that is not in the library are swept")
    func oldOrphansAreSwept() async throws {
        try await withFixture { f in
            let gone = stableId(other)
            try f.old("covers", "\(gone).jpg")
            try f.old("images", "\(gone)_plate1.png")
            try f.old("images", "\(gone)_plate2.jpg\(part())")

            await f.files.sweepOrphans([key])

            #expect(f.names("covers") == [])
            #expect(f.names("images") == [])
        }
    }

    @Test("the sweep keeps the files of a book in the library, however old")
    func libraryFilesAreKept() async throws {
        try await withFixture { f in
            let id = stableId(key)
            try f.old("covers", "\(id).jpg")
            try f.old("images", "\(id)_plate1.png")
            try f.old("books", "\(key).epub")
            try f.old("covers", "\(stableId(other)).jpg")

            await f.files.sweepOrphans([key])

            #expect(f.names("covers") == ["\(id).jpg"])
            #expect(f.names("images") == ["\(id)_plate1.png"])
            #expect(f.names("books") == ["\(key).epub"])
        }
    }

    /// A first import writes its pictures before its library row: fresh files with no book yet.
    @Test("the sweep keeps fresh files of a book that is not in the library yet")
    func freshOrphansAreKept() async throws {
        try await withFixture { f in
            let importing = stableId(other)
            try f.file("covers", "\(importing).jpg")
            try f.file("images", "\(importing)_plate1.png")
            try f.file("images", "\(importing)_plate2.png\(part())")

            await f.files.sweepOrphans([])

            #expect(f.names("covers").count == 1)
            #expect(f.names("images").count == 2)
        }
    }

    /// An import that could not rewrite one picture shows the old file that was there
    /// (StagedFiles.stage): while anything of the book is fresh, nothing of it is an orphan.
    @Test("one fresh file keeps the book's old files too")
    func oneFreshKeepsAll() async throws {
        try await withFixture { f in
            let importing = stableId(other)
            try f.old("covers", "\(importing).jpg")
            try f.old("images", "\(importing)_plate1.png")
            try f.file("images", "\(importing)_plate2.png")

            await f.files.sweepOrphans([])

            #expect(f.names("covers") == ["\(importing).jpg"])
            #expect(f.names("images") == ["\(importing)_plate1.png", "\(importing)_plate2.png"])
        }
    }

    @Test("the sweep leaves alone what is not named like a book's file, and folders")
    func unnamedAndFoldersAreLeft() async throws {
        try await withFixture { f in
            let gone = stableId(other)
            try f.old("covers", "-1234567.jpg") // a pre-stableId cover name
            try f.old("covers", "notes.txt")
            try f.old("images", "0123456789abcdef.png") // no "_": not a picture name
            // Folders named like a book's files, old and not empty: removeItem would take them whole.
            try f.old("images/\(gone)_dir", "inner.png")
            try Self.makeOld(f.filesDir.appendingPathComponent("images/\(gone)_dir"))
            try f.old("catalog", "\(gone).epub")
            try f.old("books", "notes.txt")
            try f.old("books", "\(other.prefix(63)).epub") // 63 hex: not a key
            try f.old("books", "\(other.uppercased()).epub") // not lower-case: not a key
            try f.old("books", "incoming-not-a-uuid.part")
            try f.old("books", "incoming-\(UUID().uuidString).partial")
            try f.old("books/\(other).d", "inner.epub")
            try Self.makeOld(f.filesDir.appendingPathComponent("books/\(other).d"))

            await f.files.sweepOrphans([])

            #expect(f.names("covers") == ["-1234567.jpg", "notes.txt"])
            #expect(f.names("images") == ["\(gone)_dir", "0123456789abcdef.png"].sorted())
            #expect(f.names("images/\(gone)_dir") == ["inner.png"])
            #expect(f.names("catalog").count == 1)
            #expect(f.names("books").count == 6)
            #expect(f.names("books/\(other).d") == ["inner.epub"])
        }
    }

    @Test("the sweep leaves a symbolic link alone")
    func symlinksAreLeft() async throws {
        try await withFixture { f in
            let target = try f.old(".", "target.bin")
            let gone = stableId(other)
            for (dir, name) in [("covers", "\(gone).jpg"), ("books", "\(other).epub"), ("books", "incoming-\(UUID().uuidString).part")] {
                try FileManager.default.createDirectory(at: f.filesDir.appendingPathComponent(dir), withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(at: f.filesDir.appendingPathComponent("\(dir)/\(name)"), withDestinationURL: target)
            }

            await f.files.sweepOrphans([])

            #expect(f.names("covers").count == 1)
            #expect(f.names("books").count == 2)
            #expect(FileManager.default.fileExists(atPath: target.path))
        }
    }

    /// An import the app was killed in (after the copy, before the row) leaves its owned copy
    /// behind; an hour later nothing can be using it.
    @Test("an old book file with no library row is swept, a fresh one is kept")
    func oldBookFileIsSwept() async throws {
        try await withFixture { f in
            let fresh = String(repeating: "ef", count: 32)
            try f.old("books", "\(other).epub")
            try f.file("books", "\(fresh).fb2")
            try f.old("books", "\(key).mobi")

            await f.files.sweepOrphans([key])

            #expect(f.names("books") == ["\(key).mobi", "\(fresh).fb2"].sorted())
        }
    }

    /// The book file belongs to its book's group: a fresh cover (a parse of it running now) keeps
    /// an old owned copy too.
    @Test("an old book file is kept while its book has a fresh cover")
    func oldBookFileKeptByFreshCover() async throws {
        try await withFixture { f in
            try f.old("books", "\(other).epub")
            try f.file("covers", "\(stableId(other)).jpg")

            await f.files.sweepOrphans([])

            #expect(f.names("books") == ["\(other).epub"])
            #expect(f.names("covers") == ["\(stableId(other)).jpg"])
        }
    }

    @Test("an old incoming temp is swept, a fresh one is kept")
    func oldIncomingTempIsSwept() async throws {
        try await withFixture { f in
            let fresh = try await f.files.copyIncoming(f.file(".", "a.epub"))
            let stale = try await f.files.copyIncoming(f.file(".", "b.epub"))
            try Self.makeOld(stale)

            await f.files.sweepOrphans([])

            #expect(f.names("books") == [fresh.lastPathComponent])
        }
    }

    // ── An import is fresh whatever the source's date ───────────────────────

    /// A copy keeps its source's modification date: a book downloaded yesterday would make an
    /// import in flight look an hour dead.
    @Test("an import of an old file stays fresh to the sweep, temp and owned copy")
    func importOfOldFileIsFresh() async throws {
        try await withFixture { f in
            let source = try f.old(".", "yesterday.epub")

            let temp = try await f.files.copyIncoming(source)
            await f.files.sweepOrphans([])
            #expect(f.names("books") == [temp.lastPathComponent])

            _ = try await f.files.adopt(temp, key: key, ext: "epub")
            await f.files.sweepOrphans([])
            #expect(f.names("books") == ["\(key).epub"])
        }
    }

    /// The `.fb2.zip` unwrap writes the temp itself; whatever date it ends up with, the owned copy
    /// is dated by the adopt.
    @Test("a newTemp written with an old date is adopted fresh")
    func oldNewTempIsAdoptedFresh() async throws {
        try await withFixture { f in
            let temp = f.files.newTemp()
            try Data("unwrapped".utf8).write(to: temp)
            try Self.makeOld(temp)

            _ = try await f.files.adopt(temp, key: key, ext: "fb2")
            await f.files.sweepOrphans([])

            #expect(f.names("books") == ["\(key).fb2"])
        }
    }

    /// An orphan from an import the app was killed in, taken over by a new import of the same
    /// file: the sweep must not take it while that import parses it.
    @Test("adopt over an old orphan copy leaves it fresh")
    func adoptRefreshesKeptOrphan() async throws {
        try await withFixture { f in
            try f.old("books", "\(key).epub")
            let temp = try await f.files.copyIncoming(f.file(".", "again.epub"))

            let owned = try await f.files.adopt(temp, key: key, ext: "epub")
            await f.files.sweepOrphans([])

            #expect(owned.lastPathComponent == "\(key).epub")
            #expect(f.names("books") == ["\(key).epub"])
        }
    }

    @Test("concurrent adopts of one key end with one owned copy and no temps")
    func concurrentAdoptsKeepOne() async throws {
        try await withFixture { f in
            for round in 0..<20 {
                let roundKey = String(format: "%064x", round + 1)
                var temps: [URL] = []
                for i in 0..<16 { temps.append(try await f.files.copyIncoming(f.file(".", "s\(i).epub"))) }
                let owned = try await withThrowingTaskGroup(of: String.self) { group in
                    for temp in temps {
                        group.addTask { try await f.files.adopt(temp, key: roundKey, ext: "epub").lastPathComponent }
                    }
                    return try await group.reduce(into: Set<String>()) { $0.insert($1) }
                }
                #expect(owned == ["\(roundKey).epub"])
                #expect(f.names("books").filter { $0.hasPrefix("incoming-") } == [])
            }
        }
    }

    @Test("copying a folder throws and leaves no temp")
    func copyingFolderThrows() async throws {
        try await withFixture { f in
            let package = f.root.appendingPathComponent("Book.epub", isDirectory: true)
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: package.appendingPathComponent("mimetype"))

            await #expect(throws: (any Error).self) { try await f.files.copyIncoming(package) }
            #expect(f.names("books") == [])
        }
    }

    @Test("discard deletes nothing but an incoming temp in the books folder")
    func discardIgnoresOtherPaths() async throws {
        try await withFixture { f in
            let owned = try f.file("books", "\(key).epub")
            let notATemp = try f.file("books", "incoming-not-a-uuid.part")
            let outside = try f.file(".", "incoming-\(UUID().uuidString).part")
            let cover = try f.file("covers", "\(stableId(key)).jpg")
            let picked = f.root.appendingPathComponent("picked.epub")
            try Data("x".utf8).write(to: picked)

            for url in [owned, notATemp, outside, cover, picked] { await f.files.discard(url) }

            #expect(f.names("books") == ["\(key).epub", "incoming-not-a-uuid.part"])
            #expect(f.names(".").contains(outside.lastPathComponent))
            #expect(f.names("covers") == [cover.lastPathComponent])
            #expect(FileManager.default.fileExists(atPath: picked.path))
        }
    }

    @Test("deleteFor leaves a folder named like the book's files alone")
    func deleteForLeavesFolders() async throws {
        try await withFixture { f in
            let id = stableId(key)
            try f.file("covers/\(id).d", "inner.jpg")
            try f.file("images/\(id)_dir", "inner.png")
            try f.file("books/\(key).dir", "inner.epub")

            await f.files.deleteFor(key)

            #expect(f.names("covers/\(id).d") == ["inner.jpg"])
            #expect(f.names("images/\(id)_dir") == ["inner.png"])
            #expect(f.names("books/\(key).dir") == ["inner.epub"])
        }
    }

    @Test("the sweep never touches the database folder")
    func databaseFolderIsLeft() async throws {
        try await withFixture { f in
            let gone = stableId(other)
            let names = [
                "mirrolit.sqlite", "mirrolit.sqlite-wal", "mirrolit.sqlite-shm", "\(other).epub",
                "\(gone).jpg", "\(gone)_plate1.png", "incoming-\(UUID().uuidString).part",
            ]
            for name in names { try f.old("database", name) }

            await f.files.sweepOrphans([])

            #expect(f.names("database") == names.sorted())
        }
    }
}
