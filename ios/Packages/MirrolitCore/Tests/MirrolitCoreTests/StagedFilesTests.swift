import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// Port of `StagedFilesTest`, plus the temp-name, `isLiveTemp` and `sweepStale` rules.
@Suite struct StagedFilesTests {
    private let fm = FileManager.default

    private struct DiskFull: Error {}

    private func owned(_ name: String, in root: URL) throws -> URL {
        let file = root.appendingPathComponent(name)
        try Data("old".utf8).write(to: file)
        return file
    }

    private func text(_ file: URL) throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }

    private func list(_ dir: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: dir.path).sorted() }

    private func write(_ s: String) -> (URL) throws -> Void { { try Data(s.utf8).write(to: $0) } }

    /// A non-empty directory squatting on the target: the move onto it throws.
    private func blockedTarget(_ name: String, in root: URL) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("keep"))
        return root.appendingPathComponent(name)
    }

    @Test("nothing reaches the target before commit, then it is replaced and no temp is left")
    func nothingReachesTargetBeforeCommit() throws {
        try withTempDir { (tmp: URL) throws in
            let target = try owned("a.jpg", in: tmp)
            let staged = StagedFiles()

            #expect(staged.stage(target, write: write("new")))
            #expect(try text(target) == "old")

            _ = staged.commit()
            #expect(try text(target) == "new")
            #expect(try list(tmp) == ["a.jpg"])
        }
    }

    @Test("a commit onto a path with no file yet puts the file there")
    func commitOntoAnEmptyPath() throws {
        try withTempDir { (tmp: URL) throws in
            let target = tmp.appendingPathComponent("a.jpg")
            let staged = StagedFiles()

            #expect(staged.stage(target, write: write("new")))
            #expect(staged.commit() == [])

            #expect(try text(target) == "new")
            #expect(try list(tmp) == ["a.jpg"])
        }
    }

    @Test("rollback leaves the target untouched and removes the temps")
    func rollbackLeavesTargetUntouched() throws {
        try withTempDir { (tmp: URL) throws in
            let target = try owned("a.jpg", in: tmp)
            let before = try Data(contentsOf: target)
            let staged = StagedFiles()
            _ = staged.stage(target, write: write("new"))

            staged.rollback()

            #expect(try Data(contentsOf: target) == before)
            #expect(try list(tmp) == ["a.jpg"])
        }
    }

    @Test("a failed write is not staged, its temp is deleted and commit keeps the target")
    func failedWriteIsNotStaged() throws {
        try withTempDir { (tmp: URL) throws in
            let target = try owned("a.jpg", in: tmp)
            let staged = StagedFiles()

            // The owned file is intact, so its path is still good for the book (true), though nothing was staged.
            #expect(staged.stage(target) { try Data("half".utf8).write(to: $0); throw DiskFull() })
            #expect(staged.commit() == [])

            #expect(try text(target) == "old")
            #expect(try list(tmp) == ["a.jpg"])
        }
    }

    @Test("a failed write with no file at the target gives no path to show")
    func failedWriteWithNoTarget() throws {
        try withTempDir { (tmp: URL) throws in
            let target = tmp.appendingPathComponent("a.jpg")
            let staged = StagedFiles()

            #expect(!staged.stage(target) { try Data("half".utf8).write(to: $0); throw DiskFull() })
            _ = staged.commit()

            #expect(try list(tmp) == [])
        }
    }

    // ── commit: one file that cannot be moved must not fail the parse ────────────────────────────

    @Test("a file that cannot be moved does not stop the others, its temp is deleted and its path is returned")
    func unmovableFileDoesNotStopOthers() throws {
        try withTempDir { (tmp: URL) throws in
            let blocked = try blockedTarget("a.jpg", in: tmp)
            let fine = tmp.appendingPathComponent("b.jpg")
            let staged = StagedFiles()
            _ = staged.stage(blocked, write: write("new-a"))
            _ = staged.stage(fine, write: write("new-b"))

            let missing = staged.commit()

            #expect(missing == [blocked.path])
            #expect(try text(fine) == "new-b")
            #expect(try list(tmp) == ["a.jpg", "b.jpg"])
            #expect(try list(blocked) == ["keep"])
        }
    }

    @Test("a failed move over a file that was already there keeps that file and its path")
    func failedMoveOverExistingFileKeepsIt() throws {
        try withTempDir { (tmp: URL) throws in
            let target = try owned("a.jpg", in: tmp)
            let staged = StagedFiles(tempNameFor: { _ in "a.jpg.part-gone" })
            _ = staged.stage(target, write: write("new"))
            try fm.removeItem(at: tmp.appendingPathComponent("a.jpg.part-gone")) // the move will fail: no such file

            let missing = staged.commit()

            #expect(missing == [])
            #expect(try text(target) == "old")
        }
    }

    private func setWritable(_ dir: URL, _ on: Bool) throws {
        try fm.setAttributes([.posixPermissions: on ? 0o755 : 0o555], ofItemAtPath: dir.path)
    }

    @Test("a failed move over another picture's file gives no path to show, over its own it does", arguments: [("new", 0), ("old", 1)])
    func failedMoveOverAnothersFile(owned: String, missing: Int) throws {
        try withTempDir { (tmp: URL) throws in
            let target = tmp.appendingPathComponent("a.jpg")
            try Data(owned.utf8).write(to: target)
            let staged = StagedFiles()
            _ = staged.stage(target, isSame: { (try? self.text($0)) == "new" }, write: write("new"))
            try setWritable(tmp, false) // no renames in this folder
            let failed = staged.commit()
            try setWritable(tmp, true)
            #expect(failed.count == missing)
            #expect(try text(target) == owned)
        }
    }

    @Test("of two pictures staged for one file whose moves fail, the last decides", arguments: [("old", 0), ("new", 1)])
    func lastOfTwoDecides(second: String, missing: Int) throws {
        try withTempDir { (tmp: URL) throws in
            let target = try owned("a.jpg", in: tmp)
            let staged = StagedFiles()
            for content in ["other", second] {
                _ = staged.stage(target, isSame: { (try? self.text($0)) == content }, write: write(content))
            }
            try setWritable(tmp, false)
            let failed = staged.commit()
            try setWritable(tmp, true)
            #expect(failed.count == missing)
        }
    }

    /// Swift only: Kotlin has this case in `PictureNamesTest` alone.
    @Test("a failed write shows the owned file only when it holds the same picture", arguments: [("old", true), ("new", false)])
    func failedWriteOverAnothersFile(content: String, shown: Bool) throws {
        try withTempDir { (tmp: URL) throws in
            let target = try owned("a.jpg", in: tmp)
            #expect(StagedFiles().stage(target, isSame: { (try? self.text($0)) == content }, write: { _ in throw DiskFull() }) == shown)
        }
    }

    @Test("two files are the same when every byte is")
    func sameContent() throws {
        try withTempDir { (tmp: URL) throws in
            let block = 64 * 1024
            let a = tmp.appendingPathComponent("a"), b = tmp.appendingPathComponent("b")
            for size in [0, 1, block - 1, block, block + 1, 2 * block] {
                let bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
                try bytes.write(to: a)
                try bytes.write(to: b)
                #expect(StagedFiles.sameContent(a, b), "\(size)")
                for at in Set([0, block - 1, block, size - 1]) where (0..<size).contains(at) {
                    var other = bytes
                    other[at] &+= 1
                    try other.write(to: b)
                    #expect(!StagedFiles.sameContent(a, b), "\(size), \(at)")
                }
            }
            #expect(!StagedFiles.sameContent(a, tmp.appendingPathComponent("none")))
            #expect(!StagedFiles.sameContent(tmp.appendingPathComponent("none"), tmp.appendingPathComponent("none")))
        }
    }

    @Test("a failed move is reported as a lost picture")
    func failedMoveIsReported() throws {
        try withTempDir { (tmp: URL) throws in
            let staged = StagedFiles()
            let blocked = try blockedTarget("a.jpg", in: tmp)
            _ = staged.stage(blocked, write: write("new"))
            #expect(staged.commit() == [blocked.path])
            let crashes = FakeCrashReporter()

            staged.reportLost(crashes, book: "an EPUB")

            #expect(crashes.calls.map(\.message) == ["1 picture of an EPUB book could not be saved"])
        }
    }

    @Test("lost pictures are reported once, counted, with the first cause; then nothing more")
    func lostPicturesReportedOnce() throws {
        struct First: Error {}
        struct Second: Error {}
        let staged = StagedFiles()
        staged.noteLost(First())
        staged.noteLost(Second())
        let crashes = FakeCrashReporter()

        staged.reportLost(crashes, book: "an FB2")
        staged.reportLost(crashes, book: "an FB2")

        #expect(crashes.calls.map(\.message) == ["2 pictures of an FB2 book could not be saved"])
        #expect(crashes.calls.first?.error is First)
    }

    @Test("nothing lost, nothing recorded")
    func nothingLostNothingRecorded() {
        let crashes = FakeCrashReporter()
        StagedFiles().reportLost(crashes, book: "a MOBI")
        #expect(crashes.calls.isEmpty)
    }

    @Test("commit of a book drops the cover and the pictures whose files are missing, and only those")
    func commitOfBookDropsMissing() throws {
        try withTempDir { (tmp: URL) throws in
            let lostPicture = try blockedTarget("p1.jpg", in: tmp)
            let lostCover = try blockedTarget("c.jpg", in: tmp)
            let kept = tmp.appendingPathComponent("p2.jpg")
            let staged = StagedFiles()
            for f in [lostPicture, lostCover, kept] { _ = staged.stage(f, write: write("new")) }
            let book = Book(
                title: "T", author: "A",
                chapters: [
                    Chapter(index: 0, title: "One", paragraphs: ["a", "b"], images: [
                        ChapterImage(anchorParagraph: 0, path: lostPicture.path),
                        ChapterImage(anchorParagraph: 1, path: kept.path),
                    ]),
                    Chapter(index: 1, title: "Two", paragraphs: ["c"]),
                ],
                filePath: "content://b", coverPath: lostCover.path
            )

            let committed = staged.commit(book)

            #expect(committed.coverPath == nil)
            #expect(committed.chapters[0].images == [ChapterImage(anchorParagraph: 1, path: kept.path)])
            #expect(committed.chapters.map(\.paragraphs) == book.chapters.map(\.paragraphs))
        }
    }

    // ── temp names, isLiveTemp, sweepStale ───────────────────────────────────────────────────────

    @Test("the default temp name is <final name>.part-<lowercase UUID>")
    func defaultTempName() {
        let name = StagedFiles.defaultTempName(URL(fileURLWithPath: "/x/covers/abc.jpg"))
        let prefix = "abc.jpg.part-"
        #expect(name.hasPrefix(prefix))
        let uuid = String(name.dropFirst(prefix.count))
        #expect(UUID(uuidString: uuid) != nil)
        #expect(uuid == uuid.asciiLowercased())
        #expect(StagedFiles.defaultTempName(URL(fileURLWithPath: "/x/abc.jpg")) != name)
    }

    @Test("the stale age is one hour")
    func staleAge() { #expect(StagedFiles.STALE_TEMP_MILLIS == 3_600_000) }

    private let now = Date(timeIntervalSince1970: 100_000)
    private let uuid = "0123abcd-0123-4567-89ab-0123456789AB"

    private func file(_ name: String, in dir: URL, ageMillis: Int64) throws -> URL {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: f)
        let mtime = now.addingTimeInterval(-Double(ageMillis) / 1000)
        try fm.setAttributes([.modificationDate: mtime], ofItemAtPath: f.path)
        return f
    }

    @Test("isLiveTemp: a temp up to an hour old is live, an older one is not, and only a real temp name counts")
    func isLiveTempAgeRule() throws {
        try withTempDir { (tmp: URL) throws in
            let hour = StagedFiles.STALE_TEMP_MILLIS
            #expect(StagedFiles.isLiveTemp(try file("a.jpg.part-\(uuid)", in: tmp, ageMillis: hour), now: now))
            #expect(!StagedFiles.isLiveTemp(try file("b.jpg.part-\(uuid)", in: tmp, ageMillis: hour + 1), now: now))
            #expect(!StagedFiles.isLiveTemp(try file("c.jpg", in: tmp, ageMillis: 0), now: now))
            #expect(!StagedFiles.isLiveTemp(try file("pic.part-1.jpg", in: tmp, ageMillis: 0), now: now))
            #expect(!StagedFiles.isLiveTemp(try file("d.jpg.part-\(uuid)x", in: tmp, ageMillis: 0), now: now))
            #expect(!StagedFiles.isLiveTemp(try file("g.jpg.part-0123abcg-0123-4567-89ab-0123456789AB", in: tmp, ageMillis: 0), now: now))
            #expect(!StagedFiles.isLiveTemp(try file("h.jpg.part-0123abcd_0123-4567-89ab-0123456789AB", in: tmp, ageMillis: 0), now: now))
            // Java's `$` also matches before one final line terminator.
            #expect(StagedFiles.isLiveTemp(try file("e.jpg.part-\(uuid)\n", in: tmp, ageMillis: 0), now: now))
            #expect(!StagedFiles.isLiveTemp(try file("f.jpg.part-\(uuid)\n\n", in: tmp, ageMillis: 0), now: now))
            // A file that is not there has lastModified 0 in Java: never live.
            #expect(!StagedFiles.isLiveTemp(tmp.appendingPathComponent("gone.jpg.part-\(uuid)"), now: now))
        }
    }

    @Test("sweepStale deletes only stale temps in covers and images, never finals, fresh temps, links or other folders")
    func sweepStaleRule() throws {
        try withTempDir { (tmp: URL) throws in
            let hour = StagedFiles.STALE_TEMP_MILLIS
            let covers = tmp.appendingPathComponent("covers", isDirectory: true)
            let images = tmp.appendingPathComponent("images", isDirectory: true)
            let other = tmp.appendingPathComponent("other", isDirectory: true)
            let staleCover = try file("c.jpg.part-\(uuid)", in: covers, ageMillis: hour + 1)
            let staleImage = try file("p.jpg.part-\(uuid)", in: images, ageMillis: hour + 1)
            let freshImage = try file("q.jpg.part-\(uuid)", in: images, ageMillis: hour)
            let final = try file("pic.part-1.jpg", in: images, ageMillis: hour + 1)
            let staleElsewhere = try file("o.jpg.part-\(uuid)", in: other, ageMillis: hour + 1)
            let linkTarget = try file("target", in: other, ageMillis: hour + 1)
            let link = images.appendingPathComponent("l.jpg.part-\(uuid)")
            try fm.createSymbolicLink(at: link, withDestinationURL: linkTarget)
            let dir = images.appendingPathComponent("d.jpg.part-\(uuid)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: dir.path)

            StagedFiles.sweepStale(filesDir: tmp, now: now)

            #expect(!fm.fileExists(atPath: staleCover.path))
            #expect(!fm.fileExists(atPath: staleImage.path))
            #expect(fm.fileExists(atPath: freshImage.path))
            #expect(fm.fileExists(atPath: final.path))
            #expect(fm.fileExists(atPath: staleElsewhere.path))
            #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil)
            #expect(fm.fileExists(atPath: linkTarget.path))
            #expect(fm.fileExists(atPath: dir.path))
        }
    }

    @Test("sweepStale with no covers or images folder does nothing")
    func sweepStaleWithoutFolders() throws {
        try withTempDir { (tmp: URL) throws in
            StagedFiles.sweepStale(filesDir: tmp, now: now)
            #expect(try list(tmp) == [])
        }
    }
}
