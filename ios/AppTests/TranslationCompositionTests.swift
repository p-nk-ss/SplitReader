#if DEBUG
import Foundation
import MirrolitCore
import MirrolitData
import Testing
import UIKit
@testable import Mirrolit

/// The app's translation wiring over a temp folder: the real store, engine, repository and GRDB
/// cache, packs served by `DebugPackFetcher` from a local folder, a fake library and detector. No
/// network.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TranslationCompositionTests {
    struct Rig {
        let composition: TranslationComposition
        let bridge: EchoBridge
        let detector: CountingDetector
        let log: EventLog
    }

    /// `library: false`: no Bergamot library (as on macOS), so Offline HQ is not configured.
    private func withRig(library: Bool = true, _ body: (Rig) async throws -> Void) async throws {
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
            let composition = TranslationComposition(
                paths: paths, database: database,
                preferences: ReadingProgressManager(store: InMemoryKeyValueStore()),
                stores: { _ in InMemoryKeyValueStore() }, crashReporter: FakeCrashReporter(),
                manifest: manifest, prefixDirectory: try TranslationAssets.bundled().prefixDirectory,
                fetcher: RecordingFetcher(wrapped: DebugPackFetcher(folder: folder), log: log),
                background: RecordingBackgroundWork(log: log), bridge: library ? bridge : nil, detector: detector)
            try await body(Rig(composition: composition, bridge: bridge, detector: detector, log: log))
        }
    }

    /// The paragraphs a use case translated, by index.
    private func translate(_ useCase: TranslateTextUseCase, _ paragraphs: [String]) async -> [Int: String] {
        var texts: [Int: String] = [:]
        for await state in useCase(paragraphs: paragraphs, sourceLanguage: .english, targetLanguage: .german, provider: .bergamot) {
            if case .partial(let index, let text, _) = state { texts[index] = text }
            if case .error(let message, _, _) = state { Issue.record("error: \(message)") }
        }
        return texts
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
                if case .error(let message, _, _) = update.state { Issue.record("error: \(message)"); break }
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

    @Test("a download runs inside background work; its progress reaches 1")
    func downloadInsideBackgroundWork() async throws {
        try await withRig { rig in
            var progress: [Float] = []
            for try await value in rig.composition.download(.english, .german) { progress.append(value) }

            #expect(progress.last == 1)
            let log = rig.log.all
            #expect(log.first == "begin Offline HQ en→de")
            #expect(log.last == "end Offline HQ en→de")
            #expect(log.dropFirst().dropLast().allSatisfy { $0.hasPrefix("fetch ") } && log.count > 2, "\(log)")
            #expect(rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
        }
    }

    @Test("a failed download ends its background work and reaches the caller as an error")
    func failedDownloadPropagates() async throws {
        try await withRig { rig in
            var failure: (any Error)?
            do {
                for try await _ in rig.composition.download(.english, .french) {}
            } catch {
                failure = error
            }
            #expect(failure is OfflinePackDownloadError, "\(String(describing: failure))")
            #expect(rig.log.all.first == "begin Offline HQ en→fr")
            #expect(rig.log.all.last == "threw Offline HQ en→fr")
        }
    }

    @Test("a memory warning unloads every model; once the composition is gone it no longer listens")
    func memoryWarning() async throws {
        try await withTempRoot { root in
            let (folder, manifest) = try TestPacks.write(in: root)
            let paths = AppPaths(
                filesDir: root.appendingPathComponent("files", isDirectory: true),
                cacheDir: root.appendingPathComponent("cache", isDirectory: true))
            try FileManager.default.createDirectory(at: paths.filesDir, withIntermediateDirectories: true)
            var composition: TranslationComposition? = TranslationComposition(
                paths: paths, database: try AppDatabase(path: paths.databaseFile),
                preferences: ReadingProgressManager(store: InMemoryKeyValueStore()),
                stores: { _ in InMemoryKeyValueStore() }, crashReporter: FakeCrashReporter(),
                manifest: manifest, prefixDirectory: try TranslationAssets.bundled().prefixDirectory,
                fetcher: DebugPackFetcher(folder: folder), background: RecordingBackgroundWork(log: EventLog()),
                bridge: EchoBridge(), detector: CountingDetector())
            let engine = composition!.offlineHQ.engine
            let provider = composition!.offlineHQ.provider
            weak let released = composition

            _ = try await provider.translate("Hello.", .english, .german)
            #expect(await engine.loadedKeys == ["en-de"])
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            #expect(await waitFor { await engine.loadedKeys.isEmpty })

            _ = try await provider.translate("Hello.", .english, .german)
            composition = nil
            #expect(released == nil)
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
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
        try await withRig(library: false) { rig in
            #expect(await rig.composition.settings.config.configs[.bergamot]?.configured == false)
        }
    }

    @Test("the key store holds nothing until the Keychain arrives")
    func noKeys() {
        let keys = NoKeys()
        keys.setKey(.deepl, "secret")
        #expect(keys.getKey(.deepl) == nil)
    }

    /// Polls `condition` (about 5 s) until it holds.
    private func waitFor(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }
}

/// The bundled assets Offline HQ reads, and the launch error when they are not there.
struct TranslationAssetsTests {
    @Test("the bundle holds the manifest and the twelve prefix lists in one folder")
    func bundled() throws {
        let assets = try TranslationAssets.bundled()
        #expect(assets.manifest.find(ModelPair(source: .english, target: .german)!) != nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: assets.prefixDirectory.path).sorted()
        #expect(names == ["cs", "de", "en", "es", "fr", "it", "nl", "pl", "pt", "ru", "sv", "zh"].map { "nonbreaking_prefix.\($0)" })
    }

    @Test("a missing or broken manifest, or a missing prefix folder, is a launch error with a message")
    func launchErrors() async throws {
        try await withTempRoot { root in
            let prefixes = try TranslationAssets.bundled().prefixDirectory
            let broken = root.appendingPathComponent("manifest.json")
            try Data(#"{"version":1,"packs":"#.utf8).write(to: broken)
            let good = try #require(Bundle.main.url(forResource: "manifest", withExtension: "json"))

            #expect(throws: TranslationLaunchError("Offline HQ's language list is missing from the app.")) {
                try TranslationAssets.load(manifestFile: nil, prefixDirectory: prefixes)
            }
            #expect(throws: TranslationLaunchError.self) {
                try TranslationAssets.load(manifestFile: root.appendingPathComponent("absent.json"), prefixDirectory: prefixes)
            }
            let error = #expect(throws: TranslationLaunchError.self) {
                try TranslationAssets.load(manifestFile: broken, prefixDirectory: prefixes)
            }
            #expect(error?.localizedDescription.hasPrefix("Offline HQ's language list can't be read") == true)
            #expect(throws: TranslationLaunchError("Offline HQ's sentence lists are missing from the app.")) {
                try TranslationAssets.load(manifestFile: good, prefixDirectory: root.appendingPathComponent("ssplit"))
            }
            #expect(throws: TranslationLaunchError("Offline HQ's sentence lists are missing from the app.")) {
                try TranslationAssets.load(manifestFile: good, prefixDirectory: root)   // a folder without lists
            }
            #expect(throws: TranslationLaunchError("Offline HQ's sentence lists are missing from the app.")) {
                try TranslationAssets.load(manifestFile: good, prefixDirectory: nil)
            }
        }
    }
}
#endif
