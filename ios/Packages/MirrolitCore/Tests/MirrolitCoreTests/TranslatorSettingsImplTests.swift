import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// `TranslatorSettingsImplTest.kt`: the cases that survive "Differs from Android" 3 under their
/// Kotlin names (ML Kit's stand-in for "some other provider" is Quick Translate), plus the iOS rules:
/// clearing the current provider removes the choice, an unknown stored name is no choice, and
/// `configUpdates()`.
@Suite struct TranslatorSettingsImplTests {
    private let log = WriteLog()
    private let keys: FakeKeyStore
    private let endpoints: FakeEndpointStore
    private let usage: FakeUsageStats

    init() {
        keys = FakeKeyStore(log: log)
        endpoints = FakeEndpointStore(log: log)
        usage = FakeUsageStats(log: log)
    }

    private func settings(
        _ prefs: FakeReadingPreferences,
        providers: [TranslationProvider: any TranslationProviderApi]? = nil
    ) -> TranslatorSettingsImpl {
        TranslatorSettingsImpl(
            keys: keys, endpoints: endpoints, usage: usage, prefs: prefs,
            providers: providers ?? Dictionary(uniqueKeysWithValues: TranslationProvider.allCases.map {
                ($0, KeyedProviderApi(id: $0, keys: keys) as any TranslationProviderApi)
            })
        )
    }

    /// Settings over prefs that store `current` as the reader's choice; prefs writes go to `log`.
    private func newSettings(_ current: TranslationProvider) -> (FakeReadingPreferences, TranslatorSettingsImpl) {
        let prefs = FakeReadingPreferences(translatorName: current.rawValue, translatorLog: log)
        return (prefs, settings(prefs))
    }

    // ── Default translator: Offline HQ, always ──

    @Test("a reader who never chose a translator gets Offline HQ")
    func neverChoseGetsOfflineHQ() async {
        let prefs = FakeReadingPreferences(translatorLog: log)
        let settings = settings(prefs)
        #expect(settings.config.current == .bergamot)
        #expect(settings.config.configs.count == TranslationProvider.allCases.count, "built in init, not empty")
        #expect(settings.config.usage.count == TranslationProvider.allCases.count, "built in init, not empty")
        await settings.refresh()
        #expect(settings.config.current == .bergamot)
        #expect(prefs.translatorName == nil, "the default is never persisted")
    }

    @Test("an unknown stored name reads as Offline HQ and is left alone until a choice is made")
    func unknownStoredName() async {
        let prefs = FakeReadingPreferences(translatorName: "LIBRE_TRANSLATE", translatorLog: log)
        let settings = settings(prefs)
        #expect(settings.config.current == .bergamot)

        await settings.refresh()
        await settings.select(.bergamot)
        await settings.clear(.bergamot)
        await settings.clear(.deepl)

        #expect(settings.config.current == .bergamot)
        #expect(prefs.translatorName == "LIBRE_TRANSLATE")

        await settings.select(.deepl)

        #expect(prefs.translatorName == "DEEPL")
        #expect(settings.config.current == .deepl)
    }

    // ── Writes ──

    @Test("saveKey writes the key before selecting the provider")
    func saveKeyOrder() async {
        let (_, settings) = newSettings(.quickTranslate)

        await settings.saveKey(.deepl, key: "k", secondary: nil)

        #expect(log.entries == ["setKey DEEPL", "select DEEPL"])
        #expect(settings.config.current == .deepl)
        #expect(settings.config.configs[.deepl]?.configured == true)
    }

    @Test("saveKey with no key keeps the stored key")
    func saveKeyWithoutKey() async {
        keys[.azure] = "a"
        let (prefs, settings) = newSettings(.quickTranslate)

        await settings.saveKey(.azure, key: nil, secondary: "westeurope")

        #expect(log.entries == ["setSecondary AZURE", "select AZURE"])
        #expect(keys[.azure] == "a")
        #expect(prefs.translatorName == "AZURE")
        #expect(settings.config.configs[.azure] == ProviderConfig(configured: true, secondaryValue: "westeurope"))
    }

    /// Question 4 (2026-12-11): a key provider is never saved, nor selected, without a key.
    @Test("saveKey with no key and none stored writes nothing and selects nothing", arguments: [
        TranslationProvider.azure, .deepl, .googleCloud,
    ])
    func saveKeyWithoutAnyKey(_ p: TranslationProvider) async {
        let (prefs, settings) = newSettings(.quickTranslate)

        await settings.saveKey(p, key: nil, secondary: "westeurope")

        #expect(log.entries.isEmpty)
        #expect(prefs.translatorName == "QUICK_TRANSLATE")
        #expect(settings.config.current == .quickTranslate)
        #expect(endpoints[p] == nil)
    }

    @Test("a secondary value is stored only for a provider that has one")
    func secondaryOnlyWithLabel() async {
        let (_, settings) = newSettings(.quickTranslate)

        await settings.saveKey(.deepl, key: "k", secondary: "westeurope")

        #expect(log.entries == ["setKey DEEPL", "select DEEPL"])
        #expect(endpoints[.deepl] == nil)
        #expect(settings.config.current == .deepl)
    }

    @Test("clearing the current provider removes the choice")
    func clearCurrentRemovesChoice() async {
        keys[.deepl] = "k"
        let (prefs, settings) = newSettings(.deepl)

        await settings.clear(.deepl)

        #expect(log.entries == ["setKey DEEPL", "clear provider"])
        #expect(prefs.translatorName == nil)
        #expect(settings.config.current == .bergamot)
        #expect(settings.config.configs[.deepl]?.configured == false)
    }

    @Test("clearing another provider leaves the current one alone")
    func clearOther() async {
        keys[.deepl] = "k"
        keys[.azure] = "a"
        let (prefs, settings) = newSettings(.deepl)

        await settings.clear(.azure)

        #expect(prefs.translatorName == "DEEPL")
        #expect(settings.config.current == .deepl)
        #expect(settings.config.configs[.deepl]?.configured == true)
        #expect(settings.config.configs[.azure]?.configured == false)
    }

    /// Azure's region is not what makes it configured (its key is), and a reader re-entering a key
    /// for a `westeurope` resource must not find the region silently back at "global".
    @Test("clearing Azure keeps its region")
    func clearAzureKeepsRegion() async {
        keys[.azure] = "a"
        endpoints[.azure] = "westeurope"
        let (_, settings) = newSettings(.quickTranslate)

        await settings.clear(.azure)

        #expect(settings.config.configs[.azure]?.configured == false)
        #expect(settings.config.configs[.azure]?.secondaryValue == "westeurope")
    }

    @Test("selecting the current provider writes nothing")
    func selectCurrentWritesNothing() async {
        let (_, settings) = newSettings(.deepl)

        await settings.select(.deepl)

        #expect(log.entries.isEmpty)
        #expect(settings.config.current == .deepl)
    }

    @Test("selecting the default writes nothing, so it stays a non-choice")
    func selectDefaultWritesNothing() async {
        let prefs = FakeReadingPreferences(translatorLog: log)
        let settings = settings(prefs)

        await settings.select(.bergamot)

        #expect(log.entries.isEmpty)
        #expect(prefs.translatorName == nil)
        #expect(settings.config.current == .bergamot)
    }

    // ── config ──

    @Test("config reflects the stores after every command")
    func configReflectsStores() async {
        usage[.deepl] = 500
        let (_, settings) = newSettings(.quickTranslate)
        await settings.refresh()
        #expect(settings.config.usage[.deepl]?.charactersThisMonth == 500)

        await settings.resetUsage(.deepl)
        #expect(settings.config.usage[.deepl]?.charactersThisMonth == 0)

        keys[.deepl] = "set behind the module's back"
        await settings.refresh()
        #expect(settings.config.configs[.deepl]?.configured == true)
    }

    @Test("a provider missing from the registry is configured exactly when it is free")
    func missingProviderConfigured() {
        keys[.deepl] = "k"
        let settings = settings(FakeReadingPreferences(), providers: [:])
        for p in TranslationProvider.allCases {
            #expect(settings.config.configs[p]?.configured == (p.category == .free), "\(p)")
        }
    }

    /// A race without the lock is rare per burst, so the burst is repeated on fresh state and
    /// checked after each round.
    @Test("parallel commands leave config describing the selected provider")
    func parallelCommands() async {
        for round in 0..<50 {
            keys[.googleCloud] = nil
            let prefs = FakeReadingPreferences(translatorName: TranslationProvider.quickTranslate.rawValue)
            let settings = settings(prefs)

            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<20 {
                    group.addTask { await settings.select(.deepl) }
                    group.addTask { await settings.select(.azure) }
                    group.addTask { await settings.saveKey(.googleCloud, key: "k", secondary: nil) }
                }
            }

            let config = settings.config
            #expect(prefs.getTranslatorProvider() == config.current, "round \(round)")
            for p in TranslationProvider.allCases {
                #expect(
                    config.configs[p]?.configured == (!p.requiresApiKey || keys[p] != nil),
                    "round \(round): \(p) configured"
                )
            }
        }
    }

    // ── configUpdates (time-limited: a value that never comes would otherwise hang the run) ──

    @Test("configUpdates yields the current value first, then every change", .timeLimit(.minutes(1)))
    func configUpdatesOrder() async {
        let (_, settings) = newSettings(.quickTranslate)
        var updates = settings.configUpdates().makeAsyncIterator()

        #expect(await updates.next()?.current == .quickTranslate)
        await settings.select(.deepl)
        #expect(await updates.next()?.current == .deepl)
        usage[.deepl] = 7
        await settings.refresh()
        #expect(await updates.next()?.usage[.deepl]?.charactersThisMonth == 7)
    }

    @Test("a consumer that falls behind sees only the latest value", .timeLimit(.minutes(1)))
    func slowConsumerSeesLatest() async {
        let (_, settings) = newSettings(.quickTranslate)
        var updates = settings.configUpdates().makeAsyncIterator()

        await settings.select(.deepl)
        await settings.select(.azure)

        #expect(await updates.next()?.current == .azure)
    }

    @Test("each consumer gets its own stream, and one that stops is not kept", .timeLimit(.minutes(1)))
    func stoppedConsumerNotKept() async {
        let (_, settings) = newSettings(.quickTranslate)

        // Child tasks (not `Task {}`): when the time limit cancels the test, they end too.
        @Sendable func firstDeepL() async -> TranslationProvider? {
            for await config in settings.configUpdates() where config.current == .deepl { return config.current }
            return nil
        }
        async let first = firstDeepL()
        async let second = firstDeepL()
        while settings.subscriberCount < 2, !Task.isCancelled { await Task.yield() }
        await settings.select(.deepl)
        #expect(await first == .deepl)
        #expect(await second == .deepl)
        #expect(settings.subscriberCount == 0, "returning from the loop dropped both streams")

        let cancelled = Task { for await _ in settings.configUpdates() {} }
        while settings.subscriberCount < 1, !Task.isCancelled { await Task.yield() }
        cancelled.cancel()
        await cancelled.value
        #expect(settings.subscriberCount == 0, "a cancelled consumer is forgotten")
    }
}
