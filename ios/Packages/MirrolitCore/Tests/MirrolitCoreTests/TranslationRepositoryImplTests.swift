import Foundation
import Testing
@testable import MirrolitCore

/// `TranslationRepositoryImplTest.kt`, every case under its Kotlin name, the fallback engine read as
/// Offline HQ ("Differs from Android" 2), plus the cases Android does not pin.
@Suite struct TranslationRepositoryImplTests {
    private let deepL = FakeProviderApi(.deepl, prefix: "deepl")
    private let bergamot = FakeProviderApi(.bergamot, prefix: "hq")
    private let quick = FakeProviderApi(.quickTranslate, prefix: "quick")
    private let cache = FakeTranslationCache()
    private let usage = FakeUsageRecorder()

    private var repo: TranslationRepositoryImpl {
        TranslationRepositoryImpl(
            providers: [.deepl: deepL, .bergamot: bergamot, .quickTranslate: quick],
            cache: cache, usage: usage, abbreviations: EnglishTitles()
        )
    }

    @Test("resolve is Ready when the provider is configured and supports the pair")
    func resolveReady() {
        #expect(repo.resolve(.deepl, .english, .russian) == .ready(.deepl))
    }

    @Test("resolve is NotConfigured for a key provider without its key")
    func resolveNotConfigured() {
        deepL.configured = false
        #expect(repo.resolve(.deepl, .english, .russian) == .notConfigured(.deepl))
    }

    @Test("resolve falls back with ENGINE_UNAVAILABLE for an unavailable keyless engine")
    func resolveEngineUnavailable() {
        quick.configured = false
        #expect(
            repo.resolve(.quickTranslate, .english, .russian)
                == .fallback(requested: .quickTranslate, servedBy: .bergamot, reason: .engineUnavailable)
        )
    }

    @Test("resolve falls back with UNSUPPORTED_PAIR when the provider cannot do the pair")
    func resolveUnsupportedPair() {
        deepL.unsupported = [.hindi]
        #expect(
            repo.resolve(.deepl, .english, .hindi)
                == .fallback(requested: .deepl, servedBy: .bergamot, reason: .unsupportedPair)
        )
    }

    @Test("Offline HQ resolves as Ready even when its engine is out of service or lacks the pair")
    func resolveBergamotAlwaysReady() {
        bergamot.configured = false
        #expect(repo.resolve(.bergamot, .english, .russian) == .ready(.bergamot))
        bergamot.configured = true
        bergamot.unsupported = [.hindi]
        #expect(repo.resolve(.bergamot, .english, .hindi) == .ready(.bergamot))
        let without = TranslationRepositoryImpl(providers: [:], cache: cache, usage: usage, abbreviations: EnglishTitles())
        #expect(without.resolve(.bergamot, .english, .russian) == .ready(.bergamot))
    }

    @Test("translate uses exactly the provider passed in and caches under its key")
    func exactProvider() async throws {
        let result = try await repo.translate("a", .english, .russian, .deepl)

        #expect(result == "deepl:a")
        #expect(deepL.calls == ["a"])
        #expect(bergamot.calls.isEmpty, "Offline HQ must never be called for an explicit DeepL request")
        #expect(
            cache.rows[TranslationCacheKey.compute(.deepl, "a", .english, .russian)]
                == .init(original: "a", translated: "deepl:a", target: "ru"),
            "cache must hold the DeepL key"
        )
    }

    @Test("a cache hit for the passed provider skips the network")
    func cacheHit() async throws {
        _ = try await repo.translate("a", .english, .russian, .deepl)
        let second = try await repo.translate("a", .english, .russian, .deepl)

        #expect(second == "deepl:a")
        #expect(deepL.calls.count == 1, "second call must be served from the cache")
    }

    @Test("a cached row whose original differs from the text asked is not served")
    func cacheHitNeedsSameOriginal() async throws {
        let key = TranslationCacheKey.compute(.deepl, "a", .english, .russian)
        await cache.insert(id: key, original: "something else", translated: "stale", target: "ru")

        let result = try await repo.translate("a", .english, .russian, .deepl)

        #expect(result == "deepl:a")
        #expect(deepL.calls == ["a"])
        #expect(cache.rows[key]?.original == "a")
    }

    @Test("usage is recorded for the provider that served")
    func usageRecorded() async throws {
        _ = try await repo.translate("a", .english, .russian, .deepl)

        #expect(usage.characters(.deepl) == 1)
    }

    @Test("usage counts UTF-16 units, only after a success, never for a cache hit or a free engine")
    func usageUnits() async throws {
        deepL.failures = [TranslationHTTPError(status: 500, reason: "server error")]
        await #expect(throws: TranslationHTTPError.self) { try await repo.translate("a😀", .english, .russian, .deepl) }
        #expect(usage.characters(.deepl) == 0)

        _ = try await repo.translate("a😀", .english, .russian, .deepl)
        _ = try await repo.translate("a😀", .english, .russian, .deepl)
        _ = try await repo.translate("a😀", .english, .russian, .quickTranslate)

        #expect(usage.characters(.deepl) == 3)
        #expect(usage.characters(.quickTranslate) == 0)
    }

    // ── Sentences for the on-device engines (found on a tablet emulator, 2026-11-04) ────────────
    // Offline HQ split nothing on "。": a Chinese chapter written as one paragraph went in as one
    // "sentence" and ran for minutes, and Japanese sentences came back glued ("упал.Тот").

    @Test("a Japanese paragraph goes to Offline HQ sentence by sentence, joined with spaces")
    func japaneseSentences() async throws {
        let result = try await repo.translate("或日の暮方の事である。一人の下人が雨やみを待っていた。", .japanese, .russian, .bergamot)

        #expect(bergamot.calls == ["或日の暮方の事である。", "一人の下人が雨やみを待っていた。"])
        #expect(result == "hq:或日の暮方の事である。 hq:一人の下人が雨やみを待っていた。")
    }

    @Test("a long Chinese paragraph never reaches Offline HQ in one piece")
    func longChinese() async throws {
        let paragraph = String(repeating: "空空道人遂向石頭說道：石兄，你這一段故事，據你自己說有些趣味，故編寫在此，意欲問世傳奇。", count: 60)
        _ = try await repo.translate(paragraph, .chinese, .russian, .bergamot)

        #expect(bergamot.calls.count > 1, "\(bergamot.calls.count) calls")
        #expect(bergamot.calls.allSatisfy { $0.utf16Length <= 400 }, "a piece of \(bergamot.calls.map(\.utf16Length).max() ?? 0) units")
        #expect(scalarsEqual(bergamot.calls.joined(), paragraph))
    }

    @Test("a glued translation cached before sentence splitting is not served again")
    func gluedCacheIgnored() async throws {
        let text = "或日の暮方の事である。一人の下人が雨やみを待っていた。"
        let oldKey = TranslationCacheKey.compute(.bergamot, text, .japanese, .russian)
        await cache.insert(id: oldKey, original: text, translated: "Это было вечером.Один слуга ждал.", target: "ru")

        let result = try await repo.translate(text, .japanese, .russian, .bergamot)

        #expect(result == "hq:或日の暮方の事である。 hq:一人の下人が雨やみを待っていた。")
        #expect(cache.rows[oldKey + "_s2"]?.translated == result, "the split translation is cached under _s2")
    }

    @Test("into Chinese or Japanese the sentences join without spaces")
    func unspacedJoin() async throws {
        let result = try await repo.translate("一人の下人。羅生門の下。", .japanese, .chinese, .bergamot)
        #expect(result == "hq:一人の下人。hq:羅生門の下。")
    }

    /// Translation eval 2026-11-25: Offline HQ dropped the end or the middle of sentences of ~600
    /// chars (Melville, London); pieces of at most `Sentences.MAX_PIECE` came back whole. A full stop
    /// after an abbreviation is not a place to cut ("миссис. Лонг").
    @Test("a long paragraph goes to Offline HQ in pieces, never cut after an abbreviation")
    func longParagraphAbbreviations() async throws {
        let paragraph = "“Why, my dear, you must know, Mrs. Long says that Netherfield is taken by a young man "
            + "of large fortune from the north of England; that he came down on Monday in a chaise and four to see "
            + "the place, and was so much delighted with it that he agreed with Mr. Morris immediately; that he is "
            + "to take possession before Michaelmas, and some of his servants are to be in the house by the end of next week.”"
        _ = try await repo.translate(paragraph, .english, .russian, .bergamot)

        let calls = bergamot.calls
        #expect(calls.count > 1, "\(calls.count) calls")
        #expect(calls.allSatisfy { $0.utf16Length <= Sentences.MAX_PIECE }, "\(calls)")
        #expect(!calls.contains { $0.kotlinTrimEnd().kotlinHasSuffix("Mrs.") || $0.kotlinTrimEnd().kotlinHasSuffix("Mr.") }, "\(calls)")
        #expect(scalarsEqual(calls.joined(), paragraph))
    }

    @Test("an ordinary paragraph and any online engine get the paragraph whole")
    func wholeParagraphs() async throws {
        _ = try await repo.translate("One. Two. Three.", .english, .russian, .bergamot)
        _ = try await repo.translate("一人の下人。羅生門の下。", .japanese, .russian, .deepl)

        #expect(bergamot.calls == ["One. Two. Three."])
        #expect(deepL.calls == ["一人の下人。羅生門の下。"])
    }

    @Test("System gets a long paragraph whole, cached without the split key")
    func systemWholeParagraph() async throws {
        let system = FakeProviderApi(.system, prefix: "sys")
        let repo = TranslationRepositoryImpl(
            providers: [.system: system, .bergamot: bergamot], cache: cache, usage: usage, abbreviations: EnglishTitles()
        )
        let paragraph = String(String(repeating: "The quick brown fox jumps. ", count: 15).prefix(400))
        #expect(paragraph.utf16Length == 400 && Sentences.needsSplitting(paragraph, .english), "Offline HQ would split it")

        let result = try await repo.translate(paragraph, .english, .russian, .system)

        #expect(system.calls == [paragraph])
        #expect(result == "sys:" + paragraph)
        let key = TranslationCacheKey.compute(.system, paragraph, .english, .russian)
        #expect(cache.rows[key]?.translated == result)
        #expect(cache.rows[key + "_s2"] == nil)
    }

    // ── A provider missing from the map: an error, never a trap ──────────────────────────────────

    @Test("a missing Offline HQ throws engine-unavailable from translate and prepare")
    func missingBergamot() async {
        let empty = TranslationRepositoryImpl(providers: [:], cache: cache, usage: usage, abbreviations: EnglishTitles())

        await #expect(throws: OfflineEngineUnavailableError(detail: "BERGAMOT is not available")) {
            try await empty.translate("a", .english, .russian, .bergamot)
        }
        await #expect(throws: OfflineEngineUnavailableError(detail: "BERGAMOT is not available")) {
            for try await _ in empty.prepare(.english, .russian, .bergamot) {}
        }
        #expect(await empty.readiness(.english, .russian, .bergamot) == .missing)
    }

    @Test("a missing online provider throws a plain error naming it")
    func missingOnline() async {
        let empty = TranslationRepositoryImpl(providers: [:], cache: cache, usage: usage, abbreviations: EnglishTitles())

        await #expect(throws: TranslationProviderMissingError(provider: .deepl)) {
            try await empty.translate("a", .english, .russian, .deepl)
        }
        await #expect(throws: TranslationProviderMissingError(provider: .azure)) {
            for try await _ in empty.prepare(.english, .russian, .azure) {}
        }
        #expect(TranslateTextUseCase.message(of: TranslationProviderMissingError(provider: .deepl)) == "DEEPL is missing")
    }

    @Test("prepare, readiness, the count and clearing go to the provider and the cache")
    func passThrough() async throws {
        var progress: [Float] = []
        for try await p in repo.prepare(.english, .russian, .bergamot) { progress.append(p) }
        #expect(progress == [0.5])

        bergamot.ready = false
        #expect(await repo.readiness(.english, .russian, .bergamot) == .missing)
        bergamot.ready = true
        #expect(await repo.readiness(.english, .russian, .bergamot) == .installed)

        _ = try await repo.translate("a", .english, .russian, .deepl)
        // The count's stream never ends by itself (as Data's): its first value is the count now.
        var counts = repo.cachedCount().makeAsyncIterator()
        #expect(await counts.next() == 1)
        await repo.clearCache()
        #expect(cache.rows.isEmpty)
    }
}
