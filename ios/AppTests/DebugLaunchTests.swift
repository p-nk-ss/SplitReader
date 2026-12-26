#if DEBUG
import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import MirrolitData
import Testing
@testable import Mirrolit

/// The debug builds' launch arguments (the UI smoke test's and the screenshots' way in).
struct DebugLaunchTests {
    @Test("no arguments: nothing erased, nothing imported, the production translators")
    func none() {
        let launch = DebugLaunch(arguments: ["/path/Mirrolit"])
        #expect(!launch.freshData)
        #expect(launch.imports.isEmpty)
        #expect(!launch.translators)
        #expect(launch.translatorBackends() == nil)
    }

    @Test("-debugImport takes comma-separated paths, -debugFreshData stands alone")
    func both() {
        let launch = DebugLaunch(arguments: [
            "/path/Mirrolit", "-debugFreshData", "-debugImport", "/books/a book.epub,/books/b.fb2",
        ])
        #expect(launch.freshData)
        #expect(launch.imports == [URL(fileURLWithPath: "/books/a book.epub"), URL(fileURLWithPath: "/books/b.fb2")])
    }

    @Test("-debugTtsRate sets the stored speech rate, clamped through SpeechTuning; absent, not a number or not finite: untouched")
    func ttsRate() {
        /// The stored rate after the launch, from 1.5 (not the default, so "untouched" and "reset" differ).
        func applied(_ arguments: [String]) -> Float {
            let preferences = FakeReadingPreferences()
            preferences.saveTtsRate(1.5)
            DebugLaunch(arguments: ["/path/Mirrolit"] + arguments).applyTtsRate(to: preferences)
            return preferences.getTtsRate()
        }
        #expect(DebugLaunch(arguments: ["/path/Mirrolit", "-debugTtsRate", "2.0"]).ttsRate == 2.0)
        #expect(applied(["-debugTtsRate", "2.0"]) == 2.0)
        #expect(applied(["-debugTtsRate", "1.25"]) == 1.25)
        #expect(applied(["-debugTtsRate", "9"]) == ReadingDefaults.TTS_RATE_RANGE.upperBound)
        #expect(applied(["-debugTtsRate", "0.1"]) == ReadingDefaults.TTS_RATE_RANGE.lowerBound)
        for ignored in ["fast", "nan", "inf", "-inf"] {
            #expect(applied(["-debugTtsRate", ignored]) == 1.5, "\(ignored)")
            #expect(DebugLaunch(arguments: ["/path/Mirrolit", "-debugTtsRate", ignored]).ttsRate == nil, "\(ignored)")
        }
        #expect(applied([]) == 1.5)
        #expect(DebugLaunch(arguments: ["/path/Mirrolit"]).ttsRate == nil)
    }

    @Test("-debugImport without a value imports nothing")
    func importWithoutValue() {
        #expect(DebugLaunch(arguments: ["/path/Mirrolit", "-debugImport"]).imports.isEmpty)
        #expect(DebugLaunch(arguments: ["/path/Mirrolit", "-debugImport", ""]).imports.isEmpty)
    }

    @Test("-debugTranslators: the debug transport and System backend, the keys in memory and never the Keychain")
    func translators() throws {
        let launch = DebugLaunch(arguments: ["/path/Mirrolit", "-debugFreshData", "-debugTranslators"])
        #expect(launch.translators)
        let backends = try #require(launch.translatorBackends())
        #expect(backends.transport is DebugTranslationTransport)
        #expect(backends.systemBackend is DebugSystemBackend)
        #expect(backends.keyItems is DebugKeychainItems)
        #expect(!(backends.keyItems is SecItemKeychain))
    }

    @Test("-debugTranslators' items keep each service's accounts apart, delete one or all of a service")
    func debugItems() throws {
        let items = DebugKeychainItems()
        #expect(try items.read(service: "s", account: "a") == nil)
        try items.write(service: "s", account: "a", Data("one".utf8))
        try items.write(service: "s", account: "b", Data("two".utf8))
        try items.write(service: "other", account: "a", Data("kept".utf8))
        try items.write(service: "s", account: "a", Data("three".utf8))
        #expect(try items.read(service: "s", account: "a") == Data("three".utf8))
        #expect(try items.read(service: "s", account: "b") == Data("two".utf8))
        try items.delete(service: "s", account: "b")
        #expect(try items.read(service: "s", account: "b") == nil)
        try items.delete(service: "s", account: "missing")
        try items.deleteAll(service: "s")
        #expect(try items.read(service: "s", account: "a") == nil)
        #expect(try items.read(service: "other", account: "a") == Data("kept".utf8))
        try items.deleteAll(service: "none")
    }

    @Test("production (no -debugTranslators): the network transport, the real Keychain, Apple's translation")
    func production() {
        let backends = TranslatorBackends.production()
        #expect(backends.transport is URLSessionTransport)
        #expect(backends.keyItems is SecItemKeychain)
        #expect(backends.systemBackend is AppleTranslationBackend)
    }

    @Test("-debugFreshData empties every suite the container opens, the keys-check one included (so the keys go too)")
    func freshDataSuites() {
        #expect(Set(DebugLaunch.erasedSuites) == [
            ReadingProgressManager.suiteName, EntitlementRepositoryImpl.suiteName,
            TranslationComposition.usageSuiteName, TranslationComposition.endpointsSuiteName,
            TranslationComposition.keysCheckSuiteName, CatalogDownloadsStore.suiteName,
        ])
    }

    @Test("-debugSpeech stands alone: speech, no code without a voice")
    func speech() {
        let launch = DebugLaunch(arguments: ["/path/Mirrolit", "-debugSpeech"])
        #expect(launch.speech)
        #expect(launch.speechNoVoice.isEmpty)
    }

    @Test("-debugSpeechNoVoice takes comma-separated codes")
    func speechNoVoice() {
        let launch = DebugLaunch(arguments: ["/path/Mirrolit", "-debugSpeech", "-debugSpeechNoVoice", "de,la"])
        #expect(launch.speechNoVoice == ["de", "la"])
    }

    @Test("-debugSessionHeadStart takes seconds; not a number, negative, NaN, no value or absent is none")
    func sessionHeadStart() {
        func launch(_ arguments: [String]) -> DebugLaunch { DebugLaunch(arguments: ["/path/Mirrolit"] + arguments) }
        #expect(launch(["-debugSessionHeadStart", "300"]).sessionHeadStart == .seconds(300))
        for bad in [["-debugSessionHeadStart", "abc"], ["-debugSessionHeadStart", "-1"], ["-debugSessionHeadStart", "nan"],
                    ["-debugSessionHeadStart"], ["-debugSessionHeadStart", ""]] {
            #expect(launch(bad).sessionHeadStart == nil, "\(bad)")
        }
        #expect(launch([]).sessionHeadStart == nil)
    }

    @Test("without -debugSpeech: no debug synthesizer (the system's)")
    @MainActor
    func noSpeech() {
        let launch = DebugLaunch(arguments: ["/path/Mirrolit", "-debugSpeechNoVoice", "de"])
        #expect(!launch.speech)
        #expect(launch.speechSynthesizer(preferences: ReadingProgressManager(store: InMemoryKeyValueStore())) == nil)
    }
}

/// `-debugTranslators`' doubles, driven through the real engines (their parsing runs).
struct DebugTranslatorsTests {
    private let transport = DebugTranslationTransport()

    private struct Keys: TranslatorKeyStore {
        let key: String
        func getKey(_ p: TranslationProvider) -> String? { key }
        func setKey(_ p: TranslationProvider, _ value: String?) {}
    }

    private struct Region: TranslatorEndpointStore {
        func getSecondary(_ p: TranslationProvider) -> String { p == .azure ? "westeurope" : "" }
        func setSecondary(_ p: TranslationProvider, _ value: String?) {}
    }

    private func engines(key: String) -> [any TranslationProviderApi] {
        [
            QuickTranslateProvider(transport: transport),
            GoogleCloudTranslationProvider(transport: transport, keys: Keys(key: key)),
            DeepLTranslationProvider(transport: transport, keys: Keys(key: key)),
            DeepLTranslationProvider(transport: transport, keys: Keys(key: key + ":fx")),
            AzureTranslationProvider(transport: transport, keys: Keys(key: key), endpoints: Region()),
        ]
    }

    @Test("every online engine reads its own answer: [<PROVIDER>] and the text, special characters kept")
    func answers() async throws {
        let text = "Tom & Jerry: 1+1=2 — \"ok\"?"
        for engine in engines(key: "good") {
            #expect(try await engine.translate(text, .english, .german) == "[\(engine.id.rawValue)] \(text)")
        }
    }

    @Test("the key bad is refused with a 401 by every key engine")
    func badKey() async {
        let keys = Keys(key: "bad")
        let engines: [any TranslationProviderApi] = [
            GoogleCloudTranslationProvider(transport: transport, keys: keys),
            DeepLTranslationProvider(transport: transport, keys: keys),
            AzureTranslationProvider(transport: transport, keys: keys, endpoints: Region()),
        ]
        for engine in engines {
            await #expect(throws: TranslationHTTPError(status: 401, reason: "Unauthorized"), "\(engine.id)") {
                try await engine.translate("Hi.", .english, .german)
            }
        }
    }

    @Test("an unknown host fails as an unreachable one")
    func unknownHost() async {
        await #expect(throws: URLError.self) {
            try await transport.send(URLRequest(url: URL(string: "https://example.test/x")!))
        }
    }

    @Test("the System double: en, de, ru; supported until installed, then [SYSTEM]; other pairs unsupported")
    func system() async throws {
        let downloads = DebugSystemDownloads()
        let backend = DebugSystemBackend(downloads: downloads)
        #expect(await backend.supportedLanguages() == [.english, .german, .russian])
        #expect(await backend.status(.english, .german) == .supported)
        #expect(await backend.status(.german, .russian) == .supported)
        #expect(await backend.status(.english, .french) == .unsupported)
        #expect(await backend.status(.english, .english) == .unsupported)
        await #expect(throws: SystemLanguagesNotInstalledError(source: .english, target: .german)) {
            try await backend.translate("Hi.", .english, .german)
        }

        downloads.markInstalled(source: .english, target: .german)

        #expect(await backend.status(.english, .german) == .installed)
        #expect(await backend.status(.german, .english) == .installed)
        #expect(await backend.status(.english, .russian) == .supported)
        #expect(try await backend.translate("Hi.", .english, .german) == "[SYSTEM] Hi.")
        await #expect(throws: SystemTranslationUnavailableError()) {
            try await backend.translate("Hi.", .english, .french)
        }
        #expect(DebugSystemBackend().downloads === DebugSystemDownloads.shared)
    }
}
#endif
