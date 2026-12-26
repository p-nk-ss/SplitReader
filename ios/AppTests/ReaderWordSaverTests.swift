import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// `ReaderWordSaver` over `FakeSavedWordRepository` and the real `SaveWordUseCase`: Kotlin's
/// `saveWord` and the reader's save Toast (ReaderScreen.kt:103-114), with the plan's "Differs from
/// Android" 1, 2 and 9.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReaderWordSaverTests {
    private static let uri = "book-key"

    private static func request(_ word: String = "run") -> SaveWordRequest {
        SaveWordRequest(
            word: word, contextSnippet: "run fast now", sourceLang: .english, targetLang: .german, bookUri: uri,
            bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, translation: "laufen")
    }

    private static func saver(
        _ repository: FakeSavedWordRepository, crashReporter: any CrashReporter = .none
    ) -> (ReaderWordSaver, TestClock, Announced) {
        let clock = TestClock()
        let announced = Announced()
        let notice = TransientNotice(clock: clock, announce: { announced.texts.append($0) })
        let saver = ReaderWordSaver(
            uri: uri, save: SaveWordUseCase(repository: repository, now: { 1_000 }),
            crashReporter: crashReporter, notice: notice)
        return (saver, clock, announced)
    }

    @MainActor final class Announced { var texts: [String] = [] }

    @Test("each result's notice is Android's text verbatim")
    func textsVerbatim() {
        #expect(ReaderWordSaver.text(.saved) == "Saved to dictionary")
        #expect(ReaderWordSaver.text(.duplicate) == "Already in your dictionary")
        #expect(ReaderWordSaver.text(.empty) == "Nothing to save")
    }

    @Test("a request is saved once; the same request again is a duplicate; a word of punctuation is nothing to save")
    func savedDuplicateEmpty() async throws {
        let repository = FakeSavedWordRepository()
        let (saver, _, announced) = Self.saver(repository)
        #expect(saver.uri == Self.uri)

        await saver.save(Self.request())?.value
        #expect(repository.calls == [.insert(word: "run", sourceLang: "en")])
        #expect(saver.notice.text == "Saved to dictionary")
        let row = try #require(repository.stored.first)
        #expect([row.word, row.sourceLang, row.targetLang, row.translation, row.bookUri] == ["run", "en", "de", "laufen", Self.uri])

        await saver.save(Self.request())?.value
        #expect(saver.notice.text == "Already in your dictionary")

        await saver.save(Self.request("…"))?.value
        #expect(saver.notice.text == "Nothing to save")
        #expect(repository.calls == [.insert(word: "run", sourceLang: "en"), .insert(word: "run", sourceLang: "en")])
        #expect(announced.texts == ["Saved to dictionary", "Already in your dictionary", "Nothing to save"])
    }

    /// The real repository's observation drops an unchanged list (`removeDuplicates`); the fake
    /// matches it by telling its streams only of a write that changed something.
    @Test("a duplicate save changes no list: a stream hears the first save, nothing for the duplicate, then the next word; a language's stream hears only its words")
    func duplicateTellsNoStream() async throws {
        let repository = FakeSavedWordRepository()
        let (saver, _, _) = Self.saver(repository)
        var lists = repository.observeAll().makeAsyncIterator()
        var german = repository.observeByLang("de").makeAsyncIterator()
        // Preconditions (pinned by `savedDuplicateEmpty`): the first lists, the first save, the duplicate.
        try #require(await lists.next()?.map(\.word) == [])
        try #require(await german.next()?.map(\.word) == [])

        await saver.save(Self.request())?.value
        try #require(await lists.next()?.map(\.word) == ["run"])
        await saver.save(Self.request())?.value
        try #require(saver.notice.text == "Already in your dictionary")
        await saver.save(Self.request("walk"))?.value

        // The next list is the one with "walk": the duplicate sent none.
        #expect(await lists.next()?.map(\.word).sorted() == ["run", "walk"])

        let laufen = SaveWordRequest(
            word: "laufen", contextSnippet: "wir laufen", sourceLang: .german, targetLang: .english, bookUri: Self.uri,
            bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, translation: "run")
        await saver.save(laufen)?.value
        // The German stream's next list is its first word: the English saves sent it none.
        #expect(await german.next()?.map(\.word) == ["laufen"])
    }

    @Test("save(nil) returns nil, calls nothing and shows nothing")
    func nilRequest() async throws {
        let repository = FakeSavedWordRepository()
        let (saver, _, announced) = Self.saver(repository)

        let task = saver.save(nil)

        #expect(task == nil)
        #expect(!saver.isSaving)
        // No handle: nothing runs, so nothing can be called or shown later.
        #expect(repository.calls.isEmpty)
        #expect(saver.notice.text == nil)
        #expect(announced.texts.isEmpty)
    }

    /// Review Focus 1, "Save twice quickly".
    @Test("a save while the previous save waits on its write is dropped; after it ends the next save runs")
    func saveDuringASaveIsDropped() async throws {
        let repository = FakeSavedWordRepository()
        let (saver, _, _) = Self.saver(repository)
        let gate = Gate()
        repository.writeGate = gate

        let first = try #require(saver.save(Self.request()))
        await eventually { gate.reached }
        #expect(saver.isSaving)

        let second = saver.save(Self.request())
        let third = saver.save(Self.request("walk"))
        #expect(second == nil)
        #expect(third == nil)

        gate.open()
        await first.value
        // A save that was not dropped would have run by now.
        await second?.value
        await third?.value
        #expect(repository.calls == [.insert(word: "run", sourceLang: "en")])
        #expect(!saver.isSaving)
        #expect(saver.notice.text == "Saved to dictionary")

        let next = try #require(saver.save(Self.request("walk")))
        await next.value
        #expect(repository.calls == [.insert(word: "run", sourceLang: "en"), .insert(word: "walk", sourceLang: "en")])
    }

    @Test("a failed write is reported once with its message, shows nothing, and ends the save")
    func failedWrite() async throws {
        let repository = FakeSavedWordRepository()
        let crashReporter = FakeCrashReporter()
        let (saver, _, announced) = Self.saver(repository, crashReporter: crashReporter)
        repository.writeFailure = FakeFailure("FOREIGN KEY constraint failed")

        await saver.save(Self.request())?.value

        #expect(crashReporter.calls.map(\.message) == [ReaderWordSaver.saveFailedMessage])
        #expect(ReaderWordSaver.saveFailedMessage == "Word save failed")
        #expect(crashReporter.calls.first?.error as? FakeFailure == FakeFailure("FOREIGN KEY constraint failed"))
        #expect(saver.notice.text == nil)
        #expect(announced.texts.isEmpty)
        #expect(!saver.isSaving)
    }

    @Test("a cancelled save is not reported and shows nothing")
    func cancelledSave() async throws {
        let repository = FakeSavedWordRepository()
        let crashReporter = FakeCrashReporter()
        let (saver, _, _) = Self.saver(repository, crashReporter: crashReporter)
        repository.writeFailure = CancellationError()

        await saver.save(Self.request())?.value

        #expect(crashReporter.calls.isEmpty)
        #expect(saver.notice.text == nil)
        #expect(!saver.isSaving)
    }
}
