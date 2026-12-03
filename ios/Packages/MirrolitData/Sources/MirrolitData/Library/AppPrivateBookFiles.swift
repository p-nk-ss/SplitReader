import Foundation
import MirrolitCore

/// `BookFiles` over the app's `filesDir`. A port of `AppPrivateBookFiles.kt` plus the iOS import
/// steps: iOS owns a copy of every library book.
///
/// File names: a book is `books/<key>.<ext>` (the key: 64 lower-case hex characters, the SHA-256 of
/// its content), an import's temp `books/incoming-<UUID>.part`; the parsers name a cover
/// `covers/<stableId(key)>.<ext>` and a picture `images/<stableId(key)>_<name>`, each possibly with
/// a `.part-<UUID>` temp next to it (`StagedFiles`). Nothing else under `filesDir` (the database
/// above all) is ever touched.
///
/// A key that is not a content key is no book: it finds nothing, deletes nothing and cannot be
/// adopted, so no caller can steer a path out of these folders.
public final class AppPrivateBookFiles: BookFiles {
    private let filesDir: URL
    private let now: @Sendable () -> Date

    public init(filesDir: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.filesDir = filesDir
        self.now = now
    }

    private var booksDir: URL { filesDir.appendingPathComponent(Self.BOOKS, isDirectory: true) }

    // ── Import ──────────────────────────────────────────────────────────────

    /// Copies a regular file (a link is followed) to a fresh incoming temp, dated now: a copy keeps
    /// the source's modification date, and a book downloaded yesterday would look like an import
    /// that died an hour ago to the orphan sweep.
    @concurrent
    public func copyIncoming(_ source: URL) async throws -> URL {
        let resolved = source.resolvingSymlinksInPath()
        guard isFile(resolved) else { throw NotABookFile(name: source.lastPathComponent) }
        try FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)
        let temp = newTemp()
        do {
            try Self.copyCancellably(resolved, to: temp)
            try markFresh(temp)
        } catch {
            try? FileManager.default.removeItem(at: temp) // a copy cut short
            throw error
        }
        return temp
    }

    /// Copies `source` to a new file `target` in 1 MiB reads, checking for cancellation before each:
    /// a cancelled import stops within one buffer, not at the end of a large file (`copyItem` cannot
    /// be stopped). The caller removes `target` on a throw.
    private static func copyCancellably(_ source: URL, to target: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
        }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        // One pool per buffer: `read(upToCount:)` hands back autoreleased storage, which would
        // otherwise pile up until the whole file is copied.
        while try autoreleasepool(invoking: { () throws -> Bool in
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty else { return false }
            try output.write(contentsOf: chunk)
            return true
        }) {}
        try output.close() // a write the system deferred fails here (a full disk), not silently
    }

    public func newTemp() -> URL {
        try? FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)
        return booksDir.appendingPathComponent("\(Self.INCOMING_PREFIX)\(UUID().uuidString)\(Self.INCOMING_SUFFIX)")
    }

    /// The owned copy comes out dated now whichever branch is taken: the kept copy may be an
    /// orphan the sweep would otherwise take while this import parses it.
    @concurrent
    public func adopt(_ temp: URL, key: String, ext: String) async throws -> URL {
        guard Self.isContentKey(key), !ext.isEmpty, !ext.contains("/"), !ext.contains("\0") else {
            throw MalformedBookName(key: key, ext: ext)
        }
        if let existing = keepExisting(key, discarding: temp) { return existing }
        try FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)
        let target = booksDir.appendingPathComponent("\(key).\(ext)")
        do {
            // A rename within `books/` (the temps live there): atomic, and it never replaces a file.
            try FileManager.default.moveItem(at: temp, to: target)
        } catch {
            // A copy for this key appeared since the look above: it wins.
            if let existing = keepExisting(key, discarding: temp) { return existing }
            throw error
        }
        try? markFresh(target)
        return target
    }

    /// The owned copy of `key`, dated now, with `temp` deleted; nil when there is none.
    private func keepExisting(_ key: String, discarding temp: URL) -> URL? {
        guard let existing = ownedFile(key) else { return nil }
        try? FileManager.default.removeItem(at: temp)
        try? markFresh(existing)
        return existing
    }

    private func markFresh(_ file: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: file.path)
    }

    /// Deletes an incoming temp; any other path (not in `books/`, or not named like a temp) is
    /// ignored.
    @concurrent
    public func discard(_ temp: URL) async {
        let parent = temp.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        let books = booksDir.standardizedFileURL.resolvingSymlinksInPath().path
        guard parent.unicodeScalars.elementsEqual(books.unicodeScalars), Self.isIncomingTemp(temp.lastPathComponent) else { return }
        try? FileManager.default.removeItem(at: temp)
    }

    @concurrent
    public func bookFile(for key: String) async -> URL? {
        ownedFile(key)
    }

    /// The regular file in `books/` named `<key>.<anything>`.
    private func ownedFile(_ key: String) -> URL? {
        guard Self.isContentKey(key),
              let names = try? FileManager.default.contentsOfDirectory(atPath: booksDir.path) else { return nil }
        return names.sorted()
            .filter { $0.hasPrefix("\(key).") }
            .map { booksDir.appendingPathComponent($0) }
            .first(where: isFile)
    }

    // ── Delete ──────────────────────────────────────────────────────────────

    @concurrent
    public func deleteFor(_ bookUri: String) async {
        guard Self.isContentKey(bookUri) else { return }
        // stableId is 16 hex chars, so "<id>." / "<id>_" can never match another book's files.
        let id = stableId(bookUri)
        deleteChildren(Self.COVERS) { $0.hasPrefix("\(id).") }
        deleteChildren(Self.IMAGES) { $0.hasPrefix("\(id)_") }
        deleteChildren(Self.BOOKS) { $0.hasPrefix("\(bookUri).") }
    }

    private func deleteChildren(_ dirName: String, matches: (String) -> Bool) {
        let dir = filesDir.appendingPathComponent(dirName, isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where matches(name) {
            let f = dir.appendingPathComponent(name)
            // A fresh `.part-<UUID>` may belong to a parse of this book that is still running
            // (opened, then deleted elsewhere); the parse removes it itself, or the sweep does later.
            if isFile(f) && !StagedFiles.isLiveTemp(f, now: now()) { try? FileManager.default.removeItem(at: f) }
        }
    }

    // ── Orphan sweep ────────────────────────────────────────────────────────

    @concurrent
    public func sweepOrphans(_ libraryUris: [String]) async {
        let library = Set(libraryUris)
        let owned = Set(libraryUris.map(stableId))
        let fm = FileManager.default
        // Every file of a book is named by its key or by stableId(key), so a file's book is known
        // from its name; anything named otherwise is not ours to judge. A book file joins its
        // covers' and pictures' group: an owned copy is no orphan while its book is being parsed.
        var byBook: [String: [URL]] = [:]
        var incoming: [URL] = []
        for dirName in [Self.COVERS, Self.IMAGES, Self.BOOKS] {
            let dir = filesDir.appendingPathComponent(dirName, isDirectory: true)
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in names {
                let f = dir.appendingPathComponent(name)
                switch dirName {
                case Self.COVERS, Self.IMAGES:
                    guard let id = Self.bookIdOf(name, separator: UInt8(ascii: dirName == Self.COVERS ? "." : "_")),
                          !owned.contains(id) else { continue }
                    byBook[id, default: []].append(f)
                default:
                    if Self.isIncomingTemp(name) {
                        incoming.append(f)
                    } else if let key = Self.bookKeyOf(name), !library.contains(key) {
                        byBook[stableId(key), default: []].append(f)
                    }
                }
            }
        }
        for bookFiles in byBook.values {
            // All of the book's files or none: an import in flight (no library row yet) has fresh
            // files, and may also show an old one it could not rewrite (StagedFiles.stage).
            if bookFiles.contains(where: { !isStale($0) }) { continue }
            bookFiles.forEach(deleteIfStale)
        }
        // An import's temp belongs to no book yet: alone, by its own age.
        incoming.forEach(deleteIfStale)
    }

    /// Deletes `f` if it is a plain file (not a link, not a folder) older than the sweep age --
    /// checked again here: a parse or import may have written it since the look above.
    private func deleteIfStale(_ f: URL) {
        if isStale(f) && !isSymbolicLink(f) && isFile(f) { try? FileManager.default.removeItem(at: f) }
    }

    private func isStale(_ f: URL) -> Bool {
        millis(now()) - lastModifiedMillis(f) > StagedFiles.STALE_TEMP_MILLIS
    }

    // ── Names ───────────────────────────────────────────────────────────────

    private static let BOOKS = "books"
    private static let COVERS = "covers"
    private static let IMAGES = "images"
    private static let INCOMING_PREFIX = "incoming-"
    private static let INCOMING_SUFFIX = ".part"
    /// Length of a `stableId`.
    private static let ID_LENGTH = 16
    /// Length of a content key.
    private static let KEY_LENGTH = 64

    /// A content key: exactly 64 lower-case hex characters.
    static func isContentKey(_ s: String) -> Bool {
        s.utf8.count == KEY_LENGTH && isLowerHex(s.utf8)
    }

    /// The stableId a cover (`<id>.<ext>`) or picture (`<id>_<name>`) file name starts with, or nil.
    private static func bookIdOf(_ name: String, separator: UInt8) -> String? {
        let bytes = Array(name.utf8)
        guard bytes.count > ID_LENGTH, bytes[ID_LENGTH] == separator, isLowerHex(bytes.prefix(ID_LENGTH)) else { return nil }
        return String(decoding: bytes.prefix(ID_LENGTH), as: UTF8.self)
    }

    /// The key a book file name (`<key>.<ext>`) starts with, or nil.
    private static func bookKeyOf(_ name: String) -> String? {
        let bytes = Array(name.utf8)
        guard bytes.count > KEY_LENGTH, bytes[KEY_LENGTH] == UInt8(ascii: "."), isLowerHex(bytes.prefix(KEY_LENGTH)) else { return nil }
        return String(decoding: bytes.prefix(KEY_LENGTH), as: UTF8.self)
    }

    /// `incoming-<UUID>.part`, the UUID as `newTemp` writes it.
    private static func isIncomingTemp(_ name: String) -> Bool {
        guard name.hasPrefix(INCOMING_PREFIX), name.hasSuffix(INCOMING_SUFFIX) else { return false }
        let middle = name.dropFirst(INCOMING_PREFIX.count).dropLast(INCOMING_SUFFIX.count)
        return middle.utf8.count == 36 && UUID(uuidString: String(middle)) != nil
    }

    private static func isLowerHex<S: Sequence>(_ bytes: S) -> Bool where S.Element == UInt8 {
        bytes.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }
    }
}

/// `adopt` was given a key that is not a content key, or an extension that is not a plain name.
struct MalformedBookName: Error, CustomStringConvertible {
    let key: String
    let ext: String
    var description: String { "Not a book file name: \(key).\(ext)" }
}

/// `copyIncoming` was given something that is not a file (a folder, such as a package).
struct NotABookFile: Error, CustomStringConvertible {
    let name: String
    var description: String { "Not a file: \(name)" }
}

/// Android's `File.isFile`: there (a link is followed), and not a folder.
private func isFile(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
}

private func isSymbolicLink(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
}

/// Java's `File.lastModified()`: milliseconds since 1970, 0 when the file is not there; a link is
/// followed.
private func lastModifiedMillis(_ url: URL) -> Int64 {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
          let date = attributes[.modificationDate] as? Date else { return 0 }
    return millis(date)
}

private func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded(.down)) }
