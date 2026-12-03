import Foundation
import MirrolitCore

/// The per-book reading data of `ReadingProgressManager.kt` in a key-value store (the app: the
/// `UserDefaults` suite `suiteName`), under Android's key names minus the legacy ones
/// (`position_v2_`, `last_scroll_*`, `last_book_uri`): iOS never had them.
public final class ReadingProgressManager: ReadingPreferences {
    public static let suiteName = "reading_progress"

    /// Every per-book key prefix this class (or Phase 2: `source_language_`) writes; `forgetBook`
    /// removes exactly these for the book. Keep in step with the writers below.
    static let perBookKeyPrefixes = [
        "last_chapter_", "last_paragraph_", "last_paragraph_offset_",
        "progress_", "last_excerpt_", "finished_", "source_language_",
    ]

    private let store: any KeyValueStore

    public init(store: any KeyValueStore) {
        self.store = store
    }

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

    // Typed reads: an absent key (or one that holds no number) reads 0 / nil, as
    // `UserDefaults.integer(forKey:)` / `object(forKey:)` did.

    private func number(_ key: String) -> NSNumber? { store.object(forKey: key) as? NSNumber }

    private func int(_ key: String) -> Int { number(key)?.intValue ?? 0 }
}
