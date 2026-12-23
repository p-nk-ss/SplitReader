import CryptoKit
import Foundation
import MirrolitCore
import Testing

// Hand-written fakes of the Core ports for the view-model tests (after `fakes/LibraryFakes.kt` and
// MirrolitCore's test fakes, which this target cannot import). State is behind a lock: the use
// cases call the fakes from their own actors.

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

/// Waits (bounded, about 5 s) until `condition` holds, letting the other tasks run meanwhile; a
/// timeout is recorded as an issue.
@MainActor
func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<500 where !condition() {
        try? await Task.sleep(for: .milliseconds(10))
    }
    if !condition() { Issue.record("the condition never held", sourceLocation: sourceLocation) }
}

/// Lets the other tasks run for `duration` (Kotlin test's `settle`): time for a premature change
/// to land before the test looks.
func settle(_ duration: Duration = .milliseconds(300)) async {
    try? await Task.sleep(for: duration)
}

struct FakeFailure: Error, LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// An in-memory library; a removed book is hidden from every read until it is saved again. With
/// `saveGate` a save waits for the gate; with `listsSaves` off a save does not reach `getAllBooks`
/// (Kotlin's `GatedLibrary`: the test publishes the list itself). With `quietUntilPut` a new
/// subscriber gets no list until the next `put` (a database still opening); with `endsAtOnce` its
/// stream ends before any list (a database that cannot be read). `failDelete` is thrown by
/// `removeBook` and `deleteBook`, `failTouch` by `touchBook`, before they change anything.
final class FakeBookLibraryRepository: BookLibraryRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var shown: [LibraryBook] = []
    private var hidden: Set<String> = []
    private var subscribers: [UUID: AsyncStream<[LibraryBook]>.Continuation] = [:]
    private var _touched: [String] = []

    let saveGate: Gate?
    let listsSaves: Bool
    let quietUntilPut: Bool
    let endsAtOnce: Bool
    let failDelete: (any Error)?
    let failTouch: (any Error)?

    init(
        saveGate: Gate? = nil, listsSaves: Bool = true, quietUntilPut: Bool = false, endsAtOnce: Bool = false,
        failDelete: (any Error)? = nil, failTouch: (any Error)? = nil
    ) {
        self.saveGate = saveGate
        self.listsSaves = listsSaves
        self.quietUntilPut = quietUntilPut
        self.endsAtOnce = endsAtOnce
        self.failDelete = failDelete
        self.failTouch = failTouch
    }

    /// Books `touchBook` was called for, in order.
    var touched: [String] { lock.withLock { _touched } }

    func put(_ uri: String, title: String = "T", author: String = "A", chapterCount: Int = 10) {
        let snapshot = lock.withLock { () -> [LibraryBook] in
            hidden.remove(uri)
            shown.removeAll { $0.uri == uri }
            shown.append(LibraryBook(
                uri: uri, title: title, author: author, coverPath: nil, lastOpenedAt: 0,
                chapterCount: chapterCount, synopsis: nil))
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
        if endsAtOnce {
            continuation.finish()
            return stream
        }
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { _ = self?.subscribers.removeValue(forKey: id) } }
        lock.withLock {
            subscribers[id] = continuation
            if !quietUntilPut { continuation.yield(shown) }
        }
        return stream
    }

    func saveBook(_ book: Book) async throws {
        await saveGate?.wait()
        if listsSaves { put(book.filePath, title: book.title, author: book.author, chapterCount: book.chapters.count) }
    }

    func touchBook(_ uri: String) async throws {
        if let failTouch { throw failTouch }
        lock.withLock { _touched.append(uri) }
    }

    func removeBook(_ uri: String) async throws {
        if let failDelete { throw failDelete }
        let snapshot = lock.withLock { () -> [LibraryBook] in
            if shown.contains(where: { $0.uri == uri }) { hidden.insert(uri) }
            shown.removeAll { $0.uri == uri }
            return shown
        }
        publish(snapshot)
    }

    func deleteBook(_ uri: String) async throws {
        if let failDelete { throw failDelete }
        let snapshot = lock.withLock { () -> [LibraryBook] in
            hidden.remove(uri)
            shown.removeAll { $0.uri == uri }
            return shown
        }
        publish(snapshot)
    }

    func bookCount() async throws -> Int { lock.withLock { shown.count } }

    func exists(_ uri: String) async throws -> Bool { lock.withLock { shown.contains { $0.uri == uri } } }

    func stored(_ uri: String) async throws -> StoredBook? {
        lock.withLock {
            if shown.contains(where: { $0.uri == uri }) { return StoredBook(uri: uri, contentKey: uri, removed: false) }
            if hidden.contains(uri) { return StoredBook(uri: uri, contentKey: uri, removed: true) }
            return nil
        }
    }
}

/// Keys by content: the SHA-256 of the file, as the real one.
struct FakeBookContentKeys: BookContentKeys {
    func keyOf(_ file: URL) async -> String? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return contentKey(data)
    }
}

func contentKey(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// Book files on disk under `root` (a per-test temp dir): temps in `root/tmp`, owned copies in
/// `root/books/<key>.<ext>`. Records the copies made and the books whose files were deleted.
final class FakeBookFiles: BookFiles, @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var _deleted: [String] = []
    private var _copies = 0

    init(root: URL) { self.root = root }

    var deleted: [String] { lock.withLock { _deleted } }
    /// How many `copyIncoming` calls have started.
    var copies: Int { lock.withLock { _copies } }

    private var tmpDir: URL { root.appendingPathComponent("tmp", isDirectory: true) }
    private var booksDir: URL { root.appendingPathComponent("books", isDirectory: true) }

    func copyIncoming(_ source: URL) async throws -> URL {
        lock.withLock { _copies += 1 }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let temp = newTemp()
        try FileManager.default.copyItem(at: source, to: temp)
        return temp
    }

    func newTemp() -> URL { tmpDir.appendingPathComponent("incoming-\(UUID().uuidString)") }

    func adopt(_ temp: URL, key: String, ext: String) async throws -> URL {
        try FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)
        if let existing = await bookFile(for: key) {
            try? FileManager.default.removeItem(at: temp)
            return existing
        }
        let target = booksDir.appendingPathComponent("\(key).\(ext)")
        try FileManager.default.moveItem(at: temp, to: target)
        return target
    }

    func discard(_ temp: URL) async { try? FileManager.default.removeItem(at: temp) }

    func bookFile(for key: String) async -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: booksDir.path)) ?? []
        return names.sorted().first { $0.hasPrefix("\(key).") }.map { booksDir.appendingPathComponent($0) }
    }

    func deleteFor(_ bookUri: String) async {
        lock.withLock { _deleted.append(bookUri) }
        if let file = await bookFile(for: bookUri) { try? FileManager.default.removeItem(at: file) }
    }

    func sweepOrphans(_ libraryUris: [String]) async {}
}

/// The per-book reading data in memory. The lock is recursive: an appearance transform may read
/// `appearance` back.
final class FakeReadingPreferences: ReadingPreferences, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var finishCalls = 0
    private var positions: [String: ReadingPosition] = [:]
    private var progress: [String: Float] = [:]
    private var excerpts: [String: String] = [:]
    private var finished: Set<String> = []

    func saveReadingPosition(_ bookUri: String, _ position: ReadingPosition) { lock.withLock { positions[bookUri] = position } }
    func getReadingPosition(_ bookUri: String) -> ReadingPosition { lock.withLock { positions[bookUri] ?? .START } }
    func saveProgress(_ bookUri: String, _ progress: Float) { lock.withLock { self.progress[bookUri] = progress } }
    func getProgress(_ bookUri: String) -> Float? { lock.withLock { progress[bookUri] } }
    func saveExcerpt(_ bookUri: String, _ excerpt: String) { lock.withLock { excerpts[bookUri] = excerpt } }
    func getExcerpt(_ bookUri: String) -> String? { lock.withLock { excerpts[bookUri] } }
    func markFinished(_ bookUri: String) {
        lock.withLock {
            finishCalls += 1
            finished.insert(bookUri)
        }
    }
    /// How many times `markFinished` was called.
    var markFinishedCalls: Int { lock.withLock { finishCalls } }
    func isFinished(_ bookUri: String) -> Bool { lock.withLock { finished.contains(bookUri) } }

    func forgetBook(_ bookUri: String) {
        lock.withLock {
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

    private var translatorProvider: TranslationProvider?

    func getTranslatorProvider() -> TranslationProvider? { lock.withLock { translatorProvider } }
    func setTranslatorProvider(_ provider: TranslationProvider) { lock.withLock { translatorProvider = provider } }
    func clearTranslatorProvider() { lock.withLock { translatorProvider = nil } }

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

    /// How many times `updateAppearance` was called.
    var updateAppearanceCalls: Int { lock.withLock { appearanceUpdatesAsked } }
    private var appearanceUpdatesAsked = 0

    func updateAppearance(_ transform: @Sendable (ReadingAppearance) -> ReadingAppearance) {
        lock.withLock {
            appearanceUpdatesAsked += 1
            let next = transform(_appearance).sanitized()
            if next == _appearance { return }
            _appearance = next
            for continuation in subscribers.values { continuation.yield(next) }
        }
    }
}

/// The entitlement as a value with its subscribers: `setPremium` reaches every `premiumUpdates`.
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

/// Records every non-fatal, in order.
final class FakeCrashReporter: CrashReporter, @unchecked Sendable {
    struct Call {
        let error: any Error
        let message: String?
    }

    private let lock = NSLock()
    private var recorded: [Call] = []

    var calls: [Call] { lock.withLock { recorded } }

    func recordNonFatal(_ error: any Error, message: String?) {
        lock.withLock { recorded.append(Call(error: error, message: message)) }
    }
}

/// Parses every `.epub` into a two-chapter book titled "T" (keyed by the source's key), or throws
/// `failure`. With `gate`, a parse waits until the gate opens or its task is cancelled (which opens
/// it for every later parse too), then checks for cancellation, as a real parser does -- unless
/// `checksCancellation` is off (a parse that fails on its own as it is cancelled).
struct FakeBookParser: BookParser {
    var failure: FakeFailure?
    var gate: Gate?
    var checksCancellation = true

    var supportedExtensions: [String] { ["epub"] }
    var priority: Int { 0 }

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        if let gate {
            await withTaskCancellationHandler { await gate.wait() } onCancel: { gate.open() }
            if checksCancellation { try Task.checkCancellation() }
        }
        if let failure { throw failure }
        return Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "C0", paragraphs: ["p"]), Chapter(index: 1, title: "C1", paragraphs: ["p"])],
            filePath: source.key)
    }
}
