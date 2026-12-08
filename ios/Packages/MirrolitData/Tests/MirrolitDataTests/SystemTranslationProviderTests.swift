import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The System (Apple) provider over a fake backend (iOS only; "Differs from Android" 1–3): it answers
/// `supports` / `isConfigured` from the languages its last `refresh` read, asks readiness live, never
/// downloads, and hands the paragraph to the backend whole.
struct SystemTranslationProviderTests {
    private struct Boom: Error {}

    @Test("its id is .system")
    func id() {
        #expect(SystemTranslationProvider(backend: FakeSystemBackend()).id == .system)
    }

    @Test("before the first refresh: not configured, supports nothing")
    func beforeRefresh() {
        let backend = FakeSystemBackend(languages: [.english, .german, .russian])
        let provider = SystemTranslationProvider(backend: backend)

        #expect(!provider.isConfigured())
        #expect(!provider.supports(.english, .german))
    }

    @Test("after a refresh it supports exactly the pairs of the reported set, never a language to itself")
    func supportsReportedPairs() async {
        let reported: Set<Language> = [.english, .german, .russian]
        let provider = SystemTranslationProvider(backend: FakeSystemBackend(languages: reported))
        await provider.refresh()

        #expect(provider.isConfigured())
        for source in Language.allCases {
            for target in Language.allCases {
                let expected = source != target && reported.contains(source) && reported.contains(target)
                #expect(provider.supports(source, target) == expected, "\(source.code)→\(target.code)")
            }
        }
    }

    @Test("an empty or one-language set is not configured", arguments: [Set<Language>(), [.english]])
    func tooFewLanguages(_ languages: Set<Language>) async {
        let provider = SystemTranslationProvider(backend: FakeSystemBackend(languages: languages))
        await provider.refresh()

        #expect(!provider.isConfigured())
        #expect(!provider.supports(.english, .english))
    }

    @Test("a later refresh replaces the set")
    func refreshReplaces() async {
        let backend = FakeSystemBackend(languages: [.english, .german])
        let provider = SystemTranslationProvider(backend: backend)
        await provider.refresh()
        backend.setLanguages([.french])
        await provider.refresh()

        #expect(!provider.isConfigured())
        #expect(!provider.supports(.english, .german))
    }

    @Test("isReady follows the live status, not the snapshot")
    func isReadyLive() async {
        let backend = FakeSystemBackend(languages: [.english, .german])
        let provider = SystemTranslationProvider(backend: backend)
        // Not refreshed: the snapshot is empty, yet an installed pair is ready.
        backend.setStatus(.installed, .english, .german)
        #expect(await provider.isReady(.english, .german))

        backend.setStatus(.supported, .english, .german)
        #expect(!(await provider.isReady(.english, .german)))
        backend.setStatus(.unsupported, .english, .german)
        #expect(!(await provider.isReady(.english, .german)))
        #expect(backend.calls == [.status(.english, .german), .status(.english, .german), .status(.english, .german)])
    }

    @Test("prepare finishes at once with no progress and makes no backend call")
    func prepareDoesNothing() async throws {
        let backend = FakeSystemBackend(languages: [.english, .german])
        let provider = SystemTranslationProvider(backend: backend)

        var progress: [Float] = []
        for try await value in provider.prepare(.english, .german) { progress.append(value) }

        #expect(progress.isEmpty)
        #expect(backend.calls.isEmpty)
    }

    @Test("translate hands the paragraph to the backend whole and returns its text")
    func translateWhole() async throws {
        let backend = FakeSystemBackend()
        backend.setTranslation(.success("Erster Satz. Zweiter Satz.\nDritter."))
        let provider = SystemTranslationProvider(backend: backend)
        let paragraph = "First sentence. Mr. Smith's second sentence.\nThird."

        let result = try await provider.translate(paragraph, .english, .german)

        #expect(result == "Erster Satz. Zweiter Satz.\nDritter.")
        #expect(backend.calls == [.translate(paragraph, .english, .german)])
    }

    @Test("the not-downloaded error passes through unchanged")
    func notInstalledPasses() async {
        let backend = FakeSystemBackend()
        backend.setTranslation(.failure(SystemLanguagesNotInstalledError(source: .english, target: .japanese)))
        let provider = SystemTranslationProvider(backend: backend)

        await #expect(throws: SystemLanguagesNotInstalledError(source: .english, target: .japanese)) {
            try await provider.translate("Hello", .english, .japanese)
        }
    }

    @Test("the unavailable error passes through unchanged")
    func unavailablePasses() async {
        let backend = FakeSystemBackend()
        backend.setTranslation(.failure(SystemTranslationUnavailableError()))
        let provider = SystemTranslationProvider(backend: backend)

        await #expect(throws: SystemTranslationUnavailableError()) {
            try await provider.translate("Hello", .english, .japanese)
        }
    }

    @Test("a hanging supportedLanguages does not block supports: it answers from the last snapshot")
    func hangingRefresh() async {
        let backend = FakeSystemBackend(languages: [.english, .german])
        let provider = SystemTranslationProvider(backend: backend)
        await provider.refresh()

        backend.holdLanguages()
        var asked = backend.languagesAsked.makeAsyncIterator()
        let refreshing = Task { await provider.refresh() }
        _ = await asked.next()

        #expect(provider.isConfigured())
        #expect(provider.supports(.english, .german))

        backend.releaseLanguages([.french, .italian])
        await refreshing.value
        #expect(provider.supports(.french, .italian))
        #expect(!provider.supports(.english, .german))
    }

    @Test("a supportedLanguages that does not answer within 10 s ends the refresh and leaves the snapshot; a late answer is dropped")
    func refreshDeadline() async throws {
        let backend = FakeSystemBackend(languages: [.english, .german])
        let sleeper = FakeSleeper()
        let provider = SystemTranslationProvider(backend: backend, sleep: { try await sleeper.sleep($0) })
        await provider.refresh()

        backend.holdLanguages()
        var asked = backend.languagesAsked.makeAsyncIterator()
        let refreshing = Task { await provider.refresh() }
        _ = await asked.next()
        let waitedFor = ContinuousClock.now
        while sleeper.pendingCount == 0, ContinuousClock.now < waitedFor + .seconds(5) { await Task.yield() }
        #expect(sleeper.pendingCount == 1)  // the refresh is waiting on its deadline
        sleeper.fireAll()

        #expect(await settled(refreshing) != nil)  // ended by the deadline, not by the answer
        #expect(sleeper.durations.last == .seconds(10))
        #expect(provider.supports(.english, .german))

        backend.releaseLanguages([.french, .italian])
        for _ in 0..<100 { await Task.yield() }
        #expect(!provider.supports(.french, .italian))
        #expect(provider.supports(.english, .german))
    }
}
