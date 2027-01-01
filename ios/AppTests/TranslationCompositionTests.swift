#if DEBUG
import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import MirrolitData
import Synchronization
import Testing
import UIKit
@testable import Mirrolit

/// The app's translation wiring over a temp folder: the real store, engine, repository and GRDB
/// cache, packs served by `DebugPackFetcher` from a local folder, a fake library and detector, a
/// private notification center. No network.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TranslationCompositionTests {
    struct Rig {
        let composition: TranslationComposition
        let bridge: EchoBridge
        let detector: CountingDetector
        /// Background work ("begin …" / "end …" / "threw …", or the host's "begin …") and fetches,
        /// in order.
        let log: EventLog
        /// The fake system, when the rig runs the app's own `ApplicationBackgroundWork`.
        let host: FakeHost?
        let bergamotDir: URL
        let transport: RecordingTransport
        let keyItems: FakeKeychainItems
        let system: FakeSystemBackend
        /// Every suite store the composition was given, by name.
        let suites: SuiteStores
        /// The store under the preferences the settings write the choice to.
        let preferencesStore: InMemoryKeyValueStore
    }

    struct Options {
        /// false: no Bergamot library (as on macOS), so Offline HQ is not configured.
        var library = true
        /// true: `ApplicationBackgroundWork` over a `FakeHost`; false: `RecordingBackgroundWork`.
        var appBackground = false
        var beforeModel: AsyncGate?
        var afterModelChunk: AsyncGate?
        /// The Keychain; a fresh one by default.
        var keyItems = FakeKeychainItems()
        /// The suites; fresh ones by default (pass the same to play a second launch).
        var suites = SuiteStores()
        /// Shared by the Keychain and the System backend: the order they were asked in.
        var order = EventLog()
    }

    private func withRig(_ options: Options = Options(), _ body: (Rig) async throws -> Void) async throws {
        try await withTempRoot { root in
            let (folder, manifest) = try TestPacks.write(in: root)
            let paths = AppPaths(
                filesDir: root.appendingPathComponent("files", isDirectory: true),
                cacheDir: root.appendingPathComponent("cache", isDirectory: true))
            try FileManager.default.createDirectory(at: paths.filesDir, withIntermediateDirectories: true)
            let database = try AppDatabase(path: paths.databaseFile)
            let log = EventLog()
            let bridge = EchoBridge()
            let detector = CountingDetector()
            let host = options.appBackground ? FakeHost(log: log) : nil
            let background: any BackgroundWork = host.map { host in ApplicationBackgroundWork(host: { host }) }
                ?? RecordingBackgroundWork(log: log)
            let fetcher = RecordingFetcher(
                wrapped: DebugPackFetcher(folder: folder), log: log,
                beforeModel: options.beforeModel, afterModelChunk: options.afterModelChunk)
            let transport = RecordingTransport()
            let system = FakeSystemBackend(log: options.order)
            let suites = options.suites
            let preferencesStore = InMemoryKeyValueStore()
            let composition = TranslationComposition(
                paths: paths, database: database,
                preferences: ReadingProgressManager(store: preferencesStore),
                stores: { suites.store($0) }, crashReporter: FakeCrashReporter(),
                manifest: manifest, prefixDirectory: try TranslationAssets.bundled().prefixDirectory,
                fetcher: fetcher, background: background, transport: transport, keyItems: options.keyItems,
                systemBackend: system, bridge: options.library ? bridge : nil,
                detector: detector, notifications: NotificationCenter())
            try await body(Rig(
                composition: composition, bridge: bridge, detector: detector, log: log, host: host,
                bergamotDir: paths.bergamotDir, transport: transport, keyItems: options.keyItems, system: system,
                suites: suites, preferencesStore: preferencesStore))
        }
    }

    /// The paragraphs a use case translated en→de, by index.
    private func translate(_ useCase: TranslateTextUseCase, _ paragraphs: [String]) async -> [Int: String] {
        var texts: [Int: String] = [:]
        for await state in useCase(paragraphs: paragraphs, sourceLanguage: .english, targetLanguage: .german, provider: .bergamot) {
            if case .partial(let index, let text, _) = state { texts[index] = text }
            if case .error(let message, _, _, _) = state { Issue.record("error: \(message)") }
        }
        return texts
    }

    /// The log's background-work entries (begin, end, threw).
    private func work(_ log: EventLog) -> [String] {
        log.all.filter { $0.hasPrefix("begin ") || $0.hasPrefix("end ") || $0.hasPrefix("threw ") }
    }

    @Test("a reader's engine translates a paragraph en→de: the pack downloaded from the local folder, no network")
    func translatesAParagraph() async throws {
        try await withRig { rig in
            let (engine, _) = rig.composition.makeEngine()
            let book = Book(title: "T", author: "A", chapters: [Chapter(index: 0, title: "C", paragraphs: ["Hello there."])], filePath: "b")
            await engine.open(book: book, source: .english, target: .german, provider: .bergamot, paneVisible: true)
            await engine.viewport(start: .START, end: .START)
            var translated: String?
            for await update in engine.updates() {
                if case .error(let message, _, _, _) = update.state { Issue.record("error: \(message)"); break }
                if let text = update.translations[0]?.first, !text.isEmpty { translated = text; break }
            }
            await engine.shutdown()
            #expect(translated == "[en-de]Hello there.")
            #expect(rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
            #expect(rig.bridge.loads == 1)
        }
    }

    @Test("two engines share the store, the library engine and the repository, but not ParagraphLanguage")
    func enginesShareAllButParagraphLanguage() async throws {
        try await withRig { rig in
            // Long enough (60+ letters) for ParagraphLanguage to ask the detector.
            let paragraph = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 3)
            let first = rig.composition.makeEngine().useCase
            let second = rig.composition.makeEngine().useCase

            #expect(await translate(first, [paragraph]) == [0: "[en-de]\(paragraph)"])
            let asked = rig.detector.calls
            let fetches = rig.log.all.filter { $0.hasPrefix("fetch") }.count
            #expect(asked > 0)
            #expect(rig.bridge.translates > 0)
            let translates = rig.bridge.translates

            // The first engine remembers its detector answer.
            #expect(await translate(first, [paragraph]) == [0: "[en-de]\(paragraph)"])
            #expect(rig.detector.calls == asked)

            // The second asks the detector again (its own ParagraphLanguage), but is served by the
            // shared cache (no translate), the installed pack (no fetch) and the loaded model (no load).
            #expect(await translate(second, [paragraph]) == [0: "[en-de]\(paragraph)"])
            #expect(rig.detector.calls == 2 * asked)
            #expect(rig.bridge.translates == translates)
            #expect(rig.log.all.filter { $0.hasPrefix("fetch") }.count == fetches)
            #expect(rig.bridge.loads == 1)

            // A paragraph not in the cache: the second reader's translation runs on the model the
            // first one loaded (one library engine), not a second load.
            #expect(await translate(second, ["Good night."]) == [0: "[en-de]Good night."])
            #expect(rig.bridge.translates > translates)
            #expect(rig.bridge.loads == 1)
        }
    }

    @Test("a reader's first segment downloads its pack inside background work; an installed pair begins none")
    func segmentDownloadsInsideBackgroundWork() async throws {
        try await withRig { rig in
            let useCase = rig.composition.makeEngine().useCase
            #expect(await translate(useCase, ["Hello."]) == [0: "[en-de]Hello."])
            let log = rig.log.all
            #expect(work(rig.log) == ["begin Offline HQ en→de", "end Offline HQ en→de"])
            let begin = try #require(log.firstIndex(of: "begin Offline HQ en→de"))
            let end = try #require(log.firstIndex(of: "end Offline HQ en→de"))
            let fetches = log.indices.filter { log[$0].hasPrefix("fetch ") }
            #expect(!fetches.isEmpty && fetches.allSatisfy { $0 > begin && $0 < end }, "\(log)")

            #expect(await translate(useCase, ["Good night."]) == [0: "[en-de]Good night."])
            #expect(work(rig.log) == ["begin Offline HQ en→de", "end Offline HQ en→de"], "no background work for an installed pack")
        }
    }

    @Test("a damaged pack is downloaded again inside background work, its progress shown, then translated")
    func repairInsideBackgroundWork() async throws {
        try await withRig { rig in
            for try await _ in rig.composition.download(.english, .german, provider: .bergamot) {}
            let model = rig.composition.offlineHQ.store.packDir(TestPacks.enDe).appendingPathComponent("model.bin")
            try Data("damaged".utf8).write(to: model)
            let useCase = rig.composition.makeEngine().useCase

            var states: [TranslationState] = []
            for await state in useCase(paragraphs: ["Hello."], sourceLanguage: .english, targetLanguage: .german, provider: .bergamot) {
                states.append(state)
            }

            #expect(states.last == .partial(index: 0, text: "[en-de]Hello.", note: nil), "\(states)")
            let repair = states.drop { $0 != .downloadingModel(1) }.dropFirst()
            #expect(repair.first == .fetchingModel(nil), "the repair starts its own prepare, as a fetch: \(states)")
            #expect(repair.contains { if case .fetchingModel(let p?) = $0 { p < 1 } else { false } }, "with its progress: \(states)")
            #expect(work(rig.log) == ["begin Offline HQ en→de", "end Offline HQ en→de",
                                      "begin Offline HQ en→de", "end Offline HQ en→de"])
        }
    }

    @Test("download runs inside background work; its progress reaches 1")
    func downloadInsideBackgroundWork() async throws {
        try await withRig { rig in
            var progress: [Float] = []
            for try await value in rig.composition.download(.english, .german, provider: .bergamot) { progress.append(value) }

            #expect(progress.last == 1)
            let log = rig.log.all
            #expect(log.first == "begin Offline HQ en→de")
            #expect(log.last == "end Offline HQ en→de")
            #expect(log.dropFirst().dropLast().allSatisfy { $0.hasPrefix("fetch ") || $0.hasPrefix("chunk ") } && log.count > 2, "\(log)")
            #expect(rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
        }
    }

    @Test("a pivot downloads both legs inside one piece of background work")
    func pivotInOneBackgroundWork() async throws {
        try await withRig { rig in
            for try await _ in rig.composition.download(.german, .french, provider: .bergamot) {}
            #expect(work(rig.log) == ["begin Offline HQ de→fr", "end Offline HQ de→fr"])
            #expect(rig.log.all.contains("fetch model.deen.intgemm.alphas.bin.gz"))
            #expect(rig.log.all.contains("fetch model.enfr.intgemm.alphas.bin.gz"))
            #expect(rig.composition.offlineHQ.store.isInstalled(TestPacks.deEn))
            #expect(rig.composition.offlineHQ.store.isInstalled(TestPacks.enFr))
        }
    }

    @Test("download and a segment asking for one pair at once each begin background work; the pack downloads once")
    func concurrentAsksDownloadOnce() async throws {
        let gate = AsyncGate()
        try await withRig(Options(beforeModel: gate)) { rig in
            let download = Task { for try await _ in rig.composition.download(.english, .german, provider: .bergamot) {} }
            let useCase = rig.composition.makeEngine().useCase
            let segment = Task { await translate(useCase, ["Hello."]) }
            await eventually { work(rig.log).filter { $0 == "begin Offline HQ en→de" }.count == 2 }
            gate.open()

            try await download.value
            #expect(await segment.value == [0: "[en-de]Hello."])
            #expect(rig.log.all.filter { $0.hasPrefix("fetch model.") }.count == 1)
            #expect(work(rig.log).filter { $0 == "end Offline HQ en→de" }.count == 2)
        }
    }

    @Test("the system's time running out ends a download with the system's cut; the .part stays and resumes")
    func expiryIsACut() async throws {
        let gate = AsyncGate()
        try await withRig(Options(appBackground: true, afterModelChunk: gate)) { rig in
            let host = try #require(rig.host)
            let consumer = Task { () -> (any Error)? in
                do {
                    for try await _ in rig.composition.download(.english, .german, provider: .bergamot) {}
                    return nil
                } catch {
                    return error
                }
            }
            await eventually { rig.log.all.contains { $0.hasPrefix("chunk model.") } && host.expirations.count == 1 }
            guard let expire = host.expirations.first else {
                consumer.cancel()
                gate.open()
                Issue.record("the download began no background task")
                return
            }
            expire()

            let error = await consumer.value
            #expect(error is BackgroundWorkCutError, "\(String(describing: error))")
            #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
            #expect(!rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
            #expect(!partFiles(in: rig.bergamotDir).isEmpty, "the .part stays for the resume")

            gate.open()
            for try await _ in rig.composition.download(.english, .german, provider: .bergamot) {}
            #expect(rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
        }
    }

    @Test("a failed download ends its background work and reaches the caller as an error")
    func failedDownloadPropagates() async throws {
        try await withRig { rig in
            var failure: (any Error)?
            do {
                for try await _ in rig.composition.download(.english, .italian, provider: .bergamot) {}
            } catch {
                failure = error
            }
            #expect(failure is OfflinePackDownloadError, "\(String(describing: failure))")
            #expect(work(rig.log) == ["begin Offline HQ en→it", "threw Offline HQ en→it"])
        }
    }

    @Test("a memory warning on the composition's center unloads every model; once the composition is gone it no longer listens")
    func memoryWarning() async throws {
        try await withTempRoot { root in
            let (folder, manifest) = try TestPacks.write(in: root)
            let paths = AppPaths(
                filesDir: root.appendingPathComponent("files", isDirectory: true),
                cacheDir: root.appendingPathComponent("cache", isDirectory: true))
            try FileManager.default.createDirectory(at: paths.filesDir, withIntermediateDirectories: true)
            // A private center: a warning posted here reaches no other composition (nor the host app's).
            let center = NotificationCenter()
            var composition: TranslationComposition? = TranslationComposition(
                paths: paths, database: try AppDatabase(path: paths.databaseFile),
                preferences: ReadingProgressManager(store: InMemoryKeyValueStore()),
                stores: { _ in InMemoryKeyValueStore() }, crashReporter: FakeCrashReporter(),
                manifest: manifest, prefixDirectory: try TranslationAssets.bundled().prefixDirectory,
                fetcher: DebugPackFetcher(folder: folder), background: RecordingBackgroundWork(log: EventLog()),
                transport: RecordingTransport(), keyItems: FakeKeychainItems(), systemBackend: FakeSystemBackend(),
                bridge: EchoBridge(), detector: CountingDetector(), notifications: center)
            let engine = composition!.offlineHQ.engine
            let provider = composition!.offlineHQ.provider
            weak let released = composition

            for try await _ in provider.prepare(.english, .german) {}  // translate never downloads
            _ = try await provider.translate("Hello.", .english, .german)
            #expect(await engine.loadedKeys == ["en-de"])
            center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            await eventually { await engine.loadedKeys.isEmpty }

            _ = try await provider.translate("Hello.", .english, .german)
            composition = nil
            #expect(released == nil)
            center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            // No signal: an observer left behind would unload from a task of its own, which nothing
            // orders against this check (seam: a count of the composition's live observers).
            await settle()
            #expect(await engine.loadedKeys == ["en-de"])
        }
    }

    @Test("the settings start on Offline HQ and judge it by the composition's own provider")
    func settings() async throws {
        try await withRig { rig in
            let settings = await rig.composition.settings
            #expect(settings.config.current == .bergamot)
            #expect(settings.config.configs[.bergamot]?.configured == true)
        }
        try await withRig(Options(library: false)) { rig in
            #expect(await rig.composition.settings.config.configs[.bergamot]?.configured == false)
        }
    }

    // MARK: Every engine, the keys (Plan 2C Task 6)

    @Test("the repository and the settings share the six engines: each translates, each is judged by itself")
    func sixEngines() async throws {
        try await withRig { rig in
            let settings = await rig.composition.settings
            #expect(Set(settings.config.configs.keys) == Set(TranslationProvider.allCases))
            #expect(settings.config.configs.mapValues(\.configured) == [
                .bergamot: true, .system: true, .quickTranslate: true, .googleCloud: false, .deepl: false, .azure: false,
            ])
            await settings.saveKey(.googleCloud, key: "g-key", secondary: nil)
            await settings.saveKey(.deepl, key: "d-key:fx", secondary: nil)
            await settings.saveKey(.azure, key: "a-key", secondary: nil)
            #expect(settings.config.configs.values.allSatisfy { $0.configured })

            for try await _ in rig.composition.download(.english, .german, provider: .bergamot) {}
            rig.system.downloads.markInstalled(source: .english, target: .german)
            let repository = rig.composition.repository
            var answers: [TranslationProvider: String] = [:]
            for p in TranslationProvider.allCases {
                answers[p] = try await repository.translate("Hello.", .english, .german, p)
            }
            #expect(answers == [
                .bergamot: "[en-de]Hello.", .system: "[SYSTEM] Hello.", .quickTranslate: "[QUICK_TRANSLATE] Hello.",
                .googleCloud: "[GOOGLE_CLOUD] Hello.", .deepl: "[DEEPL] Hello.", .azure: "[AZURE] Hello.",
            ])
            // The four online engines went through the one transport the composition was given.
            #expect(Set(rig.transport.sent.compactMap { $0.url?.host() }) == [
                "translate.googleapis.com", "translation.googleapis.com", "api-free.deepl.com",
                "api.cognitive.microsofttranslator.com",
            ])
        }
    }

    @Test("a key saved through the settings is the key the engine sends, also when only the key store's memory holds it")
    func savedKeyIsSent() async throws {
        for refuses in [false, true] {
            try await withRig(Options(keyItems: FakeKeychainItems(refusesWrites: refuses))) { rig in
                let settings = await rig.composition.settings
                await settings.saveKey(.deepl, key: "d-secret", secondary: nil)
                await settings.saveKey(.azure, key: "a-secret", secondary: nil)
                await settings.saveKey(.googleCloud, key: "g-secret", secondary: nil)
                let repository = rig.composition.repository
                _ = try await repository.translate("One.", .english, .german, .deepl)
                _ = try await repository.translate("Two.", .english, .german, .azure)
                _ = try await repository.translate("Three.", .english, .german, .googleCloud)

                let sent = rig.transport.sent
                #expect(sent.count == 3)
                #expect(sent.first?.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key d-secret", "refuses: \(refuses)")
                #expect(sent.dropFirst().first?.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key") == "a-secret", "refuses: \(refuses)")
                #expect(sent.last?.value(forHTTPHeaderField: "X-goog-api-key") == "g-secret", "refuses: \(refuses)")
            }
        }
    }

    @Test("the settings are built after the earlier install's keys are removed and after System's refresh")
    func settingsAfterWipeAndRefresh() async throws {
        let order = EventLog()
        try await withRig(Options(keyItems: FakeKeychainItems(log: order), order: order)) { rig in
            let settings = await rig.composition.settings
            #expect(settings.config.configs[.system]?.configured == true, "System judged after its refresh")
            let log = order.all
            let wipe = try #require(log.firstIndex(of: "deleteAll \(KeychainKeyStore.service)"), "\(log)")
            let refresh = try #require(log.firstIndex(of: "languages"), "\(log)")
            let firstRead = try #require(log.firstIndex { $0.hasPrefix("read ") }, "\(log)")
            #expect(wipe < firstRead, "no key is read before the earlier install's are removed: \(log)")
            #expect(refresh < firstRead, "the settings are built after System's refresh: \(log)")
        }
    }

    @Test("a wipe the Keychain refuses leaves the flag unset; the settings still resolve; the next launch wipes and sets it")
    func failedWipeIsRetried() async throws {
        let items = FakeKeychainItems()
        let suites = SuiteStores()
        try items.write(service: KeychainKeyStore.service, account: "deepl_key", Data("left".utf8))
        items.refusesDeleteAll.withLock { $0 = true }
        try await withRig(Options(keyItems: items, suites: suites)) { rig in
            #expect(await rig.composition.settings.config.current == .bergamot)
            #expect(suites.store(TranslationComposition.keysCheckSuiteName).object(forKey: "keys_checked_v1") == nil)
        }
        items.refusesDeleteAll.withLock { $0 = false }
        try await withRig(Options(keyItems: items, suites: suites)) { rig in
            #expect(await rig.composition.settings.config.configs[.deepl]?.configured == false)
            #expect(items.value(service: KeychainKeyStore.service, account: "deepl_key") == nil)
            #expect(suites.store(TranslationComposition.keysCheckSuiteName).object(forKey: "keys_checked_v1") as? Bool == true)
        }
        try await withRig(Options(keyItems: items, suites: suites)) { rig in
            _ = await rig.composition.settings
        }
        #expect(items.log.all.filter { $0.hasPrefix("deleteAll") }.count == 2, "the refused one and the one that worked, no third")
    }

    @Test("the first launch of an install removes the keys an earlier install left; the next launch keeps them")
    func freshInstallWipesOnce() async throws {
        let items = FakeKeychainItems()
        let suites = SuiteStores()
        let left = Data("left-by-an-earlier-install".utf8)
        try items.write(service: KeychainKeyStore.service, account: "deepl_key", left)
        try await withRig(Options(keyItems: items, suites: suites)) { rig in
            #expect(await rig.composition.settings.config.configs[.deepl]?.configured == false)
            #expect(items.value(service: KeychainKeyStore.service, account: "deepl_key") == nil)
            #expect(suites.store(TranslationComposition.keysCheckSuiteName).object(forKey: "keys_checked_v1") as? Bool == true)
        }
        try items.write(service: KeychainKeyStore.service, account: "deepl_key", Data("kept".utf8))
        try await withRig(Options(keyItems: items, suites: suites)) { rig in
            #expect(await rig.composition.settings.config.configs[.deepl]?.configured == true)
            #expect(items.value(service: KeychainKeyStore.service, account: "deepl_key") == Data("kept".utf8))
        }
        #expect(items.log.all.filter { $0.hasPrefix("deleteAll") } == ["deleteAll \(KeychainKeyStore.service)"])
    }

    @Test("no key ever reaches UserDefaults: every store the composition was given, after a save, holds none")
    func noKeyInUserDefaults() async throws {
        let keys = ["g-UNIQUE-7f3a", "d-UNIQUE-7f3a:fx", "a-UNIQUE-7f3a"]
        try await withRig { rig in
            let settings = await rig.composition.settings
            await settings.saveKey(.googleCloud, key: keys[0], secondary: nil)
            await settings.saveKey(.deepl, key: keys[1], secondary: nil)
            await settings.saveKey(.azure, key: keys[2], secondary: "westeurope")
            _ = try await rig.composition.repository.translate("Hello.", .english, .german, .azure)

            var dump: [String] = []
            for (name, store) in rig.suites.all {
                for key in store.storedKeys { dump.append("\(name) \(key)=\(String(describing: store.object(forKey: key)!))") }
            }
            for key in rig.preferencesStore.storedKeys {
                dump.append("prefs \(key)=\(String(describing: rig.preferencesStore.object(forKey: key)!))")
            }
            dump.append(String(describing: UserDefaults.standard.dictionaryRepresentation()))
            #expect(dump.contains { $0.contains("westeurope") }, "the dump sees what the settings stored: \(dump)")
            #expect(!dump.contains { line in keys.contains { line.contains($0) } }, "\(dump)")
            #expect(rig.keyItems.value(service: KeychainKeyStore.service, account: "azure_key") == Data(keys[2].utf8))
        }
    }

    @Test("download for a provider without packs finishes at once: no request, no fetch, no background work")
    func downloadWithoutPacks() async throws {
        try await withRig { rig in
            for p in TranslationProvider.allCases where p != .bergamot {
                var progress: [Float] = []
                for try await value in rig.composition.download(.english, .german, provider: p) { progress.append(value) }
                #expect(progress.isEmpty, "\(p)")
            }
            #expect(rig.transport.sent.isEmpty)
            #expect(rig.log.all.isEmpty, "\(rig.log.all)")
            #expect(!rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
        }
    }

    @Test("deletePack removes an installed pack through Offline HQ and the installed list follows")
    func deletePack() async throws {
        try await withRig { rig in
            for try await _ in rig.composition.download(.english, .german, provider: .bergamot) {}
            _ = try await rig.composition.repository.translate("Hello.", .english, .german, .bergamot)
            #expect(await rig.composition.offlineHQ.engine.loadedKeys == ["en-de"])
            var updates = rig.composition.installedPacks.makeAsyncIterator()
            #expect(await updates.next()?.map(\.pair) == [TestPacks.enDe])

            await rig.composition.deletePack(TestPacks.enDe)

            #expect(!rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
            #expect(await rig.composition.offlineHQ.engine.loadedKeys.isEmpty, "the engine unloaded it first")
            #expect(await updates.next()?.isEmpty == true)
        }
    }

    @Test("the System provider's readiness is the one owner's: live, and a pair waited for stays missing while the system is silent")
    func systemLanguagesAreShared() async throws {
        try await withRig { rig in
            let composition = rig.composition
            _ = await composition.settings
            #expect(composition.systemProvider.supports(.english, .german))
            #expect(await composition.systemProvider.readiness(.english, .german) == .missing)
            #expect(await composition.systemProvider.readiness(.english, .french) == .unsupported)

            await composition.systemLanguages.sheetClosed(LanguagePair(.english, .german))
            rig.system.answer = .noAnswer
            #expect(await composition.systemProvider.readiness(.english, .german) == .missing, "another owner answers the provider")
            rig.system.answer = nil
            rig.system.downloads.markInstalled(source: .english, target: .german)
            #expect(await composition.systemProvider.readiness(.english, .german) == .installed)
        }
    }

    /// Non-empty `*.part` files anywhere under `folder`.
    private func partFiles(in folder: URL) -> [URL] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])?
            .compactMap { $0 as? URL } ?? []
        return files.filter {
            $0.lastPathComponent.hasSuffix(".part") && ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
        }
    }
}

/// In-memory suite stores by name, made on first ask (pass the same object to two compositions to
/// play a relaunch).
final class SuiteStores: Sendable {
    private let stores = Mutex<[String: InMemoryKeyValueStore]>([:])

    func store(_ name: String) -> InMemoryKeyValueStore {
        stores.withLock { stores in
            if let store = stores[name] { return store }
            let store = InMemoryKeyValueStore()
            stores[name] = store
            return store
        }
    }

    var all: [(String, InMemoryKeyValueStore)] { stores.withLock { $0.map { ($0.key, $0.value) } } }
}

/// The bundled assets Offline HQ reads, and the launch error when they are not there.
struct TranslationAssetsTests {
    @Test("the bundle holds the manifest and the twelve prefix lists in one folder")
    func bundled() throws {
        let assets = try TranslationAssets.bundled()
        #expect(assets.manifest.find(ModelPair(source: .english, target: .german)!) != nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: assets.prefixDirectory.path).sorted()
        #expect(names == ["cs", "de", "en", "es", "fr", "it", "nl", "pl", "pt", "ru", "sv", "zh"].map { "nonbreaking_prefix.\($0)" })
        #expect(TranslationAssets.prefixLanguages.map(\.code).sorted() == ["cs", "de", "en", "es", "fr", "it", "nl", "pl", "pt", "ru", "sv", "zh"])
    }

    @Test("a missing or broken manifest is a launch error with a plain sentence; the cause stays in its detail")
    func manifestErrors() async throws {
        try await withTempRoot { root in
            let prefixes = try TranslationAssets.bundled().prefixDirectory
            let broken = root.appendingPathComponent("manifest.json")
            try Data(#"{"version":1,"packs":"#.utf8).write(to: broken)

            #expect(throws: TranslationLaunchError(TranslationAssets.manifestMissing)) {
                try TranslationAssets.load(manifestFile: nil, prefixDirectory: prefixes)
            }
            let absent = #expect(throws: TranslationLaunchError.self) {
                try TranslationAssets.load(manifestFile: root.appendingPathComponent("absent.json"), prefixDirectory: prefixes)
            }
            #expect(absent?.localizedDescription == "Offline HQ's language list can't be read.")
            let error = #expect(throws: TranslationLaunchError.self) {
                try TranslationAssets.load(manifestFile: broken, prefixDirectory: prefixes)
            }
            #expect(error?.localizedDescription == "Offline HQ's language list can't be read.")
            #expect(error?.detail?.isEmpty == false)
        }
    }

    @Test("every one of the twelve prefix lists must be there and readable, or it is a launch error")
    func prefixListErrors() async throws {
        try await withTempRoot { root in
            let good = try #require(Bundle.main.url(forResource: "manifest", withExtension: "json"))
            let bundled = try TranslationAssets.bundled().prefixDirectory
            let missing = TranslationLaunchError.self

            let noFolder = #expect(throws: missing) {
                try TranslationAssets.load(manifestFile: good, prefixDirectory: root.appendingPathComponent("ssplit"))
            }
            #expect(noFolder?.message == TranslationAssets.listsMissing)
            #expect(#expect(throws: missing) { try TranslationAssets.load(manifestFile: good, prefixDirectory: nil) }?
                .message == TranslationAssets.listsMissing)

            // Eleven lists: Chinese's is gone.
            let eleven = root.appendingPathComponent("eleven", isDirectory: true)
            try FileManager.default.copyItem(at: bundled, to: eleven)
            try FileManager.default.removeItem(at: eleven.appendingPathComponent("nonbreaking_prefix.zh"))
            let short = #expect(throws: missing) { try TranslationAssets.load(manifestFile: good, prefixDirectory: eleven) }
            #expect(short?.message == TranslationAssets.listsMissing)
            #expect(short?.detail == "missing: zh")

            // An empty list counts as missing.
            try Data().write(to: eleven.appendingPathComponent("nonbreaking_prefix.zh"))
            #expect(#expect(throws: missing) { try TranslationAssets.load(manifestFile: good, prefixDirectory: eleven) }?
                .detail == "missing: zh")
        }
    }
}
#endif
