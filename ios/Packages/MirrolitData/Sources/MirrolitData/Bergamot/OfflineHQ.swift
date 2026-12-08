import Foundation
import MirrolitCore
import Synchronization

/// Offline HQ, wired: the pack store, the engine, the prefix lists and the provider. The one place
/// this composition is written (tests build it here; Plan 2B's `AppContainer` calls it).
///
/// - The engine verifies a pack through `store.verify` before its first load.
/// - The provider notes the pack's install generation for each leg after `ensure` and before the
///   engine runs; when the engine condemns the pack, `store.markCorrupt(pair, observed:)` gets that
///   generation, so a pack installed again since (another caller's repair) is not deleted.
/// - The provider reads `prefixes.fileFor` and the store's pack folders; give `prefixes` to the
///   repository as its `AbbreviationSource`, so both splitters read the same lists.
/// - A pack is deleted only through `delete` (Settings), never `store.delete` alone.
public struct OfflineHQ: Sendable {
    public let store: BergamotModelStore
    public let engine: BergamotEngine
    public let prefixes: SplitPrefixes
    public let provider: BergamotTranslationProvider

    /// - Parameters:
    ///   - rootDir: the packs' folder (`AppPaths`' `bergamot`).
    ///   - prefixDirectory: the folder holding `nonbreaking_prefix.<code>` files, read in place.
    ///   - bridge: the library; nil means none (macOS builds).
    ///   - crashReporter: told about every pack found damaged.
    public static func make(
        rootDir: URL,
        manifest: BergamotManifest,
        fetcher: any PackFetcher,
        prefixDirectory: URL,
        bridge: (any NativeBridge)? = BergamotEngine.linkedBridge,
        crashReporter: any CrashReporter = .none
    ) -> OfflineHQ {
        make(rootDir: rootDir, manifest: manifest, fetcher: fetcher, prefixDirectory: prefixDirectory,
             bridge: bridge, crashReporter: crashReporter, beforeEngine: { _ in })
    }

    /// `beforeEngine` (tests): runs for each leg after its `ensure`, right before the engine.
    static func make(
        rootDir: URL,
        manifest: BergamotManifest,
        fetcher: any PackFetcher,
        prefixDirectory: URL,
        bridge: (any NativeBridge)?,
        crashReporter: any CrashReporter,
        beforeEngine: @escaping @Sendable (ModelPair) -> Void
    ) -> OfflineHQ {
        let store = BergamotModelStore(rootDir: rootDir, manifest: manifest, fetcher: fetcher)
        let seen = SeenGenerations()
        // The engine refuses a key that is not a model pair before verify or onCorrupt.
        let engine = BergamotEngine(
            bridge: bridge,
            verify: { _, key in
                guard let pair = BergamotEngine.pair(key) else { return }
                try store.verify(pair)
            },
            onCorrupt: { key in
                guard let pair = BergamotEngine.pair(key) else { return }
                crashReporter.recordNonFatal(OfflinePackCorruptError(pair: pair), message: "Offline HQ pack \(key) found damaged")
                await store.markCorrupt(pair, observed: seen[pair] ?? store.installGeneration(pair))
            }
        )
        let prefixes = SplitPrefixes(directory: prefixDirectory)
        let provider = BergamotTranslationProvider(
            store: store, engine: engine, manifest: manifest,
            prefixFor: { prefixes.fileFor($0) },
            packDir: { store.packDir($0) },
            willTranslate: { pair in
                seen[pair] = store.installGeneration(pair)
                beforeEngine(pair)
            }
        )
        return OfflineHQ(store: store, engine: engine, prefixes: prefixes, provider: provider)
    }

    /// Deletes `pair`'s pack (Settings, `android-offline-hq.md` §7): the engine unloads it and
    /// forgets it was verified, then the store deletes it under the pair's lock (after a running
    /// download of it) and publishes the shorter installed list. A translate of that pair running
    /// meanwhile ends with `OfflinePackRepairNeededError` (the use case downloads it again, shown);
    /// the next one downloads it through `ensure`. The engine is not degraded, the provider not retired.
    public func delete(_ pair: ModelPair) async {
        let store = store
        await engine.delete(pair.id) { await store.delete(pair) }
    }
}

/// The install generation the provider last read for each pair.
private final class SeenGenerations: Sendable {
    private let generations = Mutex<[ModelPair: Int]>([:])

    subscript(pair: ModelPair) -> Int? {
        get { generations.withLock { $0[pair] } }
        set { generations.withLock { $0[pair] = newValue } }
    }
}
