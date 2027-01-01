import Foundation
import MirrolitCore
import Synchronization

/// "Offline HQ" (`data/translator/BergamotTranslationProvider.kt`): Mozilla Firefox-Translations
/// models run by bergamot-translator. Pairs touching English use one model; anything else pivots
/// through English (two models, two packs). Build it through `OfflineHQ.make`.
///
/// Rules (Android's, plus the iOS repair):
/// - `translate` never downloads ("Nothing is downloaded silently"): `prepare` (through `store.ensure`)
///   is the only way a pack arrives. Each leg in order: a leg whose pack is not installed throws
///   `OfflinePackRepairNeededError`; otherwise `willTranslate(leg)` (the composition reads the pack's
///   install generation there), then the engine, with the prefix list of the language the leg
///   reads. Leg 1's output is leg 2's input.
/// - A leg the engine finds corrupt (it deleted the pack, or the pack is being deleted) throws
///   `OfflinePackRepairNeededError` for that leg too. Either way the use case runs `prepare` — its
///   progress shown, inside background work — and asks once more (Plan 2C "Differs from Android" 7;
///   2A's silent repair, ruling P2, is gone).
/// - Only a terminal failure retires the provider for the process: `OfflineEngineUnavailableError`
///   when the library is missing or the engine is already `degraded`. A failure on a healthy
///   engine, and a corrupt pack, cost only that call.
public final class BergamotTranslationProvider: TranslationProviderApi {
    public let id: TranslationProvider = .bergamot

    private let store: any OfflineModelStore
    private let engine: BergamotEngine
    private let manifest: BergamotManifest
    private let prefixFor: @Sendable (Language) -> URL?
    private let packDir: @Sendable (ModelPair) -> URL
    private let willTranslate: @Sendable (ModelPair) -> Void
    /// Set once by a terminal failure; never cleared in this process.
    private let sessionBroken = Atomic<Bool>(false)

    /// - Parameter willTranslate: called for each leg after its `ensure` and before the engine runs.
    public init(
        store: any OfflineModelStore,
        engine: BergamotEngine,
        manifest: BergamotManifest,
        prefixFor: @escaping @Sendable (Language) -> URL? = { _ in nil },
        packDir: @escaping @Sendable (ModelPair) -> URL,
        willTranslate: @escaping @Sendable (ModelPair) -> Void = { _ in }
    ) {
        self.store = store
        self.engine = engine
        self.manifest = manifest
        self.prefixFor = prefixFor
        self.packDir = packDir
        self.willTranslate = willTranslate
    }

    private var isBroken: Bool { sessionBroken.load(ordering: .relaxed) }

    public func isConfigured() -> Bool { engine.available && !isBroken }

    /// Both legs of a pivot must be in the manifest, or the reader is sent into a download that
    /// ends in "not in manifest".
    public func supports(_ source: Language, _ target: Language) -> Bool {
        engine.available && !isBroken && routeFor(source, target).allSatisfy { manifest.find($0) != nil }
    }

    /// Leg `i` of `n` reports `(i + p) / n`.
    public func prepare(_ source: Language, _ target: Language) -> AsyncThrowingStream<Float, any Error> {
        let route = routeFor(source, target)
        let store = self.store
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for (i, pair) in route.enumerated() {
                        for try await p in store.ensure(pair) {
                            continuation.yield((Float(i) + p) / Float(route.count))
                        }
                        try Task.checkCancellation()
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Never downloads.
    public func readiness(_ source: Language, _ target: Language) async -> PairReadiness {
        routeFor(source, target).allSatisfy { store.isInstalled($0) } ? .installed : .missing
    }

    public func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        var current = text
        for pair in routeFor(source, target) {
            current = try await translateLeg(pair, current)
        }
        return current
    }

    private func translateLeg(_ pair: ModelPair, _ text: String) async throws -> String {
        // Missing (never downloaded, or deleted): the caller downloads it where the reader can see it.
        guard store.isInstalled(pair) else { throw OfflinePackRepairNeededError(pair: pair) }
        do {
            return try await runEngine(pair, text)
        } catch is OfflinePackCorruptError {
            // The pack is gone: the caller downloads it again where the reader can see it.
            throw OfflinePackRepairNeededError(pair: pair)
        }
    }

    private func runEngine(_ pair: ModelPair, _ text: String) async throws -> String {
        willTranslate(pair)
        do {
            return try await engine.translate(packDir: packDir(pair), key: pair.id, text: text, prefixFile: prefixFor(pair.source))
        } catch let error as OfflineEngineUnavailableError {
            let degraded = await engine.degraded
            if !engine.available || degraded { sessionBroken.store(true, ordering: .relaxed) }
            throw error
        }
    }
}
