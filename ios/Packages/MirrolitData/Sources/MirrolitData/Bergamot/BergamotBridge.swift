import BergamotKit
import Foundation

/// The engine's face of bergamot-translator (the port of Android's `NativeBridge`), fakeable in tests.
///
/// Every call blocks until the engine is done (a load reads vocab and shortlist, a translate runs the
/// model): never call it on the main actor.
public protocol NativeBridge: Sendable {
    /// Loads a model from a Marian YAML config. A handle > 0, or 0 on failure (see `lastError()`).
    func load(configYaml: String) -> Int64
    /// The translation, or nil on failure (see `lastError()`). A failed translate retires the handle:
    /// every later translate on it fails until it is unloaded and the pack loaded again.
    func translate(handle: Int64, text: String) -> String?
    /// Releases a model. An unknown, zero or already unloaded handle is a no-op.
    func unload(handle: Int64)
    /// Why this thread's most recent `load`/`translate`/`unload` failed, or "" if it succeeded.
    func lastError() -> String
}

/// `NativeBridge` over BergamotKit's C API.
///
/// The C library keeps its last error per thread and resets it on the next call. So each call here
/// reads `bergamot_last_error()` synchronously, on the same thread, right after the C call returns,
/// and stores a copy in this thread's dictionary; `lastError()` returns that copy for the calling
/// thread. A caller therefore cannot see a stale C pointer or another thread's error, as long as it
/// calls `lastError()` on the thread that made the failing call (in an async function: with no
/// `await` in between).
public struct BergamotBridge: NativeBridge {
    private static let errorKey = "io.mirrolit.bergamot.lastError"

    public init() {}

    public func load(configYaml: String) -> Int64 {
        let handle = bergamot_load(configYaml)
        Self.captureError()
        return handle
    }

    public func translate(handle: Int64, text: String) -> String? {
        let out = bergamot_translate(handle, text)
        Self.captureError()
        guard let out else { return nil }
        defer { bergamot_free_string(out) }
        return String(cString: out)
    }

    public func unload(handle: Int64) {
        bergamot_unload(handle)
        Self.captureError()
    }

    public func lastError() -> String {
        Thread.current.threadDictionary[Self.errorKey] as? String ?? ""
    }

    private static func captureError() {
        let message = bergamot_last_error().map { String(cString: $0) } ?? ""
        Thread.current.threadDictionary[errorKey] = message
    }
}
