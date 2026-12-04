#if canImport(BergamotKit)
import BergamotKit
#endif
import Foundation

// `NativeBridge` is compiled on every platform, so `BergamotEngine` and its fake-bridge tests also
// build and run on macOS; only `BergamotBridge` needs the iOS-only library.

/// The engine's face of bergamot-translator (the port of Android's `NativeBridge`), fakeable in tests.
///
/// Every call blocks until the engine is done (a load reads vocab and shortlist, the first translate
/// reads the model): never call it on the main actor.
///
/// **Engine code uses only `loadOrThrow` / `translateOrThrow` (and `unload`).** They read the error in
/// the same synchronous call as the failing one. `lastError()` exists for parity with Android's
/// `NativeBridge`: the error is kept per thread, so reading it later, or after an `await` (the task
/// may resume on another thread), can return "" or another call's error.
public protocol NativeBridge: Sendable {
    /// Loads a model from a Marian YAML config. A handle > 0, or 0 on failure (see `lastError()`).
    func load(configYaml: String) -> Int64
    /// The translation, or nil on failure (see `lastError()`). A translate that throws inside the
    /// engine retires the handle: every later translate on it fails until it is unloaded and the
    /// pack loaded again. An unknown handle, an empty response or a failure outside the engine call
    /// (out of memory copying the result) returns nil and leaves the handle as it was.
    func translate(handle: Int64, text: String) -> String?
    /// Releases a model. An unknown, zero or already unloaded handle is a no-op.
    func unload(handle: Int64)
    /// Why this thread's most recent `load`/`translate`/`unload` failed, or "" if it succeeded.
    func lastError() -> String
}

/// A failed `load` or `translate`, with the engine's message for that call.
public struct BergamotError: Error, Equatable, Sendable {
    public let message: String

    public init(message: String) { self.message = message }
}

extension NativeBridge {
    /// `load`, throwing the message of this very call on failure. Use this, not `load` + `lastError()`.
    public func loadOrThrow(configYaml: String) throws(BergamotError) -> Int64 {
        let handle = load(configYaml: configYaml)
        guard handle != 0 else { throw Self.error(lastError(), call: "bergamot_load") }
        return handle
    }

    /// `translate`, throwing the message of this very call on failure. If the engine threw, the
    /// handle is now retired (see `translate`): unload it and load the pack again.
    public func translateOrThrow(handle: Int64, text: String) throws(BergamotError) -> String {
        guard let out = translate(handle: handle, text: text) else {
            throw Self.error(lastError(), call: "bergamot_translate")
        }
        return out
    }

    private static func error(_ message: String, call: String) -> BergamotError {
        BergamotError(message: message.isEmpty ? "\(call) failed without a message" : message)
    }
}

#if canImport(BergamotKit)
/// `NativeBridge` over BergamotKit's C API. Returned strings are copied and freed at once;
/// `lastError()` copies the C library's per-thread error for the calling thread.
public struct BergamotBridge: NativeBridge {
    public init() {}

    public func load(configYaml: String) -> Int64 {
        bergamot_load(configYaml)
    }

    public func translate(handle: Int64, text: String) -> String? {
        guard let out = bergamot_translate(handle, text) else { return nil }
        defer { bergamot_free_string(out) }
        return String(cString: out)
    }

    public func unload(handle: Int64) {
        bergamot_unload(handle)
    }

    public func lastError() -> String {
        bergamot_last_error().map { String(cString: $0) } ?? ""
    }
}

#endif
