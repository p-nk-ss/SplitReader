import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// SaveWordUseCaseTest.kt, plus the context cut, the (word, source language) key and a failed write.
/// The use case has no translator: it stores the translation the popup already shows.
@Suite struct SaveWordUseCaseTests {

    private let words = FakeSavedWordRepository()

    private func save(
        _ word: String, translation: String = "бежать", context: String = "Run, run",
        source: Language = .english, target: Language = .russian
    ) async throws -> SaveWordResult {
        let useCase = SaveWordUseCase(repository: words, now: { 1_700_000_000_000 })
        return try await useCase(
            SaveWordRequest(
                word: word, contextSnippet: context, sourceLang: source, targetLang: target, bookUri: "/b",
                bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, translation: translation
            )
        )
    }

    @Test("the popup's translation is saved as is")
    func thePopupsTranslationIsSavedAsIs() async throws {
        let result = try await save("Run,", translation: "бежать")

        #expect(result == .saved)
        #expect(words.inserted.count == 1)
        let saved = try #require(words.inserted.first)
        #expect(saved.word == "run")
        #expect(saved.translation == "бежать")
        #expect(saved.sourceLang == "en")
        #expect(saved.targetLang == "ru")
        #expect(saved.bookUri == "/b")
        #expect(saved.bookTitle == "T")
        #expect(saved.chapterIndex == 0)
        #expect(saved.paragraphIndex == 0)
        #expect(saved.contextSnippet == "Run, run")
        #expect(saved.savedAt == 1_700_000_000_000)
        #expect(saved.partOfSpeech == nil)
        #expect(saved.note == nil)
    }

    @Test("blank and duplicate words behave as before")
    func blankAndDuplicateWordsBehaveAsBefore() async throws {
        #expect(try await save(" ,. ") == .empty)
        #expect(words.insertCalls == 0)
        #expect(try await save("Run") == .saved)
        #expect(try await save("run!") == .duplicate)
        #expect(words.inserted.count == 1)
    }

    @Test("a context of 200 UTF-16 units is stored as its first 120")
    func contextIsCutTo120Units() async throws {
        let context = String(repeating: "ab", count: 100)
        #expect(try await save("run", context: context) == .saved)
        #expect(words.inserted.first?.contextSnippet == String(repeating: "ab", count: 60))
    }

    @Test("the source language is part of the key, the target is not")
    func sourceLanguageIsPartOfTheKey() async throws {
        #expect(try await save("run", source: .english, target: .russian) == .saved)
        #expect(try await save("run", source: .german, target: .russian) == .saved)
        #expect(try await save("run", source: .english, target: .german) == .duplicate)
        #expect(words.inserted.map(\.sourceLang) == ["en", "de"])
    }

    @Test("a failed write comes back out of the use case")
    func aFailedWriteIsThrown() async throws {
        words.failInsert = FakeFailure("no book row")
        await #expect(throws: FakeFailure("no book row")) { try await save("run") }
    }
}
