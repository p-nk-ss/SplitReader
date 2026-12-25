import CryptoKit
import Foundation
import Testing
@testable import MirrolitCore

// A port of `fakes/LibraryFakes.kt` (and the per-book part of `FakeReadingPreferences.kt`). Every
// fake records its calls in order and can fail on demand. State is behind a lock: the use cases
// call the fakes from their own actors.

/// One call log shared between fakes, so a test sees the order across them (Kotlin: `log`).
final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    func add(_ entry: String) { lock.withLock { recorded.append(entry) } }
    var entries: [String] { lock.withLock { recorded } }
}

/// Holds a step until the test opens it (Kotlin: `CompletableDeferred.await()`). `reached` is set
/// when the first caller arrives.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var arrived = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var reached: Bool { lock.withLock { arrived } }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                arrived = true
                if isOpen { return true }
                waiters.append(c)
                return false
            }
            if resumeNow { c.resume() }
        }
    }

    func open() {
        let toResume = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiters = [] }
            return waiters
        }
        toResume.forEach { $0.resume() }
    }
}

/// Waits (bounded, about 2 s) until `condition` holds, yielding to the other tasks meanwhile; a
/// timeout is recorded as an issue.
func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<2_000 where !condition() {
        try? await Task.sleep(for: .milliseconds(1))
    }
    if !condition() { Issue.record("the condition never held", sourceLocation: sourceLocation) }
}

struct FakeFailure: Error, LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// An in-memory library. A removed book is hidden from every read until it is saved again, as in
/// the real one. With `log`, a delete appends `"row <uri>"`, a remove `"hide <uri>"`, a save
/// `"save <uri>"`.
final class FakeBookLibraryRepository: BookLibraryRepository, @unchecked Sendable {
    private let lock = NSLock()
    private let log: CallLog?
    private var shown: [LibraryBook] = []
    private var hidden: Set<String> = []
    private var subscribers: [UUID: AsyncStream<[LibraryBook]>.Continuation] = [:]
    private var _failDelete: (any Error)?
    private var _failSave: (any Error)?
    private var _failExists: (any Error)?
    private var _failRead: (any Error)?

    init(log: CallLog? = nil) { self.log = log }

    /// Thrown by `removeBook` and `deleteBook` before they change anything.
    var failDelete: (any Error)? {
        get { lock.withLock { _failDelete } }
        set { lock.withLock { _failDelete = newValue } }
    }

    /// Thrown by `saveBook` before it changes anything.
    var failSave: (any Error)? {
        get { lock.withLock { _failSave } }
        set { lock.withLock { _failSave = newValue } }
    }

    /// Thrown by `exists`.
    var failExists: (any Error)? {
        get { lock.withLock { _failExists } }
        set { lock.withLock { _failExists = newValue } }
    }

    /// A database that cannot be read: `allBooks` throws it, and a new `getAllBooks` stream delivers
    /// nothing (it waits, as Data's observes again; no stream of this fake ends by itself).
    var failRead: (any Error)? {
        get { lock.withLock { _failRead } }
        set { lock.withLock { _failRead = newValue } }
    }

    private var _cancellable = false

    /// Every async access throws `CancellationError` in a cancelled task, as GRDB's do.
    var cancellable: Bool {
        get { lock.withLock { _cancellable } }
        set { lock.withLock { _cancellable = newValue } }
    }

    private func checkCancellation() throws {
        if cancellable { try Task.checkCancellation() }
    }

    private var _beforeCount: @Sendable () async -> Void = {}

    /// Runs at the start of every `bookCount`: a test can hold a count here.
    var beforeCount: @Sendable () async -> Void {
        get { lock.withLock { _beforeCount } }
        set { lock.withLock { _beforeCount = newValue } }
    }

    /// Books taken out with `removeBook`: kept, hidden.
    var removed: Set<String> { lock.withLock { hidden } }

    /// The library as `getAllBooks` shows it now.
    var books: [LibraryBook] { lock.withLock { shown } }

    func put(_ uri: String, title: String = "T") {
        let snapshot = lock.withLock { () -> [LibraryBook] in
            hidden.remove(uri)
            shown.removeAll { $0.uri == uri }
            shown.append(LibraryBook(uri: uri, title: title, author: "A", coverPath: nil, lastOpenedAt: 0, chapterCount: 0, synopsis: nil))
            return shown
        }
        publish(snapshot)
    }

    private func publish(_ snapshot: [LibraryBook]) {
        let continuations = lock.withLock { Array(subscribers.values) }
        continuations.forEach { $0.yield(snapshot) }
    }

    func getAllBooks() -> AsyncStream<[LibraryBook]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [LibraryBook].self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { _ = self?.subscribers.removeValue(forKey: id) } }
        lock.withLock {
            subscribers[id] = continuation
            if _failRead == nil { continuation.yield(shown) }
        }
        return stream
    }

    func allBooks() async throws -> [LibraryBook] {
        try checkCancellation()
        if let failRead { throw failRead }
        return books
    }

    func saveBook(_ book: Book) async throws {
        try checkCancellation()
        if let failSave { throw failSave }
        log?.add("save \(book.filePath)")
        put(book.filePath, title: book.title)
    }

    private var _touched: [String] = []

    /// Books `touchBook` was called for, in order.
    var touched: [String] { lock.withLock { _touched } }

    private var _failTouch: (any Error)?

    /// Thrown by `touchBook` (after it records the call).
    var failTouch: (any Error)? {
        get { lock.withLock { _failTouch } }
        set { lock.withLock { _failTouch = newValue } }
    }

    func touchBook(_ uri: String) async throws {
        try checkCancellation()
        lock.withLock { _touched.append(uri) }
        if let failTouch { throw failTouch }
    }

    func removeBook(_ uri: String) async throws {
        try checkCancellation()
        if let failDelete { throw failDelete }
        log?.add("hide \(uri)")
        let snapshot = lock.withLock { () -> [LibraryBook] in
            if shown.contains(where: { $0.uri == uri }) { hidden.insert(uri) }
            shown.removeAll { $0.uri == uri }
            return shown
        }
        publish(snapshot)
    }

    func deleteBook(_ uri: String) async throws {
        try checkCancellation()
        if let failDelete { throw failDelete }
        log?.add("row \(uri)")
        let snapshot = lock.withLock { () -> [LibraryBook] in
            hidden.remove(uri)
            shown.removeAll { $0.uri == uri }
            return shown
        }
        publish(snapshot)
    }

    func bookCount() async throws -> Int {
        try checkCancellation()
        await beforeCount()
        return books.count
    }

    func exists(_ uri: String) async throws -> Bool {
        try checkCancellation()
        if let failExists { throw failExists }
        return books.contains { $0.uri == uri }
    }

    func stored(_ uri: String) async throws -> StoredBook? {
        try checkCancellation()
        return lock.withLock {
            if shown.contains(where: { $0.uri == uri }) { return StoredBook(uri: uri, contentKey: uri, removed: false) }
            if hidden.contains(uri) { return StoredBook(uri: uri, contentKey: uri, removed: true) }
            return nil
        }
    }
}

/// Keys by content (the SHA-256 of the file, as the real one); nil when the file cannot be read or
/// `unreadable` is set. Records the files read.
final class FakeBookContentKeys: BookContentKeys, @unchecked Sendable {
    private let lock = NSLock()
    private var _reads: [URL] = []
    private var _unreadable = false

    var reads: [URL] { lock.withLock { _reads } }

    var unreadable: Bool {
        get { lock.withLock { _unreadable } }
        set { lock.withLock { _unreadable = newValue } }
    }

    private var _gate: Gate?

    /// Holds every read until it opens or the reading task is cancelled; a cancelled read has no
    /// key, as the real one's.
    var gate: Gate? {
        get { lock.withLock { _gate } }
        set { lock.withLock { _gate = newValue } }
    }

    func keyOf(_ file: URL) async -> String? {
        lock.withLock { _reads.append(file) }
        if let gate {
            await withTaskCancellationHandler { await gate.wait() } onCancel: { gate.open() }
            if Task.isCancelled { return nil }
        }
        if unreadable { return nil }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return contentKey(data)
    }
}

/// The content key of `data`: what `FakeBookContentKeys` (and the real one) gives its file.
func contentKey(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// Book files on disk under `root` (a per-test temp dir): temps in `root/tmp`, owned copies in
/// `root/books/<key>.<ext>`. Without a root only `deleteFor` and `sweepOrphans` work (they record).
/// With `log`, `deleteFor` appends `"files <uri>"`.
final class FakeBookFiles: BookFiles, @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL?
    private let log: CallLog?
    private var _deleted: [String] = []
    private var _sweeps: [[String]] = []
    private var _discarded: [URL] = []
    private var _fail = false
    private var _failSweep = false
    private var _skipWhenCancelled = false

    init(root: URL? = nil, log: CallLog? = nil) {
        self.root = root
        self.log = log
    }

    /// Books whose files `deleteFor` deleted, in order.
    var deleted: [String] { lock.withLock { _deleted } }
    /// The library uris each orphan sweep was given.
    var sweeps: [[String]] { lock.withLock { _sweeps } }
    /// Temps `discard` was called for, in order.
    var discarded: [URL] { lock.withLock { _discarded } }

    /// One `adopt` call: its key, and whether it kept an owned copy that was already there (the
    /// real one re-dates that copy).
    struct Adoption: Equatable {
        let key: String
        let keptExisting: Bool
    }

    private var _adoptions: [Adoption] = []

    /// Every `adopt`, in order.
    var adoptions: [Adoption] { lock.withLock { _adoptions } }

    /// `deleteFor` cannot remove anything (it never throws: it gives up, as the real one does).
    var fail: Bool {
        get { lock.withLock { _fail } }
        set { lock.withLock { _fail = newValue } }
    }

    /// `sweepOrphans` cannot read the folders (it gives up).
    var failSweep: Bool {
        get { lock.withLock { _failSweep } }
        set { lock.withLock { _failSweep = newValue } }
    }

    /// `deleteFor` stops before doing anything in a cancelled task, as a cancellable file operation would.
    var skipWhenCancelled: Bool {
        get { lock.withLock { _skipWhenCancelled } }
        set { lock.withLock { _skipWhenCancelled = newValue } }
    }

    private var _beforeCopy: @Sendable () async -> Void = {}

    /// Runs at the start of every `copyIncoming` (the tests log the copy there).
    var beforeCopy: @Sendable () async -> Void {
        get { lock.withLock { _beforeCopy } }
        set { lock.withLock { _beforeCopy = newValue } }
    }

    private var tmpDir: URL { root!.appendingPathComponent("tmp", isDirectory: true) }
    private var booksDir: URL { root!.appendingPathComponent("books", isDirectory: true) }

    /// The files in `books/` and `tmp/`, by name, sorted.
    var ownedFiles: [String] { names(in: booksDir) }
    var tempFiles: [String] { names(in: tmpDir) }

    private func names(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private var _failCopy: (any Error)?

    /// Thrown by `copyIncoming` (after `beforeCopy`), before it writes anything.
    var failCopy: (any Error)? {
        get { lock.withLock { _failCopy } }
        set { lock.withLock { _failCopy = newValue } }
    }

    func copyIncoming(_ source: URL) async throws -> URL {
        await beforeCopy()
        if let failCopy { throw failCopy }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let temp = newTemp()
        try FileManager.default.copyItem(at: source, to: temp)
        return temp
    }

    func newTemp() -> URL {
        tmpDir.appendingPathComponent("incoming-\(UUID().uuidString)")
    }

    func adopt(_ temp: URL, key: String, ext: String) async throws -> URL {
        try FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)
        let target = booksDir.appendingPathComponent("\(key).\(ext)")
        if let existing = await bookFile(for: key) {
            lock.withLock { _adoptions.append(Adoption(key: key, keptExisting: true)) }
            try? FileManager.default.removeItem(at: temp)
            return existing
        }
        lock.withLock { _adoptions.append(Adoption(key: key, keptExisting: false)) }
        try FileManager.default.moveItem(at: temp, to: target)
        return target
    }

    func discard(_ temp: URL) async {
        lock.withLock { _discarded.append(temp) }
        try? FileManager.default.removeItem(at: temp)
    }

    func bookFile(for key: String) async -> URL? {
        guard root != nil else { return nil }
        return names(in: booksDir).first { $0.hasPrefix("\(key).") }.map { booksDir.appendingPathComponent($0) }
    }

    func deleteFor(_ bookUri: String) async {
        if fail { return }
        if skipWhenCancelled && Task.isCancelled { return }
        log?.add("files \(bookUri)")
        lock.withLock { _deleted.append(bookUri) }
        if let file = await bookFile(for: bookUri) { try? FileManager.default.removeItem(at: file) }
    }

    func sweepOrphans(_ libraryUris: [String]) async {
        if failSweep { return }
        lock.withLock { _sweeps.append(libraryUris) }
    }
}

/// The per-book reading data in memory. The lock is recursive: an appearance transform may read
/// `appearance` back.
final class FakeReadingPreferences: ReadingPreferences, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var positions: [String: ReadingPosition] = [:]
    private var progress: [String: Float] = [:]
    private var excerpts: [String: String] = [:]
    private var finished: Set<String> = []
    private var _forgotten: [String] = []

    /// Every book `forgetBook` was called for, in order.
    var forgotten: [String] { lock.withLock { _forgotten } }

    func saveReadingPosition(_ bookUri: String, _ position: ReadingPosition) { lock.withLock { positions[bookUri] = position } }
    func getReadingPosition(_ bookUri: String) -> ReadingPosition { lock.withLock { positions[bookUri] ?? .START } }
    func saveProgress(_ bookUri: String, _ progress: Float) { lock.withLock { self.progress[bookUri] = progress } }
    func getProgress(_ bookUri: String) -> Float? { lock.withLock { progress[bookUri] } }
    func saveExcerpt(_ bookUri: String, _ excerpt: String) { lock.withLock { excerpts[bookUri] = excerpt } }
    func getExcerpt(_ bookUri: String) -> String? { lock.withLock { excerpts[bookUri] } }
    func markFinished(_ bookUri: String) { _ = lock.withLock { finished.insert(bookUri) } }
    func isFinished(_ bookUri: String) -> Bool { lock.withLock { finished.contains(bookUri) } }

    func forgetBook(_ bookUri: String) {
        lock.withLock {
            _forgotten.append(bookUri)
            positions[bookUri] = nil
            progress[bookUri] = nil
            excerpts[bookUri] = nil
            finished.remove(bookUri)
            sourceLanguages[bookUri] = nil
        }
    }

    private var targetLanguage = Language.english
    private var sourceLanguages: [String: Language] = [:]

    func getTargetLanguage() -> Language { lock.withLock { targetLanguage } }
    func setTargetLanguage(_ language: Language) { lock.withLock { targetLanguage = language } }
    func getSourceLanguage(_ bookUri: String) -> Language? { lock.withLock { sourceLanguages[bookUri] } }
    func setSourceLanguage(_ bookUri: String, _ language: Language?) { lock.withLock { sourceLanguages[bookUri] = language } }

    // The chosen translator as the stored name, so a name this app does not have can be stored.
    // With `translatorLog`, every write appends `"select <NAME>"` or `"clear provider"` to it.
    private var _translatorName: String?
    private let translatorLog: WriteLog?

    init(translatorName: String? = nil, translatorLog: WriteLog? = nil) {
        _translatorName = translatorName
        self.translatorLog = translatorLog
    }

    /// The stored name as written (nil when none is stored).
    var translatorName: String? { lock.withLock { _translatorName } }

    func getTranslatorProvider() -> TranslationProvider? {
        lock.withLock { _translatorName.flatMap(TranslationProvider.init(rawValue:)) }
    }

    func setTranslatorProvider(_ provider: TranslationProvider) {
        lock.withLock {
            translatorLog?.append("select \(provider.rawValue)")
            _translatorName = provider.rawValue
        }
    }

    func clearTranslatorProvider() {
        lock.withLock {
            translatorLog?.append("clear provider")
            _translatorName = nil
        }
    }

    // Read aloud: in memory, `ReadingDefaults` until saved, unclamped (as the manager).
    private var ttsRate = ReadingDefaults.TTS_RATE
    private var ttsPitch = ReadingDefaults.TTS_PITCH

    func saveTtsRate(_ rate: Float) { lock.withLock { ttsRate = rate } }
    func getTtsRate() -> Float { lock.withLock { ttsRate } }
    func saveTtsPitch(_ pitch: Float) { lock.withLock { ttsPitch = pitch } }
    func getTtsPitch() -> Float { lock.withLock { ttsPitch } }

    // The appearance in memory: sanitized on update, published to every stream (current first).
    private var _appearance = ReadingAppearance.defaults
    private var subscribers: [UUID: AsyncStream<ReadingAppearance>.Continuation] = [:]

    var appearance: ReadingAppearance { lock.withLock { _appearance } }

    func appearanceUpdates() -> AsyncStream<ReadingAppearance> {
        let (stream, continuation) = AsyncStream.makeStream(of: ReadingAppearance.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { _ = self?.subscribers.removeValue(forKey: id) } }
        lock.withLock {
            subscribers[id] = continuation
            continuation.yield(_appearance)
        }
        return stream
    }

    func updateAppearance(_ transform: @Sendable (ReadingAppearance) -> ReadingAppearance) {
        lock.withLock {
            let next = transform(_appearance).sanitized()
            if next == _appearance { return }
            _appearance = next
            for continuation in subscribers.values { continuation.yield(next) }
        }
    }
}

/// The entitlement as a value with its subscribers.
final class FakeEntitlement: EntitlementRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var premium: Bool
    private var subscribers: [UUID: AsyncStream<Bool>.Continuation] = [:]

    init(premium: Bool = false) { self.premium = premium }

    func isPremium() async -> Bool { lock.withLock { premium } }

    func premiumUpdates() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { _ = self?.subscribers.removeValue(forKey: id) } }
        lock.withLock {
            subscribers[id] = continuation
            continuation.yield(premium)
        }
        return stream
    }

    func setPremium(_ premium: Bool) {
        let continuations = lock.withLock { () -> [AsyncStream<Bool>.Continuation] in
            self.premium = premium
            return Array(subscribers.values)
        }
        continuations.forEach { $0.yield(premium) }
    }
}
