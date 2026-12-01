import Foundation

/// The files the app keeps for a library book in its own container: the book file itself
/// (`books/<key>.<ext>`, owned: import copies it there), its cover and its pictures. A port of
/// `BookFiles.kt` plus the iOS import steps (Android reads the picked file where it is).
public protocol BookFiles: Sendable {
    /// Copies `source` (a picked or "Open in" file) to a fresh temp file in the container.
    func copyIncoming(_ source: URL) async throws -> URL

    /// A fresh temp path in the container, not yet created (the `.fb2.zip` unwrap writes it).
    func newTemp() -> URL

    /// Moves `temp` to the owned copy `books/<key>.<ext>` and returns it. When an owned copy of
    /// `key` already exists, it keeps and re-dates that copy (now: the orphan sweep leaves it to the
    /// import that adopted it), discarding the temp. The returned copy is always dated now.
    func adopt(_ temp: URL, key: String, ext: String) async throws -> URL

    /// Deletes a temp file. Never throws.
    func discard(_ temp: URL) async

    /// The owned copy of the book `key`, if there is one.
    func bookFile(for key: String) async -> URL?

    /// Deletes everything the app stored for `bookUri`: its cover, its pictures (and their
    /// unfinished temp files) and its book file. Best-effort: never throws.
    func deleteFor(_ bookUri: String) async

    /// Deletes the book files, covers and pictures that belong to none of `libraryUris` -- the books
    /// the library shows. A book whose files are not all older than an hour is never touched: it
    /// may be an import that has not written its library row yet. Best-effort: never throws.
    func sweepOrphans(_ libraryUris: [String]) async
}
