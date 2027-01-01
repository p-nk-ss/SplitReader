import Foundation
import MirrolitCore
import Synchronization
import Testing
@testable import MirrolitData

/// Provider = route × store × engine. Port of `BergamotTranslationProviderTest.kt`: direct pairs
/// use one model, others two; `prepare` averages progress; only a terminal failure retires the
/// provider. Plus the iOS rules: `translate` never downloads — a leg not installed or found corrupt
/// throws `OfflinePackRepairNeededError` (the use case repairs it with its progress shown, Plan 2C
/// "Differs" 7), which never retires the provider; the pack's install generation is read right
/// before the engine runs.
@Suite(.timeLimit(.minutes(1)))
struct BergamotTranslationProviderTests {
    static let enRu = ModelPair(source: .english, target: .russian)!

    /// Every en↔lang pair the app supports, which is what the pinned manifest actually ships.
    static func manifestOf(_ pairs: [(String, String)]) -> BergamotManifest {
        let packs = pairs.map { s, t in
            #"{"source":"\#(s)","target":"\#(t)","architecture":"base-memory","model":{"path":"m"},"vocab":{"path":"v"},"shortlist":{"path":"l"}}"#
        }
        let json = #"{"version":1,"baseUrl":"https://bucket","packs":[\#(packs.joined(separator: ","))]}"#
        return try! BergamotManifest.parse(Data(json.utf8))
    }

    static func fullManifest() -> BergamotManifest {
        manifestOf(Language.allCases.filter { $0 != .english }.flatMap { [("en", $0.code), ($0.code, "en")] })
    }

    static func provider(store: FakeStore = FakeStore(), bridge: (any NativeBridge)? = EchoBridge(),
                         manifest: BergamotManifest = fullManifest(),
                         verify: @escaping @Sendable (URL, String) throws -> Void = { _, _ in },
                         onCorrupt: @escaping @Sendable (String) async -> Void = { _ in },
                         prefixFor: @escaping @Sendable (Language) -> URL? = { _ in nil },
                         willTranslate: @escaping @Sendable (ModelPair) -> Void = { _ in }) -> BergamotTranslationProvider {
        BergamotTranslationProvider(
            store: store, engine: BergamotEngine(bridge: bridge, verify: verify, onCorrupt: onCorrupt),
            manifest: manifest, prefixFor: prefixFor, packDir: { URL(fileURLWithPath: "/packs/\($0.id)") },
            willTranslate: willTranslate
        )
    }

    // MARK: Ported from BergamotTranslationProviderTest.kt

    @Test("direct pair runs one model")
    func directPair() async throws {
        #expect(try await Self.provider().translate("hello", .english, .russian) == "[en-ru]hello")
    }

    /// Without a list of protected prefixes the engine ends a sentence at "Mrs." ("миссис. Лонг
    /// говорит…", eval 2026-11-25). Each model gets the list for the language it reads.
    @Test("each model splits sentences with the prefixes of the language it reads")
    func prefixesPerModel() async throws {
        let bridge = EchoBridge()
        let p = Self.provider(bridge: bridge, prefixFor: { URL(fileURLWithPath: "/prefixes/nonbreaking_prefix.\($0.code)") })

        _ = try await p.translate("привет", .russian, .german)

        let configs = bridge.configs
        try #require(configs.count == 2)
        #expect(configs[0].contains(#"ssplit-prefix-file: "/prefixes/nonbreaking_prefix.ru""#), "\(configs[0])")
        #expect(configs[1].contains(#"ssplit-prefix-file: "/prefixes/nonbreaking_prefix.en""#), "\(configs[1])")
    }

    @Test("a language without a prefix list loads its model without one")
    func noPrefixList() async throws {
        let bridge = EchoBridge()
        let p = Self.provider(bridge: bridge, prefixFor: { _ in nil })

        #expect(try await p.translate("猫", .japanese, .english) == "[ja-en]猫")
        try #require(bridge.configs.count == 1)
        #expect(!bridge.configs[0].contains("ssplit-prefix-file"))
    }

    @Test("non-English pair pivots through English")
    func pivot() async throws {
        #expect(try await Self.provider().translate("привет", .russian, .german) == "[en-de][ru-en]привет")
    }

    @Test("prepare ensures every pack on the route and averages progress")
    func prepareAverages() async throws {
        let store = FakeStore()
        var progress: [Float] = []
        for try await value in Self.provider(store: store).prepare(.russian, .german) { progress.append(value) }
        #expect(store.ensured == [ModelPair(source: .russian, target: .english)!, ModelPair(source: .english, target: .german)!])
        #expect(progress == [0.25, 0.5, 0.75, 1])
    }

    @Test("unavailable engine reports not configured and supports nothing")
    func unavailable() {
        let p = Self.provider(bridge: nil)
        #expect(!p.isConfigured())
        #expect(!p.supports(.english, .russian))
    }

    /// After a terminal native failure the provider stays unavailable for the session, so the
    /// repository's fallback is honest on the very next paragraph.
    @Test("a native failure takes the provider out of service for the session")
    func terminalFailure() async throws {
        let p = Self.provider(bridge: DeadBridge())
        #expect(p.isConfigured(), "engine looks usable until it actually fails")

        await #expect(throws: OfflineEngineUnavailableError.self) {
            try await p.translate("hello", .english, .russian)
        }

        #expect(!p.isConfigured(), "a broken engine must not be offered again")
        #expect(!p.supports(.english, .russian), "nor claim to support the pair it just failed")
    }

    @Test("available engine supports every pair in the language enum")
    func supportsAll() {
        let p = Self.provider()
        for s in Language.allCases {
            for t in Language.allCases where s != t {
                #expect(p.supports(s, t), "\(s.code)→\(t.code)")
            }
        }
    }

    /// The retirement is for a *broken* engine, not a bad minute: one failed native call on a
    /// healthy engine costs only that paragraph.
    @Test("a recoverable native failure leaves the provider in service")
    func recoverableFailure() async throws {
        let store = FakeStore()
        let p = Self.provider(store: store, bridge: EchoBridge(failFirstTranslate: true))

        await #expect(throws: OfflineEngineUnavailableError.self) {
            try await p.translate("hello", .english, .russian)
        }
        #expect(p.isConfigured(), "one bad call must not retire a healthy engine")
        #expect(store.ensured == [], "translate downloads nothing")
        #expect(try await p.translate("hello", .english, .russian) == "[en-ru]hello")
    }

    /// The pivot needs *both* legs; claiming a pair the pinned manifest cannot supply sends the
    /// reader into a download that ends in "not in manifest".
    @Test("supports only pairs whose whole route is in the manifest")
    func supportsWholeRoute() {
        let p = Self.provider(manifest: Self.manifestOf([("en", "de"), ("de", "en"), ("ru", "en")]))
        #expect(!p.supports(.english, .russian), "en-ru is missing")
        #expect(p.supports(.english, .german))
        #expect(p.supports(.russian, .german), "ru→de pivots through en and both legs exist")
        #expect(!p.supports(.german, .russian), "de→ru needs the missing en-ru leg")
    }

    // MARK: iOS

    @Test("readiness asks the store for every leg and downloads nothing")
    func readiness() async {
        let store = FakeStore(installed: [ModelPair(source: .russian, target: .english)!])
        let p = Self.provider(store: store)
        #expect(await p.readiness(.russian, .german) == .missing)
        store.installedPairs = [ModelPair(source: .russian, target: .english)!, ModelPair(source: .english, target: .german)!]
        #expect(await p.readiness(.russian, .german) == .installed)
        #expect(store.ensured == [])
    }

    @Test("translate notes each leg, then runs the engine, leg by leg; nothing is ensured")
    func order() async throws {
        let events = EventLog<String>()
        let store = FakeStore(events: events)
        let p = Self.provider(store: store, bridge: EchoBridge(events: events),
                              willTranslate: { events.add("note \($0.id)") })

        #expect(try await p.translate("привет", .russian, .german) == "[en-de][ru-en]привет")
        #expect(events.all == ["note ru-en", "load ru-en", "translate ru-en",
                               "note en-de", "load en-de", "translate en-de"])
    }

    @Test("a corrupt leg throws repair-needed and downloads nothing itself; the next call translates")
    func corruptLegNeedsRepair() async throws {
        let store = FakeStore()
        let verifies = EventLog<String>()
        let corrupt = EventLog<String>()
        let notes = EventLog<String>()
        let p = Self.provider(store: store, verify: { _, key in
            verifies.add(key)
            if verifies.all.count == 1 { throw OfflinePackCorruptError(pair: Self.enRu) }
        }, onCorrupt: { corrupt.add($0) }, willTranslate: { notes.add($0.id) })

        await #expect(throws: OfflinePackRepairNeededError(pair: Self.enRu)) {
            try await p.translate("hello", .english, .russian)
        }
        #expect(store.ensured == [], "nothing downloaded: the caller does it where it can be seen")
        #expect(corrupt.all == ["en-ru"])
        #expect(p.isConfigured(), "a damaged pack is not a broken engine")
        #expect(p.supports(.english, .russian))

        #expect(try await p.translate("hello", .english, .russian) == "[en-ru]hello")
        #expect(notes.all == ["en-ru", "en-ru"], "the generation is read again before each engine call")
    }

    @Test("a corrupt second leg of a pivot names that leg")
    func corruptPivotLeg() async throws {
        let store = FakeStore()
        let enDe = ModelPair(source: .english, target: .german)!
        let p = Self.provider(store: store, verify: { _, key in
            if key == "en-de" { throw OfflinePackCorruptError(pair: enDe) }
        })
        await #expect(throws: OfflinePackRepairNeededError(pair: enDe)) {
            try await p.translate("привет", .russian, .german)
        }
        #expect(store.ensured == [])
    }

    @Test("a leg not installed throws repair-needed before the engine runs, and nothing is downloaded")
    func missingLegNeedsRepair() async throws {
        let enDe = ModelPair(source: .english, target: .german)!
        let store = FakeStore(installed: [ModelPair(source: .russian, target: .english)!])
        let bridge = EchoBridge()
        let p = Self.provider(store: store, bridge: bridge)
        await #expect(throws: OfflinePackRepairNeededError(pair: enDe)) {
            try await p.translate("привет", .russian, .german)
        }
        #expect(store.ensured == [])
        #expect(bridge.configs.count == 1, "only the installed first leg ran")
        #expect(p.isConfigured())
    }
}

// MARK: Fakes

/// `BergamotTranslationProviderTest.kt`'s FakeStore: records `ensured`; `ensure` emits 0.5 then 1
/// (or throws `failure`).
final class FakeStore: OfflineModelStore {
    private struct State {
        var ensured: [ModelPair] = []
        var installed: [ModelPair]?
    }

    private let state: Mutex<State>
    private let events: EventLog<String>?
    private let failure: (any Error)?

    /// `installed`: the pairs `isInstalled` answers true for; nil = every pair.
    init(installed: [ModelPair]? = nil, events: EventLog<String>? = nil, failure: (any Error)? = nil) {
        state = Mutex(State(installed: installed))
        self.events = events
        self.failure = failure
    }

    var ensured: [ModelPair] { state.withLock { $0.ensured } }

    var installedPairs: [ModelPair]? {
        get { state.withLock { $0.installed } }
        set { state.withLock { $0.installed = newValue } }
    }

    func isInstalled(_ pair: ModelPair) -> Bool { installedPairs?.contains(pair) ?? true }

    func ensure(_ pair: ModelPair) -> AsyncThrowingStream<Float, any Error> {
        state.withLock { $0.ensured.append(pair) }
        events?.add("ensure \(pair.id)")
        let failure = self.failure
        return AsyncThrowingStream { continuation in
            if let failure { continuation.finish(throwing: failure); return }
            continuation.yield(0.5)
            continuation.yield(1)
            continuation.finish()
        }
    }

    func delete(_ pair: ModelPair) async {}

    func installed() -> AsyncStream<[InstalledPack]> { AsyncStream { $0.finish() } }
}

/// `BergamotTranslationProviderTest.kt`'s EchoBridge: the key is read from the pack path in the
/// YAML, a translation is `"[key]text"`. Records every config; with `failFirstTranslate` the first
/// translate fails (the Kotlin test's flaky bridge); a text in `failTranslateOf` always fails.
final class EchoBridge: NativeBridge {
    private struct State {
        var next: Int64 = 1
        var keys: [Int64: String] = [:]
        var configs: [String] = []
        var failNext: Bool
    }

    private let state: Mutex<State>
    private let events: EventLog<String>?
    private let failTranslateOf: Set<String>

    init(failFirstTranslate: Bool = false, failTranslateOf: Set<String> = [], events: EventLog<String>? = nil) {
        state = Mutex(State(failNext: failFirstTranslate))
        self.failTranslateOf = failTranslateOf
        self.events = events
    }

    var configs: [String] { state.withLock { $0.configs } }

    func load(configYaml: String) -> Int64 {
        let key = String(configYaml.firstMatch(of: /\/([a-z]{2}-[a-z]{2})\//)!.output.1)
        events?.add("load \(key)")
        return state.withLock { s in
            s.configs.append(configYaml)
            let handle = s.next
            s.next += 1
            s.keys[handle] = key
            return handle
        }
    }

    func translate(handle: Int64, text: String) -> String? {
        let key = state.withLock { s -> String? in
            if s.failNext {
                s.failNext = false
                return nil
            }
            return s.keys[handle]
        }
        guard let key, !failTranslateOf.contains(text) else { return nil }
        events?.add("translate \(key)")
        return "[\(key)]\(text)"
    }

    func unload(handle: Int64) { _ = state.withLock { $0.keys.removeValue(forKey: handle) } }

    func lastError() -> String { "transient" }
}

/// Every load fails: the library is there but nothing runs ("dlopen failed").
private struct DeadBridge: NativeBridge {
    func load(configYaml: String) -> Int64 { 0 }
    func translate(handle: Int64, text: String) -> String? { nil }
    func unload(handle: Int64) {}
    func lastError() -> String { "dlopen failed" }
}

/// Values appended from any thread.
final class EventLog<T: Sendable>: Sendable {
    private let values = Mutex<[T]>([])
    func add(_ value: T) { values.withLock { $0.append(value) } }
    var all: [T] { values.withLock { $0 } }
}
