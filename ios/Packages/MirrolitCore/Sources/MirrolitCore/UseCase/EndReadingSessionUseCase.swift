import Foundation

/// EndReadingSessionUseCase.kt: duration = (now − startedAt) / 1000, truncated toward zero (Kotlin Long
/// division); below `minSessionSeconds` nothing is written and the result is nil ("to avoid recording
/// incidental opens"); else the stored session (endedAt = now) is returned. Errors from `record` come out.
public struct EndReadingSessionUseCase: Sendable {
    public static let minSessionSeconds = 15

    private let repository: any ReadingSessionRepository
    private let now: @Sendable () -> Int64

    public init(
        repository: any ReadingSessionRepository,
        now: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }
    ) {
        self.repository = repository
        self.now = now
    }

    @discardableResult
    public func callAsFunction(
        startedAt: Int64, bookUri: String?, bookTitle: String, sourceLang: String, paragraphsRead: Int
    ) async throws -> ReadingSession? {
        let endedAt = now()
        // An absurd startedAt must not trap: an overflowing difference is no session.
        let (elapsed, overflow) = endedAt.subtractingReportingOverflow(startedAt)
        guard !overflow else { return nil }
        let duration = Int(elapsed / 1000)
        guard duration >= Self.minSessionSeconds else { return nil }
        let session = ReadingSession(
            bookUri: bookUri, bookTitle: bookTitle, sourceLang: sourceLang, startedAt: startedAt,
            endedAt: endedAt, durationSeconds: duration, paragraphsRead: paragraphsRead)
        try await repository.record(session)
        return session
    }
}
