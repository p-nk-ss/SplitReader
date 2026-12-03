import Foundation

/// `ReadingPreferences.kt` without translation and TTS: the reader's place, progress, excerpt and
/// "finished" mark for each book, and the global reading appearance. Synchronous, as on Android.
public protocol ReadingPreferences: Sendable {
    /// The reading appearance now (Kotlin: `appearance.value`), sanitized.
    var appearance: ReadingAppearance { get }
    /// The appearance now first, then each change once (Kotlin: collecting the `appearance` StateFlow).
    func appearanceUpdates() -> AsyncStream<ReadingAppearance>
    /// Stores `transform(appearance)`, sanitized, and publishes it to every `appearanceUpdates`
    /// stream; nothing is written or published when it equals the current value. Serialized.
    func updateAppearance(_ transform: @Sendable (ReadingAppearance) -> ReadingAppearance)

    /// Persists `position` as `bookUri`'s place.
    func saveReadingPosition(_ bookUri: String, _ position: ReadingPosition)
    /// `bookUri`'s saved Reading position; `ReadingPosition.START` if it was never read.
    func getReadingPosition(_ bookUri: String) -> ReadingPosition
    /// `bookUri`'s reading progress (`Book.progressAt`), saved with the position for the Library cards.
    func saveProgress(_ bookUri: String, _ progress: Float)
    /// Nil for a book whose progress was never saved: callers fall back.
    func getProgress(_ bookUri: String) -> Float?
    func saveExcerpt(_ bookUri: String, _ excerpt: String)
    func getExcerpt(_ bookUri: String) -> String?
    func markFinished(_ bookUri: String)
    func isFinished(_ bookUri: String) -> Bool
    /// Forgets everything stored for `bookUri`, so the same file imported again starts as a new book.
    func forgetBook(_ bookUri: String)
}
