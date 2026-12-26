import Foundation
import MirrolitCore

/// Keys by content (the SHA-256 of the file, 64 lower-case hex characters, as the real one); nil when
/// the file cannot be read, when the reading task is cancelled (the real one checks before every
/// read) or when `unreadable` is set. Records the files read.
public final class FakeBookContentKeys: BookContentKeys, @unchecked Sendable {
    private let lock = NSLock()
    private var _reads: [URL] = []
    private var _unreadable = false
    private var _gate: Gate?

    public init() {}

    public var reads: [URL] { lock.withLock { _reads } }

    public var unreadable: Bool {
        get { lock.withLock { _unreadable } }
        set { lock.withLock { _unreadable = newValue } }
    }

    /// Holds every read until it opens or the reading task is cancelled; a cancelled read has no
    /// key, as the real one's.
    public var gate: Gate? {
        get { lock.withLock { _gate } }
        set { lock.withLock { _gate = newValue } }
    }

    public func keyOf(_ file: URL) async -> String? {
        lock.withLock { _reads.append(file) }
        if let gate {
            await withTaskCancellationHandler { await gate.wait() } onCancel: { gate.open() }
            if Task.isCancelled { return nil }
        }
        if unreadable || Task.isCancelled { return nil }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return contentKey(data)
    }
}

/// Book files on disk under `root` (a per-test temp dir): temps in `root/tmp`, owned copies in
/// `root/books/<key>.<ext>`, following `AppPrivateBookFiles`' rules a test can see through the port
/// (its contract suite in Data's tests runs both): an adopted copy is dated `now`; adopting a key that has a copy keeps (and re-dates) that copy and deletes the temp;
/// `sweepOrphans` deletes the owned copies of books not in the list that are older than an hour
/// (`StagedFiles.STALE_TEMP_MILLIS`) by `now`, and records every sweep.
///
/// Not modelled: the sweep judges each owned copy by itself, by its name's part before the first
/// "." (the real one judges only content-key names, and a book's files together: all or none);
/// covers and pictures (the fake stores none; the real sweep and `deleteFor` take
/// them, a book's files all or none), the sweep of stale import temps, a key that is not a content
/// key (the real one finds nothing and refuses to adopt it), a folder or link given to
/// `copyIncoming`, cancellation of a copy.
///
/// Without a root only `deleteFor` and `sweepOrphans` work (they record). With `log`, `deleteFor`
/// appends `"files <uri>"`.
public final class FakeBookFiles: BookFiles, @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL?
    private let log: CallLog?
    private var _deleted: [String] = []
    private var _sweeps: [[String]] = []
    private var _discarded: [URL] = []
    private var _copies = 0
    private var _fail = false
    private var _failSweep = false
    private var _skipWhenCancelled = false
    private var _beforeCopy: @Sendable () async -> Void = {}
    private var _failCopy: (any Error)?
    private var _adoptions: [Adoption] = []

    private let now: @Sendable () -> Date

    /// `now`: the clock that dates copies and judges a sweep's age (the real one's `now`).
    public init(root: URL? = nil, log: CallLog? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.log = log
        self.now = now
    }

    private func markFresh(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: file.path)
    }

    /// Books whose files `deleteFor` deleted, in order.
    public var deleted: [String] { lock.withLock { _deleted } }
    /// The library uris each orphan sweep was given.
    public var sweeps: [[String]] { lock.withLock { _sweeps } }
    /// Temps `discard` was called for, in order.
    public var discarded: [URL] { lock.withLock { _discarded } }
    /// How many `copyIncoming` calls have started.
    public var copies: Int { lock.withLock { _copies } }

    /// One `adopt` call: its key, and whether it kept an owned copy that was already there (the
    /// real one re-dates that copy).
    public struct Adoption: Equatable, Sendable {
        public let key: String
        public let keptExisting: Bool

        public init(key: String, keptExisting: Bool) {
            self.key = key
            self.keptExisting = keptExisting
        }
    }

    /// Every `adopt`, in order.
    public var adoptions: [Adoption] { lock.withLock { _adoptions } }

    /// `deleteFor` cannot remove anything (it never throws: it gives up, as the real one does).
    public var fail: Bool {
        get { lock.withLock { _fail } }
        set { lock.withLock { _fail = newValue } }
    }

    /// `sweepOrphans` cannot read the folders (it gives up).
    public var failSweep: Bool {
        get { lock.withLock { _failSweep } }
        set { lock.withLock { _failSweep = newValue } }
    }

    /// `deleteFor` stops before doing anything in a cancelled task, as a cancellable file operation would.
    public var skipWhenCancelled: Bool {
        get { lock.withLock { _skipWhenCancelled } }
        set { lock.withLock { _skipWhenCancelled = newValue } }
    }

    /// Runs at the start of every `copyIncoming` (the tests log the copy there).
    public var beforeCopy: @Sendable () async -> Void {
        get { lock.withLock { _beforeCopy } }
        set { lock.withLock { _beforeCopy = newValue } }
    }

    /// Thrown by `copyIncoming` (after `beforeCopy`), before it writes anything.
    public var failCopy: (any Error)? {
        get { lock.withLock { _failCopy } }
        set { lock.withLock { _failCopy = newValue } }
    }

    private var tmpDir: URL { root!.appendingPathComponent("tmp", isDirectory: true) }
    private var booksDir: URL { root!.appendingPathComponent("books", isDirectory: true) }

    /// The files in `books/` and `tmp/`, by name, sorted.
    public var ownedFiles: [String] { names(in: booksDir) }
    public var tempFiles: [String] { names(in: tmpDir) }

    private func names(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    public func copyIncoming(_ source: URL) async throws -> URL {
        lock.withLock { _copies += 1 }
        await beforeCopy()
        if let failCopy { throw failCopy }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let temp = newTemp()
        try FileManager.default.copyItem(at: source, to: temp)
        return temp
    }

    public func newTemp() -> URL {
        tmpDir.appendingPathComponent("incoming-\(UUID().uuidString)")
    }

    public func adopt(_ temp: URL, key: String, ext: String) async throws -> URL {
        try FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)
        let target = booksDir.appendingPathComponent("\(key).\(ext)")
        if let existing = await bookFile(for: key) {
            lock.withLock { _adoptions.append(Adoption(key: key, keptExisting: true)) }
            try? FileManager.default.removeItem(at: temp)
            markFresh(existing)
            return existing
        }
        lock.withLock { _adoptions.append(Adoption(key: key, keptExisting: false)) }
        try FileManager.default.moveItem(at: temp, to: target)
        markFresh(target)
        return target
    }

    public func discard(_ temp: URL) async {
        lock.withLock { _discarded.append(temp) }
        try? FileManager.default.removeItem(at: temp)
    }

    public func bookFile(for key: String) async -> URL? {
        guard root != nil else { return nil }
        return names(in: booksDir).first { $0.hasPrefix("\(key).") }.map { booksDir.appendingPathComponent($0) }
    }

    public func deleteFor(_ bookUri: String) async {
        if fail { return }
        if skipWhenCancelled && Task.isCancelled { return }
        log?.add("files \(bookUri)")
        lock.withLock { _deleted.append(bookUri) }
        if let file = await bookFile(for: bookUri) { try? FileManager.default.removeItem(at: file) }
    }

    public func sweepOrphans(_ libraryUris: [String]) async {
        if failSweep { return }
        lock.withLock { _sweeps.append(libraryUris) }
        guard root != nil else { return }
        let library = Set(libraryUris)
        let nowMillis = Int64((now().timeIntervalSince1970 * 1000).rounded(.down))
        for name in names(in: booksDir) {
            guard let dot = name.firstIndex(of: "."), !library.contains(String(name[..<dot])) else { continue }
            let file = booksDir.appendingPathComponent(name)
            let modified = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? nil
            guard let modified else { continue }
            let age = nowMillis - Int64((modified.timeIntervalSince1970 * 1000).rounded(.down))
            if age > StagedFiles.STALE_TEMP_MILLIS { try? FileManager.default.removeItem(at: file) }
        }
    }
}
