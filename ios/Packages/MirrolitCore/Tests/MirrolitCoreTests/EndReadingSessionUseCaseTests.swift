import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// EndReadingSessionUseCase.kt (Android has no test for it): the duration in whole seconds, the
/// 15-second rule, a clock moved back, and a failed write.
@Suite struct EndReadingSessionUseCaseTests {

    private static let now: Int64 = 1_700_000_000_000

    private struct WriteFailed: Error {}

    private let sessions = FakeReadingSessionRepository()

    private func end(after millis: Int64) async throws -> ReadingSession? {
        let useCase = EndReadingSessionUseCase(repository: sessions, now: { Self.now })
        return try await useCase(
            startedAt: Self.now - millis, bookUri: "k", bookTitle: "T", sourceLang: "en", paragraphsRead: 4)
    }

    @Test("a 60 s session is stored with every field, and returned")
    func sixtySeconds() async throws {
        let result = try await end(after: 60_000)

        let expected = ReadingSession(
            id: 0, bookUri: "k", bookTitle: "T", sourceLang: "en", startedAt: Self.now - 60_000,
            endedAt: Self.now, durationSeconds: 60, paragraphsRead: 4)
        // The repository gives the stored row the next id (as the real one); the use case returns
        // the session it built.
        let stored = ReadingSession(
            id: 1, bookUri: "k", bookTitle: "T", sourceLang: "en", startedAt: Self.now - 60_000,
            endedAt: Self.now, durationSeconds: 60, paragraphsRead: 4)
        #expect(sessions.recorded == [stored])
        #expect(result == expected)
    }

    @Test("under 15 s nothing is written")
    func underFifteenSeconds() async throws {
        #expect(try await end(after: 14_999) == nil)
        #expect(sessions.recorded.isEmpty)
    }

    @Test("exactly 15 s is stored")
    func fifteenSeconds() async throws {
        let result = try await end(after: 15_000)

        #expect(result?.durationSeconds == 15)
        #expect(sessions.recorded.map(\.durationSeconds) == [15])
    }

    @Test("the duration is truncated to whole seconds")
    func truncated() async throws {
        #expect(try await end(after: 15_999)?.durationSeconds == 15)
        #expect(sessions.recorded.map(\.durationSeconds) == [15])
    }

    @Test("a clock moved back writes nothing")
    func clockMovedBack() async throws {
        #expect(try await end(after: -5_000) == nil)
        #expect(sessions.recorded.isEmpty)
    }

    @Test("an hour is 3600 s")
    func anHour() async throws {
        #expect(try await end(after: 3_600_000)?.durationSeconds == 3600)
    }

    @Test("a failed write comes out of the call")
    func failedWrite() async {
        sessions.failure = WriteFailed()

        await #expect(throws: WriteFailed.self) { try await end(after: 60_000) }
    }
}
