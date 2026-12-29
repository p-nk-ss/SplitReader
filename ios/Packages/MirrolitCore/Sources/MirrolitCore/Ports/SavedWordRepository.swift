import Foundation

/// The saved vocabulary (SavedWordRepository.kt). Kotlin's `findByWordAndLang` + `save` are one
/// `insertIfAbsent` (Phase 4B "Differs from Android" 2), and its `update` writes only the note
/// (Differs 8).
public protocol SavedWordRepository: Sendable {
    /// Each: the current list ordered by savedAt DESC, id DESC, then every change (an equal list is not
    /// delivered again). Never ends by itself: a failed read is reported and observed again after a
    /// pause; it ends only when the iteration stops.
    func observeAll() -> AsyncStream<[SavedWord]>
    func observeByLang(_ code: String) -> AsyncStream<[SavedWord]>
    /// Prefix match on word or translation (`SavedWordSearch`): case ignored in every script, every
    /// character plain; `query` is used as given (the caller trims), an empty one matches every word.
    func search(_ query: String) -> AsyncStream<[SavedWord]>
    /// Inserts `word` (its id ignored) unless a row with the same `word` and `sourceLang` exists —
    /// the check and the insert are one statement. True when a row was written. Throws when
    /// `bookUri` names no book row.
    func insertIfAbsent(_ word: SavedWord) async throws -> Bool
    /// Sets the note of row `id`; no row is not an error.
    func updateNote(id: Int64, note: String) async throws
    /// Deletes row `id`; no row is not an error.
    func delete(id: Int64) async throws
}
