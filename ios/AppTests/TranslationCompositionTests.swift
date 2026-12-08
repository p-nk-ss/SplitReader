#if DEBUG
import Foundation
import MirrolitCore
import MirrolitData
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
    }

    struct Options {
        /// false: no Bergamot library (as on macOS), so Offline HQ is not configured.
        var library = true
        /// true: `ApplicationBackgroundWork` over a `FakeHost`; false: `RecordingBackgroundWork`.
        var appBackground = false
        var beforeModel: AsyncGate?
        var afterModelChunk: AsyncGate?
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
            let composition = TranslationComposition(
                paths: paths, database: database,
                preferences: ReadingProgressManager(store: InMemoryKeyValueStore()),
                stores: { _ in InMemoryKeyValueStore() }, crashReporter: FakeCrashReporter(),
                manifest: manifest, prefixDirectory: try TranslationAssets.bundled().prefixDirectory,
                fetcher: fetcher, background: background, bridge: options.library ? bridge : nil,
                detector: detector, notifications: NotificationCenter())
            try await body(Rig(
                composition: composition, bridge: bridge, detector: detector, log: log, host: host,
                bergamotDir: paths.bergamotDir))
        }
    }

    /// The paragraphs a use case translated en→de, by index.
    private func translate(_ useCase: TranslateTextUseCase, _ paragraphs: [String]) async -> [Int: String] {
        var texts: [Int: String] = [:]
        for await state in useCase(paragraphs: paragraphs, sourceLanguage: .english, targetLanguage: .german, provider: .bergamot) {
            if case .partial(let index, let text, _) = state { texts[index] = text }
            if case .error(let message, _, _) = state { Issue.record("error: \(message)") }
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
            for try await _ in rig.composition.download(.english, .german) {}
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
            for try await value in rig.composition.download(.english, .german) { progress.append(value) }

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
            for try await _ in rig.composition.download(.german, .french) {}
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
            let download = Task { for try await _ in rig.composition.download(.english, .german) {} }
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

    @Test("the system's time running out ends a download as a cancellation; the .part stays and resumes")
    func expiryIsACancellation() async throws {
        let gate = AsyncGate()
        try await withRig(Options(appBackground: true, afterModelChunk: gate)) { rig in
            let host = try #require(rig.host)
            let consumer = Task { () -> (any Error)? in
                do {
                    for try await _ in rig.composition.download(.english, .german) {}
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
            #expect(error is CancellationError, "\(String(describing: error))")
            #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
            #expect(!rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
            #expect(!partFiles(in: rig.bergamotDir).isEmpty, "the .part stays for the resume")

            gate.open()
            for try await _ in rig.composition.download(.english, .german) {}
            #expect(rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
        }
    }

    @Test("a failed download ends its background work and reaches the caller as an error")
    func failedDownloadPropagates() async throws {
        try await withRig { rig in
            var failure: (any Error)?
            do {
                for try await _ in rig.composition.download(.english, .italian) {}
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
                bridge: EchoBridge(), detector: CountingDetector(), notifications: center)
            let engine = composition!.offlineHQ.engine
            let provider = composition!.offlineHQ.provider
            weak let released = composition

            for try await _ in provider.prepare(.english, .german) {}  // translate never downloads
            _ = try await provider.translate("Hello.", .english, .german)
            #expect(await engine.loadedKeys == ["en-de"])
            center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            #expect(await waitFor { await engine.loadedKeys.isEmpty })

            _ = try await provider.translate("Hello.", .english, .german)
            composition = nil
            #expect(released == nil)
            center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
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

    @Test("the key store holds nothing until the Keychain arrives")
    func noKeys() {
        let keys = NoKeys()
        keys.setKey(.deepl, "secret")
        #expect(keys.getKey(.deepl) == nil)
    }

    /// Non-empty `*.part` files anywhere under `folder`.
    private func partFiles(in folder: URL) -> [URL] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])?
            .compactMap { $0 as? URL } ?? []
        return files.filter {
            $0.lastPathComponent.hasSuffix(".part") && ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
        }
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
