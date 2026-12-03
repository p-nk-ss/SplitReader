import Foundation
import MirrolitCore

/// The per-book reading data of `ReadingProgressManager.kt` in a `UserDefaults` suite
/// (`suiteName`), under Android's key names minus the legacy ones (`position_v2_`, `last_scroll_*`,
/// `last_book_uri`): iOS never had them.
///
/// `@unchecked Sendable`: its only state is the `UserDefaults`, which is thread-safe.
public final class ReadingProgressManager: ReadingPreferences, @unchecked Sendable {
    public static let suiteName = "reading_progress"

    /// Every per-book key prefix this class (or Phase 2: `source_language_`) writes; `forgetBook`
    /// removes exactly these for the book. Keep in step with the writers below.
    static let perBookKeyPrefixes = [
        "last_chapter_", "last_paragraph_", "last_paragraph_offset_",
        "progress_", "last_excerpt_", "finished_", "source_language_",
    ]

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func saveReadingPosition(_ bookUri: String, _ position: ReadingPosition) {
        defaults.set(position.chapter, forKey: "last_chapter_\(bookUri)")
        defaults.set(position.paragraph, forKey: "last_paragraph_\(bookUri)")
        defaults.set(position.offset, forKey: "last_paragraph_offset_\(bookUri)")
    }

    public func getReadingPosition(_ bookUri: String) -> ReadingPosition {
        ReadingPosition(
            chapter: defaults.integer(forKey: "last_chapter_\(bookUri)"),
            paragraph: defaults.integer(forKey: "last_paragraph_\(bookUri)"),
            offset: defaults.integer(forKey: "last_paragraph_offset_\(bookUri)"))
    }

    public func saveProgress(_ bookUri: String, _ progress: Float) {
        defaults.set(progress, forKey: "progress_\(bookUri)")
    }

    public func getProgress(_ bookUri: String) -> Float? {
        let key = "progress_\(bookUri)"
        return defaults.object(forKey: key) == nil ? nil : defaults.float(forKey: key)
    }

    public func saveExcerpt(_ bookUri: String, _ excerpt: String) {
        defaults.set(excerpt, forKey: "last_excerpt_\(bookUri)")
    }

    public func getExcerpt(_ bookUri: String) -> String? {
        defaults.string(forKey: "last_excerpt_\(bookUri)")
    }

    public func markFinished(_ bookUri: String) {
        defaults.set(true, forKey: "finished_\(bookUri)")
    }

    public func isFinished(_ bookUri: String) -> Bool {
        defaults.bool(forKey: "finished_\(bookUri)")
    }

    public func forgetBook(_ bookUri: String) {
        for prefix in Self.perBookKeyPrefixes { defaults.removeObject(forKey: prefix + bookUri) }
    }
}
