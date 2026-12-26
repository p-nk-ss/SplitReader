import Foundation
import MirrolitCore

/// Entries appended in order by fakes that share it (a translator choice, a key write).
public final class WriteLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _entries: [String] = []

    public init() {}

    public var entries: [String] { lock.withLock { _entries } }

    public func append(_ entry: String) { lock.withLock { _entries.append(entry) } }
}

/// The reading data in memory, following `ReadingProgressManager`'s rules (its contract suite in
/// Data's tests runs both): the chosen translator is stored by name, so a name this app does not
/// have reads as no choice; the appearance is sanitized on read (the one given to `init`) and on
/// write, and an update equal to the current value is neither stored nor published. The lock is
/// recursive: an appearance transform may read `appearance` back.
public final class FakeReadingPreferences: ReadingPreferences, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var positions: [String: ReadingPosition] = [:]
    private var progress: [String: Float] = [:]
    private var excerpts: [String: String] = [:]
    private var finished: Set<String> = []
    private var finishCalls = 0
    private var _forgotten: [String] = []
    private var targetLanguage = Language.english
    private var sourceLanguages: [String: Language] = [:]
    private var _translatorName: String?
    private let translatorLog: WriteLog?

    /// `translatorName`: the stored name of the chosen translator (any text). `translatorLog`: every
    /// translator write appends `"select <NAME>"` or `"clear provider"` to it. `appearance`: the
    /// stored appearance, read back sanitized.
    public init(
        translatorName: String? = nil, translatorLog: WriteLog? = nil,
        appearance: ReadingAppearance = .defaults
    ) {
        _translatorName = translatorName
        self.translatorLog = translatorLog
        _appearance = appearance.sanitized()
    }

    /// Every book `forgetBook` was called for, in order.
    public var forgotten: [String] { lock.withLock { _forgotten } }

    public func saveReadingPosition(_ bookUri: String, _ position: ReadingPosition) { lock.withLock { positions[bookUri] = position } }
    public func getReadingPosition(_ bookUri: String) -> ReadingPosition { lock.withLock { positions[bookUri] ?? .START } }
    public func saveProgress(_ bookUri: String, _ progress: Float) { lock.withLock { self.progress[bookUri] = progress } }
    public func getProgress(_ bookUri: String) -> Float? { lock.withLock { progress[bookUri] } }
    public func saveExcerpt(_ bookUri: String, _ excerpt: String) { lock.withLock { excerpts[bookUri] = excerpt } }
    public func getExcerpt(_ bookUri: String) -> String? { lock.withLock { excerpts[bookUri] } }

    public func markFinished(_ bookUri: String) {
        lock.withLock {
            finishCalls += 1
            finished.insert(bookUri)
        }
    }

    /// How many times `markFinished` was called.
    public var markFinishedCalls: Int { lock.withLock { finishCalls } }
    public func isFinished(_ bookUri: String) -> Bool { lock.withLock { finished.contains(bookUri) } }

    public func forgetBook(_ bookUri: String) {
        lock.withLock {
            _forgotten.append(bookUri)
            positions[bookUri] = nil
            progress[bookUri] = nil
            excerpts[bookUri] = nil
            finished.remove(bookUri)
            sourceLanguages[bookUri] = nil
        }
    }

    public func getTargetLanguage() -> Language { lock.withLock { targetLanguage } }
    public func setTargetLanguage(_ language: Language) { lock.withLock { targetLanguage = language } }
    public func getSourceLanguage(_ bookUri: String) -> Language? { lock.withLock { sourceLanguages[bookUri] } }
    public func setSourceLanguage(_ bookUri: String, _ language: Language?) { lock.withLock { sourceLanguages[bookUri] = language } }

    /// The stored name as written (nil when none is stored).
    public var translatorName: String? { lock.withLock { _translatorName } }

    public func getTranslatorProvider() -> TranslationProvider? {
        lock.withLock { _translatorName.flatMap(TranslationProvider.init(rawValue:)) }
    }

    public func setTranslatorProvider(_ provider: TranslationProvider) {
        lock.withLock {
            translatorLog?.append("select \(provider.rawValue)")
            _translatorName = provider.rawValue
        }
    }

    public func clearTranslatorProvider() {
        lock.withLock {
            translatorLog?.append("clear provider")
            _translatorName = nil
        }
    }

    // Read aloud: in memory, `ReadingDefaults` until saved, unclamped (as the manager).
    private var ttsRate = ReadingDefaults.TTS_RATE
    private var ttsPitch = ReadingDefaults.TTS_PITCH

    public func saveTtsRate(_ rate: Float) { lock.withLock { ttsRate = rate } }
    public func getTtsRate() -> Float { lock.withLock { ttsRate } }
    public func saveTtsPitch(_ pitch: Float) { lock.withLock { ttsPitch = pitch } }
    public func getTtsPitch() -> Float { lock.withLock { ttsPitch } }

    // The appearance: sanitized on update, published to every stream (current first) under the lock.
    // A stream's end takes no lock a yield is made under (`StreamEnd`); ended ones are dropped later.
    private var _appearance: ReadingAppearance
    private var subscribers: [UUID: (continuation: AsyncStream<ReadingAppearance>.Continuation, end: StreamEnd)] = [:]
    private var appearanceUpdatesAsked = 0

    public var appearance: ReadingAppearance { lock.withLock { _appearance } }

    public func appearanceUpdates() -> AsyncStream<ReadingAppearance> {
        let (stream, continuation) = AsyncStream.makeStream(of: ReadingAppearance.self)
        let id = UUID()
        let end = StreamEnd()
        continuation.onTermination = { _ in end.end() }
        lock.withLock {
            subscribers = subscribers.filter { !$0.value.end.ended }
            subscribers[id] = (continuation, end)
            continuation.yield(_appearance)
        }
        return stream
    }

    /// How many times `updateAppearance` was called (an equal update included).
    public var updateAppearanceCalls: Int { lock.withLock { appearanceUpdatesAsked } }

    public func updateAppearance(_ transform: @Sendable (ReadingAppearance) -> ReadingAppearance) {
        lock.withLock {
            appearanceUpdatesAsked += 1
            let next = transform(_appearance).sanitized()
            if next == _appearance { return }
            _appearance = next
            subscribers = subscribers.filter { !$0.value.end.ended }
            for subscriber in subscribers.values where !subscriber.end.ended { subscriber.continuation.yield(next) }
        }
    }
}
