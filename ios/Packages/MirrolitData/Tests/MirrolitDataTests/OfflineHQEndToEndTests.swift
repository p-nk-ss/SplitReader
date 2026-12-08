#if canImport(BergamotKit)
import CryptoKit
import Foundation
import MirrolitCore
import Synchronization
import Testing
@testable import MirrolitData

private let packsRoot: String? = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"].flatMap { $0.isEmpty ? nil : $0 }
private let networkAllowed = ProcessInfo.processInfo.environment["MIRROLIT_NETWORK"] == "1"

/// The whole chain in the simulator: `TranslateTextUseCase` → `TranslationRepositoryImpl` → Offline
/// HQ provider → pack store → engine (real library) → GRDB cache. The pack is "downloaded" from the
/// local en→de test pack (`TEST_RUNNER_BERGAMOT_PACKS`), served gzipped like the bucket.
@Suite(.serialized, .timeLimit(.minutes(10)),
       .enabled(if: packsRoot != nil,
                "BERGAMOT_PACKS is unset: run ios/tools/bergamot/fetch-pack.sh en de and pass TEST_RUNNER_BERGAMOT_PACKS"))
struct OfflineHQEndToEndTests {
    static let enDe = ModelPair(source: .english, target: .german)!
    static let baseUrl = "https://packs.test/bucket"

    static var packDir: URL { URL(fileURLWithPath: packsRoot!).appendingPathComponent("ende") }

    /// The first chapter of `e2e/books/en-novel.epub`, as the parsers give it (its golden), plus
    /// one 600-character paragraph (sentence-split by the repository).
    static func paragraphs() throws -> (all: [String], long: String) {
        let golden = repoRoot.appendingPathComponent("golden/en-novel.epub.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: golden)) as! [String: Any]
        let chapter = (json["chapters"] as! [[String: Any]])[0]
        let first = chapter["paragraphs"] as! [String]
        let long = String(first.prefix(4).joined(separator: " ").prefix(600))
        precondition(long.utf16.count == 600)
        return (first + [long], long)
    }

    /// A one-pack manifest for the local files; the model's size and sha256 are computed here.
    static func manifest() throws -> BergamotManifest {
        let model = try Data(contentsOf: packDir.appendingPathComponent("model.bin"))
        let sha = SHA256.hash(data: model).map { String(format: "%02x", $0) }.joined()
        let json = """
        {"version":1,"baseUrl":"\(baseUrl)","packs":[{"source":"en","target":"de","architecture":"base-memory",
        "model":{"path":"ende/model.bin.gz","size":\(model.count),"sha256":"\(sha)"},
        "vocab":{"path":"ende/vocab.spm.gz"},"shortlist":{"path":"ende/lex.s2t.bin.gz"}}]}
        """
        return try BergamotManifest.parse(Data(json.utf8))
    }

    static func fetcher() -> LocalPackFetcher {
        LocalPackFetcher(files: [
            "\(baseUrl)/ende/model.bin.gz": packDir.appendingPathComponent("model.bin"),
            "\(baseUrl)/ende/vocab.spm.gz": packDir.appendingPathComponent("vocab.spm"),
            "\(baseUrl)/ende/lex.s2t.bin.gz": packDir.appendingPathComponent("lex.s2t.bin"),
        ])
    }

    static let ssplit = repoRoot.appendingPathComponent("app/src/main/assets/bergamot/ssplit", isDirectory: true)

    /// One app session over `root`: a fresh store, engine and provider (a restart), the shared cache.
    struct Session {
        let hq: OfflineHQ
        let bridge: CountingBridge
        let useCase: TranslateTextUseCase

        init(root: URL, manifest: BergamotManifest, fetcher: LocalPackFetcher, cache: TranslationCacheStore) {
            bridge = CountingBridge()
            hq = OfflineHQ.make(rootDir: root.appendingPathComponent("bergamot", isDirectory: true), manifest: manifest,
                                fetcher: fetcher, prefixDirectory: OfflineHQEndToEndTests.ssplit, bridge: bridge)
            let repository = TranslationRepositoryImpl(
                providers: [.bergamot: hq.provider], cache: cache,
                usage: TranslationUsageTracker(store: InMemoryKeyValueStore()), abbreviations: hq.prefixes)
            useCase = TranslateTextUseCase(repository: repository,
                                           paragraphLanguage: ParagraphLanguage(detector: NLLanguageDetector()))
        }

        func run(_ paragraphs: [String]) async -> (states: [TranslationState], seconds: Double) {
            let clock = ContinuousClock()
            var states: [TranslationState] = []
            let elapsed = await clock.measure {
                for await state in useCase(paragraphs: paragraphs, sourceLanguage: .english,
                                           targetLanguage: .german, provider: .bergamot) {
                    states.append(state)
                }
            }
            return (states, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        }
    }

    /// The progress a download state carries: `.fetchingModel` when `fetching` (a pack really being
    /// downloaded), else `.downloadingModel` (an installed pack's check); nil for any other state.
    static func progress(_ state: TranslationState, fetching: Bool) -> Float?? {
        switch state {
        case .fetchingModel(let p) where fetching: p
        case .downloadingModel(let p) where !fetching: p
        default: nil
        }
    }

    /// The download states (all fetches, or all checks), then one translated partial per paragraph in
    /// order, and nothing else.
    static func expectTranslated(_ states: [TranslationState], _ paragraphs: [String], fetching: Bool,
                                 progress expectProgress: ([Float]) -> Void) {
        let downloads = states.prefix { Self.progress($0, fetching: fetching) != nil }
        #expect(downloads.first.flatMap { Self.progress($0, fetching: fetching) } == .some(nil), "\(states.prefix(3))")
        let values = downloads.dropFirst().compactMap { state -> Float? in
            if case let p?? = Self.progress(state, fetching: fetching) { return p }
            Issue.record("a second download state without a progress")
            return nil
        }
        expectProgress(values)
        let rest = Array(states.dropFirst(downloads.count))
        #expect(rest.count == paragraphs.count, "\(rest.filter { if case .partial = $0 { false } else { true } })")
        for (i, state) in rest.enumerated() {
            guard case .partial(let index, let text, let note) = state else {
                Issue.record("state \(i): \(state)")
                continue
            }
            #expect(index == i)
            #expect(note == nil, "paragraph \(i)")
            #expect(!text.isEmpty, "paragraph \(i)")
            #expect(i >= paragraphs.count || text != paragraphs[i], "paragraph \(i) came back untranslated")
        }
    }

    static func partials(_ states: [TranslationState]) -> [TranslationState] {
        states.filter { if case .partial = $0 { true } else { false } }
    }

    @Test("en→de: download, translate a chapter, serve it again from the cache, repair a damaged pack with its progress shown")
    func endToEnd() async throws {
        try await withTempDir { root in
            let (paragraphs, long) = try Self.paragraphs()
            let manifest = try Self.manifest()
            let fetcher = Self.fetcher()
            let cache = TranslationCacheStore(database: try AppDatabase(path: root.appendingPathComponent("app.sqlite")))

            // 1. First run: the pack is downloaded with rising progress, then every paragraph translated.
            let session = Session(root: root, manifest: manifest, fetcher: fetcher, cache: cache)
            let first = await session.run(paragraphs)
            Self.expectTranslated(first.states, paragraphs, fetching: true) { progress in
                #expect(progress.count > 2, "\(progress)")
                #expect(zip(progress, progress.dropFirst()).allSatisfy { $0 <= $1 }, "\(progress)")
                #expect(progress.last == 1)
            }
            #expect(fetcher.fetchCount == 3)
            let firstBytes = fetcher.bytesServed
            let translateCalls = session.bridge.translateCalls
            #expect(translateCalls > paragraphs.count, "the long paragraph goes in pieces")
            let key = TranslationCacheKey.compute(.bergamot, long, .english, .german)
            let split = await cache.cached(key + "_s2")
            #expect(split.map { $0.original.unicodeScalars.elementsEqual(long.unicodeScalars) } == true)
            #expect(await cache.cached(key) == nil)
            let progressValues = first.states.compactMap { state -> Float? in
                if case .fetchingModel(let p?) = state { p } else { nil }
            }
            print("OfflineHQEndToEnd run 1 (download + \(paragraphs.count) paragraphs): \(first.seconds) s, \(firstBytes) bytes served, \(translateCalls) engine calls, \(progressValues.count) progress values from \(progressValues.first ?? -1) to \(progressValues.last ?? -1)")

            // 2. Second run: nothing downloaded, the engine not called (the cache serves it all).
            let second = await session.run(paragraphs)
            Self.expectTranslated(second.states, paragraphs, fetching: false) { #expect($0 == [1]) }
            #expect(fetcher.fetchCount == 3)
            #expect(session.bridge.translateCalls == translateCalls)
            #expect(Self.partials(second.states) == Self.partials(first.states), "the cache serves the first run's translations")
            print("OfflineHQEndToEnd run 2 (cache): \(second.seconds) s")

            // 3. Restart with lex.s2t.bin deleted (in this test's own copy of the pack) and the cache
            // cleared: the segment's check finds the pack installed; the first paragraph finds it
            // damaged, it is deleted and downloaded again with its progress shown (Plan 2C "Differs"
            // 7), and the run still translates everything.
            let pack = session.hq.store.packDir(Self.enDe)
            try FileManager.default.removeItem(at: pack.appendingPathComponent(BergamotModelStore.shortlist))
            await cache.clearAll()
            let restarted = Session(root: root, manifest: manifest, fetcher: fetcher, cache: cache)
            let third = await restarted.run(paragraphs)
            #expect(Array(third.states.prefix(3)) == [.downloadingModel(nil), .downloadingModel(1), .fetchingModel(nil)],
                    "the segment's own check, then the repair's prepare, as a fetch")
            Self.expectTranslated(Array(third.states.dropFirst(2)), paragraphs, fetching: true) { progress in
                #expect(progress.count > 2, "the repair's progress: \(progress)")
                #expect(zip(progress, progress.dropFirst()).allSatisfy { $0 <= $1 }, "\(progress)")
                #expect(progress.last == 1)
            }
            #expect(fetcher.fetchCount == 6, "the whole pack is downloaded again")
            #expect(restarted.hq.store.isInstalled(Self.enDe))
            #expect(FileManager.default.fileExists(atPath: pack.appendingPathComponent(BergamotModelStore.shortlist).path))
            #expect(restarted.hq.provider.isConfigured())
            print("OfflineHQEndToEnd run 3 (repair + \(paragraphs.count) paragraphs): \(third.seconds) s")
        }
    }
}

/// The real bridge, counting translate calls.
final class CountingBridge: NativeBridge {
    private let bridge = BergamotBridge()
    private let translates = Atomic<Int>(0)

    var translateCalls: Int { translates.load(ordering: .relaxed) }

    func load(configYaml: String) -> Int64 { bridge.load(configYaml: configYaml) }

    func translate(handle: Int64, text: String) -> String? {
        translates.add(1, ordering: .relaxed)
        return bridge.translate(handle: handle, text: text)
    }

    func unload(handle: Int64) { bridge.unload(handle: handle) }

    func lastError() -> String { bridge.lastError() }
}

/// The one test that touches the network (opt-in: `TEST_RUNNER_MIRROLIT_NETWORK=1`): the real
/// fetcher and the shipped manifest download en→de from the manifest's `baseUrl`, the store
/// verifies it, and one sentence is translated.
@Suite(.serialized, .timeLimit(.minutes(10)),
       .enabled(if: networkAllowed, "MIRROLIT_NETWORK is not 1: the network test is opt-in"))
struct OfflineHQNetworkTests {
    @Test("the shipped manifest's en→de pack downloads, verifies and translates")
    func realDownload() async throws {
        try await withTempDir { root in
            let manifest = try BergamotManifest.parse(Data(contentsOf: repoRoot.appendingPathComponent("app/src/main/assets/bergamot/manifest.json")))
            let fetcher = MeteredFetcher(URLSessionPackFetcher(session: URLSessionPackFetcher.productionSession()))
            let hq = OfflineHQ.make(rootDir: root.appendingPathComponent("bergamot", isDirectory: true), manifest: manifest,
                                    fetcher: fetcher, prefixDirectory: OfflineHQEndToEndTests.ssplit)
            let pair = OfflineHQEndToEndTests.enDe
            let clock = ContinuousClock()
            let elapsed = try await clock.measure {
                for try await _ in hq.provider.prepare(.english, .german) {}
            }
            #expect(hq.store.isInstalled(pair))
            try hq.store.verify(pair)
            let out = try await hq.provider.translate("Good morning, my friend.", .english, .german)
            #expect(out.contains("Morgen"), "got: \(out)")
            print("OfflineHQNetwork: en→de downloaded in \(elapsed), \(fetcher.bytes) bytes over the network; translation: \(out)")
        }
    }
}

/// Counts the bytes a fetcher delivers.
private final class MeteredFetcher: PackFetcher {
    private let inner: any PackFetcher
    private let total = Atomic<Int64>(0)

    init(_ inner: any PackFetcher) { self.inner = inner }

    var bytes: Int64 { total.load(ordering: .relaxed) }

    func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
               onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        let delivered = try await inner.fetch(url, offset: offset, onStart: onStart, onChunk: onChunk)
        total.add(delivered, ordering: .relaxed)
        return delivered
    }
}
#endif
