import Foundation
import Testing
@testable import MirrolitCore

// Fakes for the translation repository and the translate flow (the Kotlin tests' private fakes).
// State is behind a lock: the repository and the use case call them from their own tasks.

/// An engine that translates by prefixing (`"<prefix>:<text>"`) and records every text it was sent
/// (`TranslationRepositoryImplTest.kt`'s `FakeProvider`). `failures` are thrown, one per call, before
/// it translates; `prepareError` ends its `prepare`.
final class FakeProviderApi: TranslationProviderApi, @unchecked Sendable {
    let id: TranslationProvider
    private let prefix: String
    private let lock = NSLock()
    private var _configured = true
    private var _unsupported: Set<Language> = []
    private var _ready = true
    private var _failures: [any Error] = []
    private var _prepareError: (any Error)?
    private var _calls: [String] = []

    init(_ id: TranslationProvider, prefix: String? = nil) {
        self.id = id
        self.prefix = prefix ?? id.rawValue.lowercased()
    }

    var configured: Bool {
        get { lock.withLock { _configured } }
        set { lock.withLock { _configured = newValue } }
    }

    /// Languages it cannot translate from or into.
    var unsupported: Set<Language> {
        get { lock.withLock { _unsupported } }
        set { lock.withLock { _unsupported = newValue } }
    }

    var ready: Bool {
        get { lock.withLock { _ready } }
        set { lock.withLock { _ready = newValue } }
    }

    var failures: [any Error] {
        get { lock.withLock { _failures } }
        set { lock.withLock { _failures = newValue } }
    }

    var prepareError: (any Error)? {
        get { lock.withLock { _prepareError } }
        set { lock.withLock { _prepareError = newValue } }
    }

    /// Every text `translate` was called with, failed calls included.
    var calls: [String] { lock.withLock { _calls } }

    func isConfigured() -> Bool { configured }

    func supports(_ source: Language, _ target: Language) -> Bool {
        let unsupported = unsupported
        return !unsupported.contains(source) && !unsupported.contains(target)
    }

    func isReady(_ source: Language, _ target: Language) async -> Bool { ready }

    func prepare(_ source: Language, _ target: Language) -> AsyncThrowingStream<Float, any Error> {
        let failure = prepareError
        return AsyncThrowingStream { $0.yield(0.5); $0.finish(throwing: failure) }
    }

    func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        let failure = lock.withLock { () -> (any Error)? in
            _calls.append(text)
            return _failures.isEmpty ? nil : _failures.removeFirst()
        }
        if let failure { throw failure }
        return "\(prefix):\(text)"
    }
}

/// The cache's rows in memory (`FakeTranslationDao`).
final class FakeTranslationCache: TranslationCache, @unchecked Sendable {
    struct Row: Equatable {
        let original: String
        let translated: String
        let target: String
    }

    private let lock = NSLock()
    private var _rows: [String: Row] = [:]

    var rows: [String: Row] { lock.withLock { _rows } }

    func cached(_ id: String) async -> (original: String, translated: String)? {
        lock.withLock { _rows[id].map { ($0.original, $0.translated) } }
    }

    func insert(id: String, original: String, translated: String, target: String) async {
        lock.withLock { _rows[id] = Row(original: original, translated: translated, target: target) }
    }

    func count() -> AsyncStream<Int> {
        let n = rows.count
        return AsyncStream { $0.yield(n); $0.finish() }
    }

    func clearAll() async { lock.withLock { _rows = [:] } }
}

/// The characters recorded per provider.
final class FakeUsageRecorder: TranslationUsageRecorder, @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [TranslationProvider: Int] = [:]

    func record(_ p: TranslationProvider, characters: Int) {
        guard characters > 0 else { return }
        lock.withLock { counts[p, default: 0] += characters }
    }

    func characters(_ p: TranslationProvider) -> Int { lock.withLock { counts[p] ?? 0 } }
}

/// English knows "Mr" and "Mrs"; other languages have no list.
struct EnglishTitles: AbbreviationSource {
    func forLanguage(_ language: Language) -> Abbreviations {
        language == .english ? Abbreviations.parse("Mr\nMrs") : .none
    }
}

/// A detector that never knows: every paragraph is the book's (Kotlin: `ParagraphLanguage.NONE`).
struct NoDetector: LanguageDetector {
    func identify(_ text: String) async -> String? { nil }
    func identifyConfident(_ text: String) async -> String? { nil }
}

/// Each paragraph starts with its language code: "de: …" (`TranslateMixedParagraphsTest.ByPrefix`).
struct ByPrefixDetector: LanguageDetector {
    func identify(_ text: String) async -> String? { nil }
    func identifyConfident(_ text: String) async -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let code = String(text[..<colon])
        return (2...7).contains(code.utf16Length) ? code : nil
    }
}

/// A scripted repository for the translate flow (`TranslateTextUseCaseTest.FakeTranslationRepository`
/// and `TranslateMixedParagraphsTest.Repo` in one). Translates by `"t:<text>"`; throws `error(text)`
/// for every call of a text in `failOn` and for the first N calls of a text in `transientFailures`.
/// Ignores cancellation: `onTranslate` runs inside each call (after it is recorded), and with
/// `prepareNeverEnds` the prepare stream yields its progress and never finishes. `prepareErrorOnCall`
/// ends the prepare calls it names (1-based) with their error instead of `prepareError`.
final class ScriptedTranslationRepository: TranslationRepository, @unchecked Sendable {
    private let lock = NSLock()
    private let failOn: Set<String>
    private var transientFailures: [String: Int]
    private let error: @Sendable (String) -> any Error
    private let prepareProgress: [Float]
    private let prepareError: (any Error)?
    private let prepareErrorOnCall: [Int: any Error]
    private let resolution: @Sendable (TranslationProvider, Language) -> Resolution
    private let ready: @Sendable (Language) -> Bool
    private let prepareNeverEnds: Bool
    private let onTranslate: @Sendable (String) async -> Void
    private var _calls: [String] = []
    private var _served: [TranslationProvider] = []
    private var _sources: [Language] = []
    private var _prepared: [TranslationProvider] = []
    private var _preparedSources: [Language] = []

    init(
        failOn: Set<String> = [],
        transientFailures: [String: Int] = [:],
        error: @escaping @Sendable (String) -> any Error = { _ in URLError(.notConnectedToInternet) },
        prepareProgress: [Float] = [],
        prepareError: (any Error)? = nil,
        prepareErrorOnCall: [Int: any Error] = [:],
        resolution: @escaping @Sendable (TranslationProvider, Language) -> Resolution = { p, _ in .ready(p) },
        ready: @escaping @Sendable (Language) -> Bool = { _ in true },
        prepareNeverEnds: Bool = false,
        onTranslate: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.failOn = failOn
        self.transientFailures = transientFailures
        self.error = error
        self.prepareProgress = prepareProgress
        self.prepareError = prepareError
        self.prepareErrorOnCall = prepareErrorOnCall
        self.resolution = resolution
        self.ready = ready
        self.prepareNeverEnds = prepareNeverEnds
        self.onTranslate = onTranslate
    }

    /// Every text `translate` was called with, in order.
    var calls: [String] { lock.withLock { _calls } }
    /// The provider of each `translate` call, parallel to `calls`.
    var served: [TranslationProvider] { lock.withLock { _served } }
    /// The source language of each `translate` call, parallel to `calls`.
    var sources: [Language] { lock.withLock { _sources } }
    /// The provider of each `prepare` call.
    var prepared: [TranslationProvider] { lock.withLock { _prepared } }
    /// The source language of each `prepare` call.
    var preparedSources: [Language] { lock.withLock { _preparedSources } }

    func resolve(_ p: TranslationProvider, _ s: Language, _ t: Language) -> Resolution { resolution(p, s) }

    func translate(_ text: String, _ s: Language, _ t: Language, _ p: TranslationProvider) async throws -> String {
        let fails = lock.withLock { () -> Bool in
            _calls.append(text)
            _served.append(p)
            _sources.append(s)
            let remaining = transientFailures[text] ?? 0
            if remaining > 0 {
                transientFailures[text] = remaining - 1
                return true
            }
            return failOn.contains(text)
        }
        await onTranslate(text)
        if fails { throw error(text) }
        return "t:\(text)"
    }

    func prepare(_ s: Language, _ t: Language, _ p: TranslationProvider) -> AsyncThrowingStream<Float, any Error> {
        let call = lock.withLock { () -> Int in
            _prepared.append(p)
            _preparedSources.append(s)
            return _prepared.count
        }
        let progress = prepareProgress
        let failure = prepareErrorOnCall[call] ?? prepareError
        let neverEnds = prepareNeverEnds
        return AsyncThrowingStream { continuation in
            progress.forEach { continuation.yield($0) }
            if !neverEnds { continuation.finish(throwing: failure) }
        }
    }

    func isReady(_ s: Language, _ t: Language, _ p: TranslationProvider) async -> Bool { ready(s) }

    func cachedCount() -> AsyncStream<Int> { AsyncStream { $0.yield(0); $0.finish() } }

    func clearCache() async {}
}

/// The use case's clock: records each backoff and returns at once.
final class RecordingSleep: @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [Duration] = []

    var waits: [Duration] { lock.withLock { _waits } }

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] duration in lock.withLock { _waits.append(duration) } }
    }
}

/// Every state of a segment, until its stream ends.
func collect(_ stream: AsyncStream<TranslationState>) async -> [TranslationState] {
    var states: [TranslationState] = []
    for await state in stream { states.append(state) }
    return states
}

extension TranslationState {
    var isError: Bool {
        if case .error = self { return true }
        return false
    }

    var isDownloadingModel: Bool {
        if case .downloadingModel = self { return true }
        return false
    }

    var isFallbackNotice: Bool {
        if case .fallbackNotice = self { return true }
        return false
    }

    /// `(index, text, note)` of a `.partial`, else nil.
    var partial: (index: Int, text: String, note: ParagraphNote?)? {
        if case .partial(let index, let text, let note) = self { return (index, text, note) }
        return nil
    }

    /// `(message, persistent, short)` of an `.error`, else nil.
    var errorFields: (message: String, persistent: Bool, short: String)? {
        if case .error(let message, let persistent, let short) = self { return (message, persistent, short) }
        return nil
    }
}

// Fakes for the translator settings (`TranslatorSettingsImplTest.kt`'s private fakes).

/// One write order shared by several fakes.
final class WriteLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _entries: [String] = []

    var entries: [String] { lock.withLock { _entries } }

    func append(_ entry: String) { lock.withLock { _entries.append(entry) } }
}

/// Keys in memory; every `setKey` appends `"setKey <NAME>"` to `log`.
final class FakeKeyStore: TranslatorKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [TranslationProvider: String] = [:]
    private let log: WriteLog?

    init(log: WriteLog? = nil) { self.log = log }

    /// Reads or stores a key without logging: a write behind the settings' back.
    subscript(p: TranslationProvider) -> String? {
        get { lock.withLock { keys[p] } }
        set { lock.withLock { keys[p] = newValue } }
    }

    func getKey(_ p: TranslationProvider) -> String? { self[p] }

    func setKey(_ p: TranslationProvider, _ value: String?) {
        log?.append("setKey \(p.rawValue)")
        self[p] = value
    }
}

/// Azure's region in memory, "global" when unset (as `TranslatorEndpoints`); every `setSecondary`
/// appends `"setSecondary <NAME>"` to `log`.
final class FakeEndpointStore: TranslatorEndpointStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TranslationProvider: String] = [:]
    private let log: WriteLog?

    init(log: WriteLog? = nil) { self.log = log }

    subscript(p: TranslationProvider) -> String? {
        get { lock.withLock { values[p] } }
        set { lock.withLock { values[p] = newValue } }
    }

    func getSecondary(_ p: TranslationProvider) -> String { self[p] ?? (p == .azure ? "global" : "") }

    func setSecondary(_ p: TranslationProvider, _ value: String?) {
        log?.append("setSecondary \(p.rawValue)")
        self[p] = value
    }
}

/// This month's characters per provider; every `reset` appends `"reset <NAME>"` to `log`.
final class FakeUsageStats: TranslationUsageStats, @unchecked Sendable {
    private let lock = NSLock()
    private var chars: [TranslationProvider: Int64] = [:]
    private let log: WriteLog?

    init(log: WriteLog? = nil) { self.log = log }

    subscript(p: TranslationProvider) -> Int64? {
        get { lock.withLock { chars[p] } }
        set { lock.withLock { chars[p] = newValue } }
    }

    func usage(_ p: TranslationProvider) -> TranslationUsage {
        TranslationUsage(charactersThisMonth: self[p] ?? 0, monthlyLimit: nil)
    }

    func reset(_ p: TranslationProvider) {
        log?.append("reset \(p.rawValue)")
        self[p] = nil
    }
}

/// Configured iff it needs no key or the key store holds one (`TranslatorSettingsImplTest.FakeProvider`).
struct KeyedProviderApi: TranslationProviderApi {
    let id: TranslationProvider
    let keys: FakeKeyStore

    func isConfigured() -> Bool { !id.requiresApiKey || keys.getKey(id) != nil }

    func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String { text }
}
