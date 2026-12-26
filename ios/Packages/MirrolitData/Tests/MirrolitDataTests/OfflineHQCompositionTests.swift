import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Synchronization
import Testing
@testable import MirrolitData

/// `OfflineHQ.make`, the one place the store, engine, prefixes and provider are wired together
/// (Plan 2B's `AppContainer` copies it): the engine verifies through the store, a damaged pack is
/// deleted only if it is still the install the provider saw, and the provider asks its caller to
/// repair it (`OfflinePackRepairNeededError`). `delete` removes a pack without degrading the engine.
/// Fake bridge and fetcher: runs on macOS too.
@Suite(.timeLimit(.minutes(1)))
struct OfflineHQCompositionTests {
    static let enRu = BergamotModelStoreTests.enRu

    static func make(_ root: URL, _ fetcher: FakePackFetcher, bridge: any NativeBridge,
                     reporter: any CrashReporter = FakeCrashReporter(),
                     beforeEngine: @escaping @Sendable (ModelPair) -> Void = { _ in }) -> OfflineHQ {
        OfflineHQ.make(rootDir: root.appendingPathComponent("bergamot", isDirectory: true),
                       manifest: BergamotModelStoreTests.manifest(), fetcher: fetcher,
                       prefixDirectory: root.appendingPathComponent("ssplit", isDirectory: true),
                       bridge: bridge, crashReporter: reporter, beforeEngine: beforeEngine)
    }

    /// Offline HQ's use case over `hq` (a GRDB cache in `root`).
    static func useCase(_ hq: OfflineHQ, _ root: URL) throws -> TranslateTextUseCase {
        let cache = TranslationCacheStore(database: try AppDatabase(path: root.appendingPathComponent("app.sqlite")))
        let repository = TranslationRepositoryImpl(
            providers: [.bergamot: hq.provider], cache: cache,
            usage: TranslationUsageTracker(store: InMemoryKeyValueStore()), abbreviations: hq.prefixes)
        return TranslateTextUseCase(repository: repository, paragraphLanguage: ParagraphLanguage(detector: NoLanguage()))
    }

    /// Every state of one en→ru segment.
    static func run(_ useCase: TranslateTextUseCase, _ paragraphs: [String]) async -> [TranslationState] {
        var states: [TranslationState] = []
        for await state in useCase(paragraphs: paragraphs, sourceLanguage: .english, targetLanguage: .russian,
                                   provider: .bergamot) {
            states.append(state)
        }
        return states
    }

    static func writePrefixes(_ root: URL) throws {
        let dir = root.appendingPathComponent("ssplit", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("Mr\nMrs\n".utf8).write(to: dir.appendingPathComponent("nonbreaking_prefix.en"))
    }

    /// Downloads and translates `hello` en→ru: `prepare`, then `translate` (which never downloads).
    static func install(_ hq: OfflineHQ) async throws -> String {
        for try await _ in hq.provider.prepare(.english, .russian) {}
        return try await hq.provider.translate("hello", .english, .russian)
    }

    @Test("prepare downloads the pack; translate loads it from the store's folder with the source's prefixes")
    func wiring() async throws {
        try await withTempDir { root in
            try Self.writePrefixes(root)
            let fetcher = BergamotModelStoreTests.fetcher()
            let bridge = EchoBridge()
            let hq = Self.make(root, fetcher, bridge: bridge)

            #expect(try await Self.install(hq) == "[en-ru]hello")
            #expect(hq.store.isInstalled(Self.enRu))
            #expect(fetcher.fetches(endingWith: "m.gz") == 1)
            try #require(bridge.configs.count == 1)
            #expect(bridge.configs[0].contains(hq.store.packDir(Self.enRu).appendingPathComponent("model.bin").path))
            #expect(bridge.configs[0].contains("ssplit-prefix-file: \"\(root.path)/ssplit/nonbreaking_prefix.en\""),
                    "\(bridge.configs[0])")
            #expect(hq.prefixes.forLanguage(.english).always == ["Mr", "Mrs"])
        }
    }

    /// An app restart over a pack damaged on disk: the hash check fails and the pack is deleted; the
    /// provider does not download it itself but asks its caller to (`prepare`), then translates.
    @Test("a pack found damaged is deleted and reported as needing a repair; after prepare the call translates")
    func damagedPack() async throws {
        try await withTempDir { root in
            let fetcher = BergamotModelStoreTests.fetcher()
            let first = Self.make(root, fetcher, bridge: EchoBridge())
            #expect(try await Self.install(first) == "[en-ru]hello")
            let model = first.store.packDir(Self.enRu).appendingPathComponent("model.bin")
            try Data("damaged".utf8).write(to: model)

            let reporter = FakeCrashReporter()
            let restarted = Self.make(root, fetcher, bridge: EchoBridge(), reporter: reporter)
            await #expect(throws: OfflinePackRepairNeededError(pair: Self.enRu)) {
                try await restarted.provider.translate("hello", .english, .russian)
            }
            #expect(!restarted.store.isInstalled(Self.enRu))
            #expect(fetcher.fetches(endingWith: "m.gz") == 1, "nothing downloaded inside translate")

            for try await _ in restarted.provider.prepare(.english, .russian) {}
            #expect(try await restarted.provider.translate("hello", .english, .russian) == "[en-ru]hello")
            #expect(fetcher.fetches(endingWith: "m.gz") == 2)
            #expect(reporter.calls.map { ($0.error as? OfflinePackCorruptError)?.pair } == [Self.enRu])
        }
    }

    @Test("delete: not ready, the folder gone, the shorter list published; the next translate asks for a repair, then succeeds")
    func deleteThenTranslate() async throws {
        try await withTempDir { (root: URL) async throws -> Void in
            let fetcher = BergamotModelStoreTests.fetcher()
            let bridge = FilesBridge()
            let hq = Self.make(root, fetcher, bridge: bridge)
            #expect(try await Self.install(hq) == "[en-ru]hello")
            var lists = hq.store.installed().makeAsyncIterator()
            _ = await lists.next()  // the list with the pack

            await hq.delete(Self.enRu)

            #expect(!hq.store.isInstalled(Self.enRu))
            #expect(await !hq.provider.isReady(.english, .russian))
            #expect(!FileManager.default.fileExists(atPath: hq.store.packDir(Self.enRu).path))
            #expect(await lists.next() == [])
            #expect(await hq.engine.loadedKeys == [], "the deleted pack's model is unloaded")

            // Nothing downloaded silently: the caller (the use case) has to `prepare` it again.
            await #expect(throws: OfflinePackRepairNeededError(pair: Self.enRu)) {
                try await hq.provider.translate("hello", .english, .russian)
            }
            #expect(fetcher.fetches(endingWith: "m.gz") == 1)
            // FilesBridge reads the model file: the pack is on disk again.
            #expect(try await Self.install(hq) == "[en-ru]hello")
            #expect(bridge.loads == 2, "the new install is loaded")
        }
    }

    /// 2A final review I2: a delete landing after a translate's `ensure` (the pack verified earlier,
    /// its model unloaded by a memory warning) used to fail the load twice and degrade the engine.
    @Test("a delete between the installed check and the engine call ends that call with repair-needed, not a degraded engine")
    func deleteDuringTranslate() async throws {
        try await withTempDir { (root: URL) async throws -> Void in
            let fetcher = BergamotModelStoreTests.fetcher()
            let armed = Mutex(false)
            let arrived = DispatchSemaphore(value: 0)
            let proceed = DispatchSemaphore(value: 0)
            let hq = Self.make(root, fetcher, bridge: FilesBridge(), beforeEngine: { _ in
                let pause = armed.withLock { armed in
                    defer { armed = false }
                    return armed
                }
                guard pause else { return }
                arrived.signal()
                proceed.wait()
            })
            #expect(try await Self.install(hq) == "[en-ru]hello")
            await hq.engine.unloadAll()
            armed.withLock { $0 = true }

            let call = Task { try await hq.provider.translate("again", .english, .russian) }
            await waitOffPool(arrived)  // past its installed check, before the engine
            await hq.delete(Self.enRu)
            proceed.signal()

            await #expect(throws: OfflinePackRepairNeededError(pair: Self.enRu)) { try await call.value }
            #expect(await hq.engine.degraded == false)
            #expect(hq.provider.isConfigured(), "a delete never retires the provider")
        }
    }

    /// 2A follow-ups §2.5: the second caller used to get one false "corrupted" error.
    @Test("a second caller of the pair during a repair waits for it, then both translate")
    func secondCallerDuringRepair() async throws {
        try await withTempDir { root in
            let fetcher = BergamotModelStoreTests.fetcher()
            let first = Self.make(root, fetcher, bridge: EchoBridge())
            #expect(try await Self.install(first) == "[en-ru]hello")
            try Data("damaged".utf8).write(to: first.store.packDir(Self.enRu).appendingPathComponent("model.bin"))

            let reporter = HoldingCrashReporter()
            let restarted = Self.make(root, fetcher, bridge: EchoBridge(), reporter: reporter)
            let useCase = try Self.useCase(restarted, root)
            let a = Task { await Self.run(useCase, ["one"]) }
            await waitOffPool(reporter.entered)  // A's engine is removing the damaged pack
            let b = Task { await Self.run(useCase, ["two"]) }
            try await waitUntil { await restarted.engine.waitingForRemoval("en-ru") == 1 }
            reporter.release.signal()

            let statesA = await a.value
            let statesB = await b.value
            #expect(!statesA.contains { $0.isErrorState }, "\(statesA)")
            #expect(!statesB.contains { $0.isErrorState }, "\(statesB)")
            #expect(statesA.last == .partial(index: 0, text: "[en-ru]one", note: nil))
            #expect(statesB.last == .partial(index: 0, text: "[en-ru]two", note: nil))
            #expect(reporter.count == 1)
        }
    }

    /// The engine condemns a key long after the provider read the pack's generation; the pack was
    /// meanwhile installed again (another caller's repair): that pack stays, even found damaged.
    @Test("a pack installed again after the provider read its generation is not deleted")
    func reinstalledPackKept() async throws {
        try await withTempDir { root in
            let fetcher = BergamotModelStoreTests.fetcher()
            let hq = Self.make(root, fetcher, bridge: EchoBridge(failTranslateOf: ["FAIL"]))
            #expect(try await Self.install(hq) == "[en-ru]hello")

            await hq.store.delete(Self.enRu)
            for try await _ in hq.store.ensure(Self.enRu) {}
            #expect(fetcher.fetches(endingWith: "m.gz") == 2)
            await hq.engine.unloadAll()
            let dir = hq.store.packDir(Self.enRu)
            // Damaged on disk, so the engine's re-check after two fresh failures condemns it (ruling R6).
            try Data("damaged".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.shortlist))
            await #expect(throws: OfflineEngineUnavailableError.self) {
                try await hq.engine.translate(packDir: dir, key: "en-ru", text: "FAIL")
            }
            await #expect(throws: OfflinePackCorruptError(pair: Self.enRu)) {
                try await hq.engine.translate(packDir: dir, key: "en-ru", text: "FAIL")
            }

            #expect(hq.store.isInstalled(Self.enRu), "the install the provider saw is gone; this one is fresh")
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("model.bin").path))
        }
    }
}

private extension TranslationState {
    var isErrorState: Bool {
        if case .error = self { true } else { false }
    }
}

/// `EchoBridge` over real files: a load or a translate fails when the model file it names is gone
/// (the library reads the model lazily, at the first translate).
final class FilesBridge: NativeBridge {
    private struct State {
        var loads = 0
        var models: [Int64: String] = [:]
    }

    private let echo = EchoBridge()
    private let state = Mutex(State())

    var loads: Int { state.withLock { $0.loads } }

    func load(configYaml: String) -> Int64 {
        let model = String(configYaml.firstMatch(of: /models: \["([^"]+)"\]/)!.output.1)
        state.withLock { $0.loads += 1 }
        guard FileManager.default.fileExists(atPath: model) else { return 0 }
        let handle = echo.load(configYaml: configYaml)
        state.withLock { $0.models[handle] = model }
        return handle
    }

    func translate(handle: Int64, text: String) -> String? {
        guard let model = state.withLock({ $0.models[handle] }),
              FileManager.default.fileExists(atPath: model) else { return nil }
        return echo.translate(handle: handle, text: text)
    }

    func unload(handle: Int64) {
        _ = state.withLock { $0.models.removeValue(forKey: handle) }
        echo.unload(handle: handle)
    }

    func lastError() -> String { "model file missing" }
}

/// Holds the first report until `release` is signalled (it runs inside the engine's removal of a
/// damaged pack, before the store deletes it); `entered` is signalled when it arrives.
final class HoldingCrashReporter: CrashReporter {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let reports = Mutex(0)

    var count: Int { reports.withLock { $0 } }

    func recordNonFatal(_ error: any Error, message: String?) {
        let first = reports.withLock { reports in
            reports += 1
            return reports == 1
        }
        guard first else { return }
        entered.signal()
        release.wait()
    }
}

/// A detector that never knows: every paragraph is the book's.
private struct NoLanguage: LanguageDetector {
    func identify(_ text: String) async -> String? { nil }
    func identifyConfident(_ text: String) async -> String? { nil }
}

/// Waits for `semaphore` on a thread of its own, so no cooperative thread is blocked.
private func waitOffPool(_ semaphore: DispatchSemaphore) async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        Thread {
            semaphore.wait()
            done.resume()
        }.start()
    }
}

/// Polls `condition` until it holds; fails after 5 s.
private func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while await !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("condition not met within 5 s")
            return
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}
