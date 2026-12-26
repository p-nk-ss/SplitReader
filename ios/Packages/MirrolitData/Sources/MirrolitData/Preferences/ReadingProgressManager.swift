import Foundation
import MirrolitCore

/// The per-book reading data and the global reading appearance of `ReadingProgressManager.kt` in a
/// key-value store (the app: the `UserDefaults` suite `suiteName`), under Android's key names minus
/// the legacy ones (`position_v2_`, `last_scroll_*`, `last_book_uri`): iOS never had them. The app
/// builds one instance, so its `appearanceUpdates` streams reach every screen.
///
/// `@unchecked Sendable`: the store is Sendable; the appearance and its subscribers are behind `lock`.
public final class ReadingProgressManager: ReadingPreferences, @unchecked Sendable {
    public static let suiteName = "reading_progress"

    /// Every per-book key prefix this class (or Phase 2: `source_language_`) writes; `forgetBook`
    /// removes exactly these for the book. Keep in step with the writers below.
    static let perBookKeyPrefixes = [
        "last_chapter_", "last_paragraph_", "last_paragraph_offset_",
        "progress_", "last_excerpt_", "finished_", "source_language_",
    ]

    private let store: any KeyValueStore
    /// Recursive: an appearance transform may read `appearance` (the update holds the lock).
    private let lock = NSRecursiveLock()
    /// The stored appearance, read once at init and kept in step by `updateAppearance`.
    private var current: ReadingAppearance
    /// The `appearanceUpdates` streams. A stream's end only sets its `StreamEndFlag` (a stream's end
    /// takes no lock a yield is made under, and the update yields under `lock`); ended ones are dropped
    /// under `lock` at the next update or subscribe, and never yielded to.
    private var subscribers: [UUID: (continuation: AsyncStream<ReadingAppearance>.Continuation, end: StreamEndFlag)] = [:]

    public init(store: any KeyValueStore) {
        self.store = store
        current = Self.readAppearance(store)
    }

    // MARK: Appearance (global keys)

    public var appearance: ReadingAppearance { lock.withLock { current } }

    public func appearanceUpdates() -> AsyncStream<ReadingAppearance> {
        let (stream, continuation) = AsyncStream.makeStream(of: ReadingAppearance.self)
        let end = StreamEndFlag()
        continuation.onTermination = { _ in end.end() }
        // Subscribed and given the current value under the lock, so no update falls between.
        lock.withLock {
            dropEndedSubscribers()
            subscribers[UUID()] = (continuation, end)
            continuation.yield(current)
        }
        return stream
    }

    public func updateAppearance(_ transform: @Sendable (ReadingAppearance) -> ReadingAppearance) {
        // Under the lock from read to publication: updates are serialized and every stream gets
        // them in the order they were stored. `transform` runs under it too; the lock is
        // reentrant (as Kotlin's `@Synchronized`), so it may read `appearance`.
        lock.withLock {
            let cur = current
            let next = transform(cur).sanitized()
            if next == cur { return }
            if next.theme != cur.theme { store.set(next.theme.rawValue, forKey: "reader_theme") }
            if next.font != cur.font { store.set(next.font.rawValue, forKey: "reading_font") }
            if next.textSize != cur.textSize { store.set(next.textSize, forKey: "text_size") }
            if next.lineHeight != cur.lineHeight { store.set(next.lineHeight, forKey: "line_height_multiplier") }
            if next.letterSpacing != cur.letterSpacing { store.set(next.letterSpacing, forKey: "letter_spacing") }
            if next.textIndent != cur.textIndent { store.set(next.textIndent, forKey: "text_indent") }
            if next.paragraphSpacing != cur.paragraphSpacing { store.set(next.paragraphSpacing, forKey: "paragraph_spacing") }
            if next.horizontalMargin != cur.horizontalMargin { store.set(next.horizontalMargin, forKey: "horizontal_margin") }
            if next.justify != cur.justify { store.set(next.justify, forKey: "justify_text") }
            if next.showIllustrations != cur.showIllustrations { store.set(next.showIllustrations, forKey: "show_illustrations") }
            if next.hyphenate != cur.hyphenate { store.set(next.hyphenate, forKey: "hyphenate") }
            if next.showTranslation != cur.showTranslation { store.set(next.showTranslation, forKey: "show_translation") }
            if next.splitRatio != cur.splitRatio { store.set(next.splitRatio, forKey: "split_ratio") }
            current = next
            dropEndedSubscribers()
            for subscriber in subscribers.values where !subscriber.end.ended { subscriber.continuation.yield(next) }
        }
    }

    /// Drops the streams whose consumer has ended. Under `lock`.
    private func dropEndedSubscribers() {
        subscribers = subscribers.filter { !$0.value.end.ended }
    }

    /// Every key, or its `ReadingDefaults` value when missing, then sanitized (Kotlin: `readAppearance`).
    private static func readAppearance(_ store: any KeyValueStore) -> ReadingAppearance {
        func float(_ key: String, _ fallback: Float) -> Float {
            (store.object(forKey: key) as? NSNumber)?.floatValue ?? fallback
        }
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            (store.object(forKey: key) as? NSNumber)?.boolValue ?? fallback
        }
        return ReadingAppearance(
            theme: ReadingAppearance.themeFromName(store.object(forKey: "reader_theme") as? String),
            font: ReadingAppearance.fontFromName(store.object(forKey: "reading_font") as? String),
            textSize: float("text_size", ReadingDefaults.TEXT_SIZE),
            lineHeight: float("line_height_multiplier", ReadingDefaults.LINE_HEIGHT),
            letterSpacing: float("letter_spacing", ReadingDefaults.LETTER_SPACING),
            textIndent: float("text_indent", ReadingDefaults.TEXT_INDENT),
            paragraphSpacing: float("paragraph_spacing", ReadingDefaults.PARAGRAPH_SPACING),
            horizontalMargin: float("horizontal_margin", ReadingDefaults.HORIZONTAL_MARGIN),
            justify: bool("justify_text", ReadingDefaults.JUSTIFY_TEXT),
            hyphenate: bool("hyphenate", ReadingDefaults.HYPHENATE),
            showIllustrations: bool("show_illustrations", ReadingDefaults.SHOW_ILLUSTRATIONS),
            showTranslation: bool("show_translation", ReadingDefaults.SHOW_TRANSLATION),
            splitRatio: float("split_ratio", ReadingDefaults.SPLIT_RATIO)
        ).sanitized()
    }

    // MARK: Per-book data

    public func saveReadingPosition(_ bookUri: String, _ position: ReadingPosition) {
        store.set(position.chapter, forKey: "last_chapter_\(bookUri)")
        store.set(position.paragraph, forKey: "last_paragraph_\(bookUri)")
        store.set(position.offset, forKey: "last_paragraph_offset_\(bookUri)")
    }

    public func getReadingPosition(_ bookUri: String) -> ReadingPosition {
        ReadingPosition(
            chapter: int("last_chapter_\(bookUri)"),
            paragraph: int("last_paragraph_\(bookUri)"),
            offset: int("last_paragraph_offset_\(bookUri)"))
    }

    public func saveProgress(_ bookUri: String, _ progress: Float) {
        store.set(progress, forKey: "progress_\(bookUri)")
    }

    public func getProgress(_ bookUri: String) -> Float? {
        number("progress_\(bookUri)")?.floatValue
    }

    public func saveExcerpt(_ bookUri: String, _ excerpt: String) {
        store.set(excerpt, forKey: "last_excerpt_\(bookUri)")
    }

    public func getExcerpt(_ bookUri: String) -> String? {
        store.object(forKey: "last_excerpt_\(bookUri)") as? String
    }

    public func markFinished(_ bookUri: String) {
        store.set(true, forKey: "finished_\(bookUri)")
    }

    public func isFinished(_ bookUri: String) -> Bool {
        number("finished_\(bookUri)")?.boolValue ?? false
    }

    public func forgetBook(_ bookUri: String) {
        for prefix in Self.perBookKeyPrefixes { store.set(nil, forKey: prefix + bookUri) }
    }

    // MARK: Chosen translator (global key; Android's name as the value)

    public func getTranslatorProvider() -> TranslationProvider? {
        (store.object(forKey: "translator_provider") as? String).flatMap(TranslationProvider.init(rawValue:))
    }

    public func setTranslatorProvider(_ provider: TranslationProvider) {
        store.set(provider.rawValue, forKey: "translator_provider")
    }

    public func clearTranslatorProvider() {
        store.set(nil, forKey: "translator_provider")
    }

    // MARK: Languages (Android's keys; the language's code as the value)

    public func getTargetLanguage() -> Language {
        (store.object(forKey: "target_language") as? String).flatMap(Language.fromCodeOrNull) ?? .english
    }

    public func setTargetLanguage(_ language: Language) {
        store.set(language.code, forKey: "target_language")
    }

    public func getSourceLanguage(_ bookUri: String) -> Language? {
        (store.object(forKey: "source_language_\(bookUri)") as? String).flatMap(Language.fromCodeOrNull)
    }

    public func setSourceLanguage(_ bookUri: String, _ language: Language?) {
        store.set(language?.code, forKey: "source_language_\(bookUri)")
    }

    // MARK: Read aloud (Android's global keys, Float; unclamped: `SpeechTuning` clamps)

    public func saveTtsRate(_ rate: Float) {
        store.set(rate, forKey: "tts_rate")
    }

    public func getTtsRate() -> Float {
        number("tts_rate")?.floatValue ?? ReadingDefaults.TTS_RATE
    }

    public func saveTtsPitch(_ pitch: Float) {
        store.set(pitch, forKey: "tts_pitch")
    }

    public func getTtsPitch() -> Float {
        number("tts_pitch")?.floatValue ?? ReadingDefaults.TTS_PITCH
    }

    // Typed reads: an absent key (or one that holds no number) reads 0 / nil, as
    // `UserDefaults.integer(forKey:)` / `object(forKey:)` did.

    private func number(_ key: String) -> NSNumber? { store.object(forKey: key) as? NSNumber }

    private func int(_ key: String) -> Int { number(key)?.intValue ?? 0 }
}
