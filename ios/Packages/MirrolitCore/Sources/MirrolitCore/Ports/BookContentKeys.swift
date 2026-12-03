import Foundation

/// Fingerprints a book file by its content: the same file is the same book, wherever it was picked.
/// A port of `BookContentKeys.kt`; iOS reads a local file, not a content uri.
public protocol BookContentKeys: Sendable {
    /// The SHA-256 (64 lowercase hex characters) of the whole `file`, read off the main actor; nil
    /// when the file cannot be read.
    func keyOf(_ file: URL) async -> String?
}
