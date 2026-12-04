import Foundation
import MirrolitCore

/// Owns the Bergamot model handles (`data/bergamot/BergamotEngine.kt`). The actor runs on its own
/// `BergamotThread`, so every bridge call, `verify`, and the error read right after a failed call
/// happen on that one thread, never on the main thread or the cooperative pool. Holds at most
/// `maxLoaded` models, least recently used evicted first (a pivot needs two).
///
/// Keys are pack ids (`"en-de"`); the engine knows nothing of the store but `verify` and
/// `onCorrupt`, which the composition root wires to it.
///
/// Rules (Android's, plus "Differs from Android" 6 and 7):
/// - A pack is verified (`verify(packDir, key)`) before its first load in this engine; only a
///   successful verify is remembered. A verify that throws → `onCorrupt(key)` is awaited and the
///   error rethrown as it is; nothing is loaded.
/// - A failed load unloads every model, drops the ceiling to one for the rest of the session, sets
///   `degraded` and retries once; a second failure throws `OfflineEngineUnavailableError("load <key>: …")`.
/// - A failed translate retires the model (the iOS bridge's contract): it is unloaded and dropped
///   from the LRU, so the next call loads it again, and the call throws
///   `OfflineEngineUnavailableError("translate <key>: …")`. When the first translate after a fresh
///   load fails for the second call in a row for one key, the pack is damaged:
///   `onCorrupt(key)` is awaited and the call throws `OfflinePackCorruptError`. A success resets that.
/// - `unloadAll()` is an ordinary actor call: asked during a translation, it runs when that ends.
public actor BergamotEngine {
    /// The thread every call of this actor runs on.
    nonisolated let executor: BergamotThread

    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    private let bridge: (any NativeBridge)?
    private let verify: @Sendable (URL, String) throws -> Void
    private let onCorrupt: @Sendable (String) async -> Void
    /// Two, until a load fails: then one for the rest of the session.
    private var maxLoaded: Int
    /// Oldest first.
    private var loaded: [(key: String, handle: Int64)] = []
    /// Keys whose pack passed `verify` in this engine.
    private var verified: Set<String> = []
    /// Keys whose most recent call failed at the first translate after a fresh load.
    private var failedAfterFreshLoad: Set<String> = []

    /// True once a load has failed and the ceiling dropped to one model.
    public private(set) var degraded = false

    /// The bridge over the linked library: `BergamotBridge` on iOS, where BergamotKit is linked into
    /// every build; nil elsewhere (macOS builds have no library; tests pass a fake).
    public static var linkedBridge: (any NativeBridge)? {
        #if canImport(BergamotKit)
        BergamotBridge()
        #else
        nil
        #endif
    }

    /// - Parameters:
    ///   - bridge: nil means no library: `available` is false and `translate` throws.
    ///   - verify: `(packDir, key)`, throws when the pack is damaged; run on the engine's thread.
    ///   - onCorrupt: the key of a damaged pack (the composition root deletes it).
    public init(
        bridge: (any NativeBridge)? = BergamotEngine.linkedBridge,
        maxLoaded: Int = 2,
        verify: @escaping @Sendable (URL, String) throws -> Void = { _, _ in },
        onCorrupt: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        executor = BergamotThread()
        self.bridge = bridge
        self.maxLoaded = maxLoaded
        self.verify = verify
        self.onCorrupt = onCorrupt
    }

    deinit {
        // The last unloads run on the engine's thread, after which the thread ends.
        guard let bridge, !loaded.isEmpty else { return }
        let handles = loaded.map(\.handle)
        executor.run { for handle in handles { bridge.unload(handle: handle) } }
    }

    /// True when the library is linked (always on iOS).
    public nonisolated var available: Bool { bridge != nil }

    public var loadedKeys: [String] { loaded.map(\.key) }

    /// `prefixFile`: protected prefixes of the model's source language, read when the model loads.
    public func translate(packDir: URL, key: String, text: String, prefixFile: URL? = nil) async throws -> String {
        guard let bridge else { throw OfflineEngineUnavailableError(detail: "native library not loaded") }
        if text.isEmpty { return "" }

        let handle: Int64
        let fresh: Bool
        if let index = loaded.firstIndex(where: { $0.key == key }) {
            handle = loaded.remove(at: index).handle
            fresh = false
        } else {
            if !verified.contains(key) {
                do {
                    try verify(packDir, key)
                } catch {
                    await onCorrupt(key)
                    throw error
                }
                verified.insert(key)
            }
            handle = try load(bridge, packDir: packDir, key: key, prefixFile: prefixFile)
            fresh = true
        }
        loaded.append((key, handle))  // most recently used

        let message: String
        do {
            let out = try bridge.translateOrThrow(handle: handle, text: text)
            failedAfterFreshLoad.remove(key)
            return out
        } catch {
            message = error.message
        }
        // The bridge retired the handle: forget it, so the next call loads the pack again.
        loaded.removeAll { $0.handle == handle }
        bridge.unload(handle: handle)
        if fresh {
            if failedAfterFreshLoad.remove(key) != nil {
                verified.remove(key)  // a downloaded replacement is verified again
                guard let pair = Self.pair(key) else {
                    throw OfflineEngineUnavailableError(
                        detail: "translate \(key): \(message) (failed twice after fresh loads; \(key) is not a model pair)"
                    )
                }
                await onCorrupt(key)
                throw OfflinePackCorruptError(pair: pair)
            }
            failedAfterFreshLoad.insert(key)
        }
        throw OfflineEngineUnavailableError(detail: "translate \(key): \(message)")
    }

    /// Unloads every model; the next call loads again (memory warnings).
    public func unloadAll() {
        guard let bridge else { return }
        unloadEverything(bridge)
    }

    /// Evicts down to the ceiling and loads; a failure unloads everything, degrades and retries once.
    private func load(_ bridge: any NativeBridge, packDir: URL, key: String, prefixFile: URL?) throws -> Int64 {
        let yaml = bergamotConfigYaml(packDir: packDir, prefixFile: prefixFile)
        while loaded.count >= maxLoaded {
            bridge.unload(handle: loaded.removeFirst().handle)
        }
        if let handle = try? bridge.loadOrThrow(configYaml: yaml) { return handle }
        // Read as "that many models did not fit": one resident model for the rest of the session.
        unloadEverything(bridge)
        maxLoaded = 1
        degraded = true
        do {
            return try bridge.loadOrThrow(configYaml: yaml)
        } catch {
            throw OfflineEngineUnavailableError(detail: "load \(key): \(error.message)")
        }
    }

    private func unloadEverything(_ bridge: any NativeBridge) {
        for entry in loaded { bridge.unload(handle: entry.handle) }
        loaded.removeAll()
    }

    /// The model pair a key names (`"en-de"`), or nil.
    static func pair(_ key: String) -> ModelPair? {
        let codes = key.split(separator: "-", omittingEmptySubsequences: false)
        guard codes.count == 2,
              let source = Language.fromCodeOrNull(String(codes[0])),
              let target = Language.fromCodeOrNull(String(codes[1])) else { return nil }
        return ModelPair(source: source, target: target)
    }
}
