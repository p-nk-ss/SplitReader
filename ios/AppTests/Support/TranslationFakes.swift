import CryptoKit
import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import MirrolitData
import Synchronization
import Testing
import UIKit
@testable import Mirrolit

/// Events in the order they happened, from any thread.
final class EventLog: Sendable {
    private let entries = Mutex<[String]>([])

    func add(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }
}

/// The library played by a dictionary: a load gives a handle for the pack folder named in the
/// config (`en-de`), a translate answers `[en-de]<text>`. Counts every call and keeps every text.
final class EchoBridge: NativeBridge {
    private struct State {
        var next: Int64 = 1
        var keys: [Int64: String] = [:]
        var loads = 0
        var translates = 0
        var unloads = 0
        var texts: [String] = []
    }

    private let state = Mutex(State())

    var loads: Int { state.withLock { $0.loads } }
    var translates: Int { state.withLock { $0.translates } }
    var unloads: Int { state.withLock { $0.unloads } }
    /// Every text asked to translate, in order.
    var texts: [String] { state.withLock { $0.texts } }

    func load(configYaml: String) -> Int64 {
        let key = configYaml.firstMatch(of: /\/([a-z]{2}-[a-z]{2})\//).map { String($0.output.1) } ?? "?"
        return state.withLock { s in
            s.loads += 1
            let handle = s.next
            s.next += 1
            s.keys[handle] = key
            return handle
        }
    }

    func translate(handle: Int64, text: String) -> String? {
        state.withLock { s in
            s.translates += 1
            s.texts.append(text)
            return s.keys[handle].map { "[\($0)]\(text)" }
        }
    }

    func unload(handle: Int64) {
        state.withLock { s in
            s.unloads += 1
            s.keys[handle] = nil
        }
    }

    func lastError() -> String { "" }
}

/// Says every text is English; counts the questions.
final class CountingDetector: LanguageDetector {
    private let count = Mutex(0)
    var calls: Int { count.withLock { $0 } }

    func identify(_ text: String) async -> String? {
        count.withLock { $0 += 1 }
        return "en"
    }

    func identifyConfident(_ text: String) async -> String? {
        count.withLock { $0 += 1 }
        return "en"
    }
}

/// Runs the body at once, logging "begin <name>" before and "end <name>" (or "threw <name>") after.
struct RecordingBackgroundWork: BackgroundWork {
    let log: EventLog

    func run<T: Sendable>(_ name: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        log.add("begin \(name)")
        do {
            let value = try await body()
            log.add("end \(name)")
            return value
        } catch {
            log.add("threw \(name)")
            throw error
        }
    }
}

/// Logs "fetch <file name>" for every fetch and "chunk <file name>" after each chunk handed over,
/// then asks the wrapped fetcher. `beforeModel`: a model fetch waits there before it starts;
/// `afterModelChunk`: a model fetch waits there after each chunk (both end early on cancellation).
struct RecordingFetcher: PackFetcher {
    let wrapped: any PackFetcher
    let log: EventLog
    var beforeModel: AsyncGate?
    var afterModelChunk: AsyncGate?

    func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
               onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        let name = url.lastPathComponent
        let isModel = name.hasPrefix("model.")
        log.add("fetch \(name)")
        if isModel, let beforeModel { await beforeModel.wait() }
        let after = isModel ? afterModelChunk : nil
        let log = log
        return try await wrapped.fetch(url, offset: offset, onStart: onStart) { chunk in
            try await onChunk(chunk)
            log.add("chunk \(name)")
            if let after { await after.wait() }
        }
    }
}

/// A gate: `wait()` suspends until `open()` (or until the waiting task is cancelled).
final class AsyncGate: Sendable {
    private struct State {
        var isOpen = false
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Mutex(State())

    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let goOn = state.withLock { state -> Bool in
                    if state.isOpen || Task.isCancelled { return true }
                    state.waiting[id] = continuation
                    return false
                }
                if goOn { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.waiting.removeValue(forKey: id) }?.resume()
        }
    }

    func open() {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isOpen = true
            let waiting = Array(state.waiting.values)
            state.waiting = [:]
            return waiting
        }
        waiting.forEach { $0.resume() }
    }
}

/// Plays `UIApplication`'s background tasks: grants ids 1, 2, …, keeps each expiration handler so
/// the test can fire it, records every end, and logs "begin <name>" to `log`.
@MainActor
final class FakeHost: BackgroundTaskHost {
    var granted = true
    var begun: [(name: String?, id: UIBackgroundTaskIdentifier)] = []
    var ended: [UIBackgroundTaskIdentifier] = []
    var expirations: [@MainActor @Sendable () -> Void] = []
    nonisolated let log: EventLog

    init(log: EventLog = EventLog()) {
        self.log = log
    }

    func beginBackgroundTask(
        withName taskName: String?, expirationHandler handler: (@MainActor @Sendable () -> Void)?
    ) -> UIBackgroundTaskIdentifier {
        guard granted else { return .invalid }
        let id = UIBackgroundTaskIdentifier(rawValue: begun.count + 1)
        begun.append((taskName, id))
        log.add("begin \(taskName ?? "")")
        if let handler { expirations.append(handler) }
        return id
    }

    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {
        ended.append(identifier)
    }
}

/// A local pack folder (the `-debugPacks` layout: `<root>/packs/ende/…`, `deen/`, `enfr/`) and a
/// manifest naming en→de, de→en, en→fr and en→it under bucket-like paths. en→it has no folder: its
/// download fails as without network.
enum TestPacks {
    static let model = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    static let enDe = ModelPair(source: .english, target: .german)!
    static let deEn = ModelPair(source: .german, target: .english)!
    static let enFr = ModelPair(source: .english, target: .french)!

    /// 200 KB that gzip cannot shrink (a xorshift stream): served in several 64 KB chunks, so a cut
    /// download leaves a `.part` that a resume continues.
    static let largeModel: Data = {
        var x: UInt64 = 0x9E37_79B9_7F4A_7C15
        return Data((0..<200_000).map { _ -> UInt8 in
            x ^= x << 13
            x ^= x >> 7
            x ^= x << 17
            return UInt8(truncatingIfNeeded: x)
        })
    }()

    static func write(in root: URL, model: Data = TestPacks.model) throws -> (folder: URL, manifest: BergamotManifest) {
        let folder = root.appendingPathComponent("packs", isDirectory: true)
        for pair in ["ende", "deen", "enfr"] {
            let dir = folder.appendingPathComponent(pair, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try model.write(to: dir.appendingPathComponent("model.bin"))
            try Data("vocab".utf8).write(to: dir.appendingPathComponent("vocab.spm"))
            try Data("lex".utf8).write(to: dir.appendingPathComponent("lex.s2t.bin"))
        }
        let sha = SHA256.hash(data: model).map { String(format: "%02x", $0) }.joined()
        func pack(_ source: String, _ target: String) -> String {
            let dir = "models/\(source)-\(target)/run_x/exported"
            return """
            {"source":"\(source)","target":"\(target)","architecture":"base-memory",
             "model":{"path":"\(dir)/model.\(source)\(target).intgemm.alphas.bin.gz","size":\(model.count),"sha256":"\(sha)"},
             "vocab":{"path":"\(dir)/vocab.\(source)\(target).spm.gz"},
             "shortlist":{"path":"\(dir)/lex.50.50.\(source)\(target).s2t.bin.gz"}}
            """
        }
        let packs = [pack("en", "de"), pack("de", "en"), pack("en", "fr"), pack("en", "it")].joined(separator: ",")
        let json = #"{"version":1,"baseUrl":"https://packs.test/bucket","packs":["# + packs + "]}"
        return (folder, try BergamotManifest.parse(Data(json.utf8)))
    }
}

/// A fresh temp folder, removed afterwards.
func withTempRoot<T>(
    isolation: isolated (any Actor)? = #isolation, _ body: (URL) async throws -> T
) async throws -> T {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    return try await body(root)
}

/// A clock that moves only when the test says (`advance`): a sleeper wakes once its deadline is
/// reached. No real time passes.
final class TestClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        var offset: Swift.Duration
        func advanced(by duration: Swift.Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Swift.Duration { other.offset - offset }
        static func < (a: Instant, b: Instant) -> Bool { a.offset < b.offset }
    }

    private struct State {
        var now = Instant(offset: .zero)
        var sleepers: [UUID: (deadline: Instant, continuation: CheckedContinuation<Void, any Error>)] = [:]
    }

    private let state = Mutex(State())

    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Swift.Duration { .zero }
    var sleeperCount: Int { state.withLock { $0.sleepers.count } }

    func sleep(until deadline: Instant, tolerance: Swift.Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let wakeNow = state.withLock { state -> Bool in
                    if deadline <= state.now || Task.isCancelled { return true }
                    state.sleepers[id] = (deadline, continuation)
                    return false
                }
                if wakeNow { continuation.resume() }
            }
            try Task.checkCancellation()
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Swift.Duration) {
        let due = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.now = state.now.advanced(by: duration)
            let now = state.now
            let due = state.sleepers.filter { $0.value.deadline <= now }
            for id in due.keys { state.sleepers[id] = nil }
            return due.values.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }
}

/// Answers with the code of the language most of a text is marked with ("eng_", "ger_", "fin_",
/// …), as a detector does for a mixed stretch (Kotlin's `MarkerDetector`). An unmarked text is
/// `fallback` for `identify` and nil for `identifyConfident`; `always` answers every text;
/// `book` answers every `identify` (the book-wide vote, Kotlin's `ByPrefix`).
struct MarkerDetector: LanguageDetector {
    static let markers = [
        "spa_": "es", "jpn_": "ja", "eng_": "en", "ger_": "de", "lat_": "la", "fin_": "fi", "ita_": "it",
    ]
    var fallback: String? = "en"
    var always: String?
    var book: String?

    func identify(_ text: String) async -> String? { always ?? book ?? marked(text) ?? fallback }
    func identifyConfident(_ text: String) async -> String? { always ?? marked(text) }

    private func marked(_ text: String) -> String? {
        let counts = Self.markers.map { marker, code in (code, text.components(separatedBy: marker).count - 1) }
        guard let best = counts.max(by: { $0.1 < $1.1 }), best.1 > 0 else { return nil }
        return best.0
    }
}

/// A `MarkerDetector` whose `identify` waits at `gate` (after saying it `arrived`): a book's
/// detection the test holds.
final class GatedDetector: LanguageDetector {
    let gate = AsyncGate()
    private let reached = Mutex(false)
    var arrived: Bool { reached.withLock { $0 } }

    func identify(_ text: String) async -> String? {
        reached.withLock { $0 = true }
        await gate.wait()
        return await MarkerDetector().identify(text)
    }

    func identifyConfident(_ text: String) async -> String? { await MarkerDetector().identifyConfident(text) }
}

/// A `MarkerDetector` whose `identify` waits at `hold` once the test sets one (after saying it
/// `arrived`); before that it answers at once: a later detection (a reopened translation's) the
/// test holds while the first one ran freely.
final class HeldDetector: LanguageDetector {
    private struct State {
        var hold: AsyncGate?
        var arrived = false
    }

    private let state = Mutex(State())
    /// The language every book sample is identified as (`MarkerDetector.book`), nil for the markers.
    private let book: String?

    init(book: String? = nil) {
        self.book = book
    }

    var hold: AsyncGate? {
        get { state.withLock { $0.hold } }
        set { state.withLock { $0.hold = newValue } }
    }

    var arrived: Bool { state.withLock { $0.arrived } }

    func identify(_ text: String) async -> String? {
        let hold = state.withLock { state -> AsyncGate? in
            if state.hold != nil { state.arrived = true }
            return state.hold
        }
        await hold?.wait()
        return await MarkerDetector(book: book).identify(text)
    }

    func identifyConfident(_ text: String) async -> String? { await MarkerDetector().identifyConfident(text) }
}

/// The local pack folder's fetcher with switches: `offline` fails every fetch as the network does;
/// `hold` makes a model fetch wait after each chunk. Logs "fetch <file> @<offset>" and "chunk <file>".
final class ControlledFetcher: PackFetcher, Sendable {
    private struct State {
        var offline = false
        var hold: AsyncGate?
        var holdBefore: AsyncGate?
    }

    private let wrapped: DebugPackFetcher
    private let state = Mutex(State())
    let log: EventLog

    init(folder: URL, log: EventLog) {
        wrapped = DebugPackFetcher(folder: folder)
        self.log = log
    }

    var offline: Bool {
        get { state.withLock { $0.offline } }
        set { state.withLock { $0.offline = newValue } }
    }

    var hold: AsyncGate? {
        get { state.withLock { $0.hold } }
        set { state.withLock { $0.hold = newValue } }
    }

    /// Every fetch waits here before it starts (nothing is received, no progress).
    var holdBefore: AsyncGate? {
        get { state.withLock { $0.holdBefore } }
        set { state.withLock { $0.holdBefore = newValue } }
    }

    func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
               onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        let name = url.lastPathComponent
        log.add("fetch \(name) @\(offset)")
        if let holdBefore { await holdBefore.wait() }
        if offline { throw URLError(.notConnectedToInternet) }
        let hold = name.hasPrefix("model.") ? self.hold : nil
        let log = log
        return try await wrapped.fetch(url, offset: offset, onStart: onStart) { chunk in
            try await onChunk(chunk)
            log.add("chunk \(name)")
            if let hold { await hold.wait() }
        }
    }
}

/// The app's real translation composition over a temp folder (packs en→de, de→en, en→fr served
/// locally; en→it in the manifest without packs), an echo library, and the reader models made on
/// it, closed at the end. No network.
@MainActor
final class TranslationRig {
    let composition: TranslationComposition
    let preferences: FakeReadingPreferences
    let live: LiveAppearance
    let bridge: EchoBridge
    let log: EventLog
    let fetcher: ControlledFetcher
    let host: FakeHost?
    let database: AppDatabase
    let transport = RecordingTransport()
    let system = FakeSystemBackend()
    /// The app's activity of the models made without one of their own (`model`, `opened`). A model
    /// asks it whether the app is in the background when a download is cut; `toBackground` and
    /// `toForeground` move it and tell the model, as the reader's view model does.
    let activity = FakeAppActivity()
    private var models: [ReaderTranslationModel] = []

    init(root: URL, detector: any LanguageDetector, preferences: FakeReadingPreferences, appBackground: Bool) throws {
        let (folder, manifest) = try TestPacks.write(in: root, model: TestPacks.largeModel)
        let paths = AppPaths(
            filesDir: root.appendingPathComponent("files", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true))
        try FileManager.default.createDirectory(at: paths.filesDir, withIntermediateDirectories: true)
        let log = EventLog()
        let host = appBackground ? FakeHost(log: log) : nil
        let background: any BackgroundWork = host.map { host in ApplicationBackgroundWork(host: { host }) }
            ?? RecordingBackgroundWork(log: log)
        let bridge = EchoBridge()
        let fetcher = ControlledFetcher(folder: folder, log: log)
        database = try AppDatabase(path: paths.databaseFile)
        composition = TranslationComposition(
            paths: paths, database: database, preferences: preferences,
            stores: { _ in InMemoryKeyValueStore() }, crashReporter: FakeCrashReporter(),
            manifest: manifest, prefixDirectory: try TranslationAssets.bundled().prefixDirectory,
            fetcher: fetcher, background: background, transport: transport,
            keyItems: FakeKeychainItems(), systemBackend: system, bridge: bridge, detector: detector,
            notifications: NotificationCenter())
        self.preferences = preferences
        live = LiveAppearance(preferences: preferences)
        self.bridge = bridge
        self.log = log
        self.fetcher = fetcher
        self.host = host
    }

    /// A reader's model for the book `uri`, closed with the rig; `settings` in place of the
    /// composition's; `activity` (a reader's view model passes its own) in place of the rig's.
    func model(
        _ uri: String = "book", clock: any Clock<Duration> = ContinuousClock(), settings: (any TranslatorSettings)? = nil,
        activity: (any AppActivity)? = nil
    ) -> ReaderTranslationModel {
        let model = ReaderTranslationModel(
            uri: uri, composition: composition, preferences: preferences, appearance: live,
            appActivity: activity ?? self.activity, clock: clock, settings: settings)
        models.append(model)
        return model
    }

    /// The app enters the background (the rig's `activity`), and `model` is told, as the reader's
    /// view model tells it.
    func toBackground(_ model: ReaderTranslationModel) {
        activity.send(.resignedActive, .enteredBackground)
        model.backgrounded()
    }

    /// The app becomes active again (the rig's `activity`), and `model` is told.
    func toForeground(_ model: ReaderTranslationModel) {
        activity.send(.becameActive)
        model.foregrounded()
    }

    /// A model with `book` loaded at its start.
    func opened(
        _ book: Book, uri: String = "book", clock: any Clock<Duration> = ContinuousClock(),
        settings: (any TranslatorSettings)? = nil
    ) async -> ReaderTranslationModel {
        let model = model(uri, clock: clock, settings: settings)
        await model.bookLoaded(book, at: .START)
        return model
    }

    /// How many pieces of background work began for `name` ("Offline HQ en→de").
    func begins(_ name: String) -> Int { log.all.count { $0 == "begin \(name)" } }

    /// The fetches of model files, with their offsets ("fetch model.… @0").
    var modelFetches: [String] { log.all.filter { $0.hasPrefix("fetch model.") } }

    func closeAll() {
        models.forEach { $0.close() }
    }
}

/// Runs `body` with a fresh `TranslationRig`; its models are closed afterwards.
@MainActor
func withTranslationRig(
    detector: any LanguageDetector = MarkerDetector(), preferences: FakeReadingPreferences = FakeReadingPreferences(),
    appBackground: Bool = false, _ body: (TranslationRig) async throws -> Void
) async throws {
    try await withTempRoot { root in
        weak var released: TranslationComposition?
        weak var database: AppDatabase?
        do {
            let rig = try TranslationRig(root: root, detector: detector, preferences: preferences, appBackground: appBackground)
            released = rig.composition
            database = rig.database
            defer { rig.closeAll() }
            try await body(rig)
        }
        // The closed models' engines, downloads and the database let go before the folder goes
        // (SQLite complains about a file deleted under an open connection).
        _ = await pollUntil(within: .seconds(3), every: .milliseconds(10)) { released == nil && database == nil }
        #expect(released == nil, "the translation composition outlived its test: a reader model holds on")
        #expect(database == nil, "the translation database outlived its test: an engine holds on")
    }
}

/// Test books for the translation model.
enum TranslationBooks {
    /// Chapter c has `sizes[c]` paragraphs named "c<c>p<i>" (too short to be told apart by language).
    static func numbered(_ sizes: Int...) -> Book {
        Book(
            title: "T", author: "A",
            chapters: sizes.enumerated().map { c, n in
                Chapter(index: c, title: "C\(c)", paragraphs: (0..<n).map { "c\(c)p\($0)" })
            },
            filePath: "book")
    }

    /// Kotlin `SourceLanguageTest`'s paragraph: a marker, a number and words (long enough to detect).
    static func paragraph(_ marker: String, _ n: Int) -> String {
        "\(marker) paragraph number \(n) " + String(repeating: "words ", count: 18)
    }

    /// A title page, then chapters made of (marker, count) runs.
    static func marked(_ chapters: [[(String, Int)]]) -> Book {
        Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "Title", paragraphs: ["T", "A"])]
                + chapters.enumerated().map { i, runs in
                    Chapter(index: i + 1, title: "C\(i + 1)", paragraphs: runs.flatMap { m, k in (0..<k).map { paragraph(m, $0) } })
                },
            filePath: "book")
    }
}

/// The Keychain played by a dictionary keyed by (service, account). `refusesWrites`: every write
/// fails (the key store then keeps the key in its own memory only). Logs every read and every
/// delete of a whole service to `log` ("read <account>", "deleteAll <service>").
final class FakeKeychainItems: KeychainItems {
    private let items = Mutex<[String: Data]>([:])
    private let refusesWrites: Bool
    /// When true, `deleteAll` throws (and removes nothing).
    let refusesDeleteAll = Mutex(false)
    let log: EventLog

    init(refusesWrites: Bool = false, log: EventLog = EventLog()) {
        self.refusesWrites = refusesWrites
        self.log = log
    }

    /// The value stored for (service, account).
    func value(service: String, account: String) -> Data? { items.withLock { $0[service + "/" + account] } }

    func read(service: String, account: String) throws -> Data? {
        log.add("read \(account)")
        return value(service: service, account: account)
    }

    func write(service: String, account: String, _ value: Data) throws {
        if refusesWrites { throw KeychainError(status: -25308) }
        items.withLock { $0[service + "/" + account] = value }
    }

    func delete(service: String, account: String) throws {
        _ = items.withLock { $0.removeValue(forKey: service + "/" + account) }
    }

    func deleteAll(service: String) throws {
        log.add("deleteAll \(service)")
        if refusesDeleteAll.withLock({ $0 }) { throw KeychainError(status: -25308) }
        items.withLock { items in items = items.filter { !$0.key.hasPrefix(service + "/") } }
    }
}

/// The online engines' transport: records every request and answers through the debug transport
/// (each engine's own format, `[<PROVIDER>] <text>`, a 401 for the key `bad`). No network.
final class RecordingTransport: HTTPTransport {
    private let requests = Mutex<[URLRequest]>([])
    private let holds = Mutex<[String: AsyncGate]>([:])
    private let deeplFailures = Mutex<(all: Bool, texts: Set<String>)>((false, []))

    var sent: [URLRequest] { requests.withLock { $0 } }

    /// DeepL requests fail as without network (after they are recorded): every one (`all`), or those
    /// whose text is in `texts`. `failDeepL()` lets them through again.
    func failDeepL(all: Bool = false, texts: Set<String> = []) {
        deeplFailures.withLock { $0 = (all, texts) }
    }

    /// Every request to `host` waits at `gate` after it was recorded, before it is answered; nil
    /// lets them through again.
    func hold(_ host: String, at gate: AsyncGate?) {
        holds.withLock { $0[host] = gate }
    }

    func send(_ request: URLRequest) async throws -> Data {
        requests.withLock { $0.append(request) }
        if let host = request.url?.host(), let gate = holds.withLock({ $0[host] }) { await gate.wait() }
        try Task.checkCancellation()
        if request.url?.host()?.hasSuffix("deepl.com") == true {
            let failures = deeplFailures.withLock { $0 }
            if failures.all || failures.texts.contains(Self.deeplText(request) ?? "") { throw URLError(.notConnectedToInternet) }
        }
        return try await DebugTranslationTransport().send(request)
    }

    private static func deeplText(_ request: URLRequest) -> String? {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        for field in body.split(separator: "&") {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2, parts[0] == "text" { return parts[1].removingPercentEncoding }
        }
        return nil
    }

    /// The texts sent to DeepL (its form's `text` field) with the key each went with, in order.
    var deeplRequests: [(text: String, key: String)] {
        sent.compactMap { request in
            guard request.url?.host()?.hasSuffix("deepl.com") == true else { return nil }
            let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            for field in body.split(separator: "&") {
                let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, parts[0] == "text" else { continue }
                return (parts[1].removingPercentEncoding ?? "", String(header.dropFirst("DeepL-Auth-Key ".count)))
            }
            return nil
        }
    }

    /// How many requests were sent to `host`.
    func count(_ host: String) -> Int { sent.count { $0.url?.host() == host } }
}

/// Apple's translation played by the debug backend over a private downloads object (English,
/// German and Russian; a pair of them "supported" until `downloads` has both its languages); logs
/// "languages" to `log` on every list read and counts every status asked. `unsupported`: every
/// status answers `.unsupported` while the languages stay listed (a device that lists a pair it
/// cannot translate).
final class FakeSystemBackend: SystemTranslationBackend {
    let log: EventLog
    let downloads = DebugSystemDownloads()
    private let state = Mutex((unsupported: false, silent: false, statuses: [String]()))
    private let held = Mutex<AsyncGate?>(nil)
    private let answered = Mutex(0)

    init(log: EventLog = EventLog()) {
        self.log = log
    }

    /// When set, every `status` waits here after it was counted.
    var statusHold: AsyncGate? {
        get { held.withLock { $0 } }
        set { held.withLock { $0 = newValue } }
    }

    var unsupported: Bool {
        get { state.withLock { $0.unsupported } }
        set { state.withLock { $0.unsupported = newValue } }
    }

    /// Every `status` ends without an answer, as past the backend's own limit.
    var silent: Bool {
        get { state.withLock { $0.silent } }
        set { state.withLock { $0.silent = newValue } }
    }

    /// How many `status` calls have returned their answer (any pair).
    var statusAnswers: Int { answered.withLock { $0 } }

    /// How many times `status` was asked for `source` → `target`.
    func statusCalls(_ source: Language, _ target: Language) -> Int {
        let pair = "\(source.code)>\(target.code)"
        return state.withLock { $0.statuses.count { $0 == pair } }
    }

    func supportedLanguages() async -> Set<Language> {
        log.add("languages")
        return DebugSystemBackend.languages
    }

    func status(_ source: Language, _ target: Language) async -> SystemPairStatus {
        let (unsupported, silent) = state.withLock { state in
            state.statuses.append("\(source.code)>\(target.code)")
            return (state.unsupported, state.silent)
        }
        if let hold = statusHold { await hold.wait() }
        defer { answered.withLock { $0 += 1 } }
        if silent { return .noAnswer }
        if unsupported { return .unsupported }
        return await DebugSystemBackend(downloads: downloads).status(source, target)
    }

    func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        if unsupported { throw SystemTranslationUnavailableError() }
        return try await DebugSystemBackend(downloads: downloads).translate(text, source, target)
    }
}

/// The real settings with their writes held: `saveKey`, `clear` and `select` wait at `gate` (when
/// set) before they reach the settings (Kotlin `FakeTranslatorSettings.writeDelay`). `arrivals`
/// counts the writes that have reached the gate (whether or not one is set).
final class HeldSettings: TranslatorSettings {
    let inner: any TranslatorSettings
    private let held = Mutex<AsyncGate?>(nil)
    private let arrived = Mutex(0)

    var arrivals: Int { arrived.withLock { $0 } }

    private func arrive() async {
        arrived.withLock { $0 += 1 }
        await gate?.wait()
    }

    init(_ inner: any TranslatorSettings) {
        self.inner = inner
    }

    var gate: AsyncGate? {
        get { held.withLock { $0 } }
        set { held.withLock { $0 = newValue } }
    }

    /// When set before a subscription, its values are passed on only once the gate opens (settings
    /// slow to be read).
    var updatesGate: AsyncGate? {
        get { heldUpdates.withLock { $0 } }
        set { heldUpdates.withLock { $0 = newValue } }
    }
    private let heldUpdates = Mutex<AsyncGate?>(nil)

    var config: TranslatorConfigState { inner.config }

    func configUpdates() -> AsyncStream<TranslatorConfigState> {
        guard let gate = updatesGate else { return inner.configUpdates() }
        let inner = inner.configUpdates()
        return AsyncStream { continuation in
            let forward = Task {
                await gate.wait()
                for await value in inner { continuation.yield(value) }
                continuation.finish()
            }
            continuation.onTermination = { _ in forward.cancel() }
        }
    }

    func select(_ p: TranslationProvider) async {
        await arrive()
        await inner.select(p)
    }

    func saveKey(_ p: TranslationProvider, key: String?, secondary: String?) async {
        await arrive()
        await inner.saveKey(p, key: key, secondary: secondary)
    }

    func clear(_ p: TranslationProvider) async {
        await arrive()
        await inner.clear(p)
    }

    func resetUsage(_ p: TranslationProvider) async { await inner.resetUsage(p) }
    func refresh() async { await inner.refresh() }
}
