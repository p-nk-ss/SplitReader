import Foundation

/// ReadingSession.kt: a finished reading session; `id` 0 until stored. Times are epoch ms (wall clock).
public struct ReadingSession: Equatable, Hashable, Identifiable, Sendable {
    public let id: Int64
    /// The book's content key; nil after a hard delete.
    public let bookUri: String?
    /// What the stats group by.
    public let bookTitle: String
    /// A code, "und" when none was detected.
    public let sourceLang: String
    public let startedAt: Int64
    public let endedAt: Int64
    public let durationSeconds: Int
    /// Stored, never shown (as Android).
    public let paragraphsRead: Int

    public init(
        id: Int64 = 0, bookUri: String?, bookTitle: String, sourceLang: String, startedAt: Int64,
        endedAt: Int64, durationSeconds: Int, paragraphsRead: Int
    ) {
        self.id = id
        self.bookUri = bookUri
        self.bookTitle = bookTitle
        self.sourceLang = sourceLang
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = durationSeconds
        self.paragraphsRead = paragraphsRead
    }

    /// ReaderViewModel.kt `ReaderUiState.sourceCode`: when `translatable`, the code of `source` (English when
    /// nil: Kotlin's `sourceLanguage` default); else an `.unsupported(code)` detection's code; else "und".
    public static func languageCode(translatable: Bool, source: Language?, detection: SourceDetection) -> String {
        if translatable { return (source ?? .english).code }
        if case .unsupported(let code) = detection { return code }
        return "und"
    }
}
