import Foundation

/// The per-book part of `ReadingPreferences.kt`: the reader's place, progress, excerpt and
/// "finished" mark for each book. Synchronous, as on Android.
public protocol ReadingPreferences: Sendable {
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
