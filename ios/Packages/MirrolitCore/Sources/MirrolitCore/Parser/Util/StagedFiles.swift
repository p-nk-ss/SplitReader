import Foundation

/// The cover and pictures a parse writes, held back until the whole parse has succeeded.
///
/// Books are re-parsed on every open, and a parse's final paths (`filesDir/covers/<stableId>.<ext>`,
/// `filesDir/images/<bookHash>_<name>.<ext>`) are deterministic per book URI -- the SAME files an
/// owned book's cover and chapter images are. So each file is written to a temp file next to its
/// target (`stage`); `commit` moves them all over their targets once the parse has succeeded, and
/// `rollback` deletes them when it fails or is cancelled, leaving the owned files untouched.
///
/// One per parse; not shared across tasks (hence not `Sendable`).
public final class StagedFiles {
    private struct Staged { let temp: URL; let target: URL; let ownOnly: Bool }

    /// Name of the temp file a picture is staged in, next to its final file; unique per parse.
    private let tempNameFor: (URL) -> String

    private var staged: [Staged] = []

    private var lost = 0
    private var firstLoss: (any Error)?

    init(tempNameFor: @escaping (URL) -> String = StagedFiles.defaultTempName) {
        self.tempNameFor = tempNameFor
    }

    /// A cover or picture that could not be saved. The book still opens, without it -- which is why
    /// nobody would ever hear of it: `reportLost` says so once per parse.
    func noteLost(_ cause: any Error) {
        lost += 1
        if firstLoss == nil { firstLoss = cause }
    }

    /// Records the pictures lost so far as ONE non-fatal ("3 pictures of an EPUB book could not be
    /// saved", with the first cause), not one per picture: a full disk loses every picture of the book.
    /// `book` is the format with its article ("an EPUB"). Nothing lost, nothing recorded.
    func reportLost(_ reporter: any CrashReporter, book: String) {
        guard let cause = firstLoss else { return }
        let count = lost
        lost = 0
        firstLoss = nil
        // Kotlin catches a throwing reporter here; `recordNonFatal` cannot throw in Swift.
        reporter.recordNonFatal(cause, message: "\(count) picture\(count == 1 ? "" : "s") of \(book) book could not be saved")
    }

    /// Writes `target`'s new content to a temp file next to it via `write` and stages it. Returns
    /// true when `target`'s path may be shown by the book: the new content is staged, or the write
    /// failed (e.g. disk nearly full) but the owned file from an earlier parse is still there, intact
    /// -- a re-parse that cannot rewrite a picture must not take it away for the session.
    ///
    /// A cover's file is only ever the cover's; a picture's may be another picture of the book, whose
    /// name this one has got since. So a picture gives `isSame`, which tells whether the owned file holds
    /// it, and shows nothing when it does not. After a move that fails, `commit` compares the two files.
    ///
    /// A failed write is never staged (it can never be moved over the owned file): its temp is
    /// deleted and the loss is noted either way. False only when there is no file to show at all.
    func stage(_ target: URL, isSame: ((URL) -> Bool)? = nil, write: (URL) throws -> Void) -> Bool {
        let temp = target.deletingLastPathComponent().appendingPathComponent(tempNameFor(target))
        do {
            try write(temp)
            staged.append(Staged(temp: temp, target: target, ownOnly: isSame != nil))
            return true
        } catch {
            Self.delete(temp)
            noteLost(error)
            return Self.isFile(target) && isSame?(target) != false
        }
    }

    /// Moves every staged file over its target (replacing the old file), in staging order.
    ///
    /// One file that cannot be moved never fails the parse (it would fail on every open of the book):
    /// its temp is deleted, the loss is noted (`reportLost`) and the rest are still moved. Returns the
    /// final paths that hold NO file afterwards -- a book must not reference those. A target that was
    /// already there when its move failed is still the owned, valid cover or picture and is not returned,
    /// unless it is seen to be another picture (`stage`) or the temp is gone and nobody can tell.
    func commit() -> Set<String> {
        var failed: [URL] = []
        var others: Set<String> = [] // targets that hold another picture
        for s in staged {
            do {
                try Self.move(s.temp, onto: s.target)
                others.remove(s.target.path)
            } catch {
                if s.ownOnly {
                    if Self.sameContent(s.temp, s.target) { others.remove(s.target.path) } else { others.insert(s.target.path) }
                }
                Self.delete(s.temp)
                noteLost(error)
                failed.append(s.target)
            }
        }
        staged.removeAll()
        // Looked at only now: the same target may have been staged twice, and a later move may have filled it.
        return Set(failed.filter { !Self.isFile($0) || others.contains($0.path) }.map(\.path))
    }

    /// `commit`, for the parsers: `book` was built with the FINAL paths before anything was moved, so
    /// the cover and the pictures whose files did not make it are taken out of it here. Text, chapters
    /// and paragraph indices are never changed.
    func commit(_ book: Book) -> Book {
        let missing = commit()
        if missing.isEmpty { return book }
        var result = book
        if let cover = book.coverPath, missing.contains(cover) { result.coverPath = nil }
        result.chapters = book.chapters.map { ch in
            if !ch.images.contains(where: { missing.contains($0.path) }) { return ch }
            var copy = ch
            copy.images = ch.images.filter { !missing.contains($0.path) }
            return copy
        }
        return result
    }

    /// Whether two files hold the same bytes; false when either cannot be read. Read block by block:
    /// a picture may be of any size.
    static func sameContent(_ a: URL, _ b: URL) -> Bool {
        guard let x = try? FileHandle(forReadingFrom: a) else { return false }
        defer { try? x.close() }
        guard let y = try? FileHandle(forReadingFrom: b) else { return false }
        defer { try? y.close() }
        do {
            guard try x.seekToEnd() == y.seekToEnd() else { return false }
            try x.seek(toOffset: 0)
            try y.seek(toOffset: 0)
            while true {
                // One pool per block: `read` hands over autoreleased data.
                let (same, atEnd) = try autoreleasepool {
                    let ofA = try x.read(upToCount: BLOCK) ?? Data()
                    let ofB = try y.read(upToCount: BLOCK) ?? Data()
                    return (ofA == ofB, ofA.isEmpty)
                }
                if !same { return false }
                if atEnd { return true }
            }
        } catch {
            return false
        }
    }

    private static let BLOCK = 64 * 1024

    /// Best-effort delete of this parse's temp files (never a target).
    func rollback() {
        for s in staged {
            Self.delete(s.temp)
        }
        staged.removeAll()
    }

    /// Kotlin's `Files.move(temp, target, REPLACE_EXISTING, ATOMIC_MOVE)`, which on Unix is
    /// `rename(2)` (checked in jshell: a move onto a directory fails with "Is a directory", the
    /// directory and the temp both stay). Not `FileManager.replaceItemAt`: it replaces even a
    /// non-empty directory squatting on the target, where Kotlin keeps it and reports the path lost.
    /// Either way the old file stays or the new one is complete.
    ///
    /// The `AtomicMoveNotSupportedException` branch (`EXDEV`) cannot occur for a temp next to its
    /// target; it is kept as Kotlin's plain `REPLACE_EXISTING` move: remove the old file (an empty
    /// directory too, never a non-empty one), then move.
    private static func move(_ temp: URL, onto target: URL) throws {
        if rename(temp.path, target.path) == 0 { return }
        let err = errno
        guard err == EXDEV else { throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO) }
        if remove(target.path) != 0 && errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try FileManager.default.moveItem(at: temp, to: target)
    }

    /// Java `File.delete()`, best-effort: a file, a link or an empty directory -- never a directory with
    /// something in it, as `FileManager.removeItem` would.
    private static func delete(_ temp: URL) { _ = remove(temp.path) }

    /// Java `File.isFile`: a regular file (a link is followed).
    private static func isFile(_ f: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: f.path, isDirectory: &isDir) && !isDir.boolValue
    }

    /// Marks a staged file's temp name: `<final name>.part-<UUID>`.
    private static let TEMP_MARKER = ".part-"
    /// The age after which a temp -- and, for the orphan sweep, any file of a book -- is no longer
    /// "fresh": its parse or import is taken to be dead.
    public static let STALE_TEMP_MILLIS: Int64 = 60 * 60 * 1000

    /// `<final name>.part-<UUID>`, the UUID in Java's lowercase form.
    static let defaultTempName: @Sendable (URL) -> String = { target in
        "\(target.lastPathComponent)\(TEMP_MARKER)\(UUID().uuidString.asciiLowercased())"
    }

    /// Kotlin's `TEMP_NAME_PATTERN.containsMatchIn(name)` for
    /// `\.part-[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`:
    /// matches only a real temp name's suffix, the exact shape `defaultTempName` produces, anchored
    /// at the end of the name. A final picture file whose name happens to contain the literal
    /// substring ".part-" (e.g. an fb2 binary id "pic.part-1") must NOT match. Java's `$` (no
    /// MULTILINE) also matches before ONE final line terminator (`\n`, `\r\n`, `\r`, U+0085, U+2028,
    /// U+2029 -- `java.util.regex.Pattern` javadoc, "Line terminators"; checked in jshell for the
    /// first four), so that is accepted too.
    static func isTempName(_ name: String) -> Bool {
        var scalars = Array(name.unicodeScalars)
        if scalars.count >= 2, scalars[scalars.count - 2] == "\r", scalars[scalars.count - 1] == "\n" {
            scalars.removeLast(2)
        } else if let last = scalars.last, ["\n", "\r", "\u{85}", "\u{2028}", "\u{2029}"].contains(last) {
            scalars.removeLast()
        }
        let shape = Array(".part-hhhhhhhh-hhhh-hhhh-hhhh-hhhhhhhhhhhh".unicodeScalars)
        guard scalars.count >= shape.count else { return false }
        for (s, p) in zip(scalars.suffix(shape.count), shape) {
            if p == "h" {
                let hex = ("0"..."9").contains(s) || ("a"..."f").contains(s) || ("A"..."F").contains(s)
                if !hex { return false }
            } else if s != p {
                return false
            }
        }
        return true
    }

    /// Java `File.lastModified()`: milliseconds since the epoch, 0 when the file is not there; a link
    /// is followed (`attributesOfItem` alone would not).
    private static func lastModifiedMillis(_ file: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path),
              let date = attrs[.modificationDate] as? Date else { return 0 }
        return millis(date)
    }

    private static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded(.down)) }

    /// True for a `.part-<UUID>` temp file young enough that the parse that wrote it may still be
    /// running (younger than `STALE_TEMP_MILLIS`). Nobody but that parse may delete it; once it is
    /// older, `sweepStale` does.
    public static func isLiveTemp(_ file: URL, now: Date = Date()) -> Bool {
        isTempName(file.lastPathComponent) && millis(now) - lastModifiedMillis(file) <= STALE_TEMP_MILLIS
    }

    /// Deletes `*.part-<UUID>` temp files in `filesDir/covers` and `filesDir/images` older than
    /// `STALE_TEMP_MILLIS` -- left by a parse the process died in. A running parse's temps are
    /// fresh, so they are never touched. Plain files only; a symbolic link is left alone. Best-effort.
    ///
    /// Known limit: "fresh" is the file's age, not "its parse is alive". A single parse that runs
    /// longer than `STALE_TEMP_MILLIS` after writing a picture can have that temp swept by another
    /// book's parse; its commit then drops that one picture (or keeps the owned file) -- see
    /// `commit` -- and the next open writes it again. Accepted: no parse comes near an hour.
    public static func sweepStale(filesDir: URL, now: Date = Date()) {
        let fm = FileManager.default
        for dirName in ["covers", "images"] {
            let dir = filesDir.appendingPathComponent(dirName, isDirectory: true)
            guard let children = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in children {
                if !isTempName(name) { continue }
                let f = dir.appendingPathComponent(name)
                let isLink = (try? fm.attributesOfItem(atPath: f.path)[.type] as? FileAttributeType) == .typeSymbolicLink
                if isLink || !isFile(f) { continue }
                if millis(now) - lastModifiedMillis(f) > STALE_TEMP_MILLIS { try? fm.removeItem(at: f) }
            }
        }
    }
}
