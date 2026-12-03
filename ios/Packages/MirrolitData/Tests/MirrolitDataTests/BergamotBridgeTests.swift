#if canImport(BergamotKit)
import Foundation
import Testing
@testable import MirrolitData

/// Directory holding `<src><tgt>/` packs from ios/tools/bergamot/fetch-pack.sh, as in the BergamotKit
/// tests: xcodebuild passes `TEST_RUNNER_BERGAMOT_PACKS` to the test process as `BERGAMOT_PACKS`.
private let packsRoot: String? = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"].flatMap { $0.isEmpty ? nil : $0 }

private let needsPacks = Testing.ConditionTrait.enabled(
    if: packsRoot != nil,
    "BERGAMOT_PACKS is unset: run ios/tools/bergamot/fetch-pack.sh en de and pass TEST_RUNNER_BERGAMOT_PACKS"
)

/// The YAML shape Android loads packs with (BergamotConfig.kt), for the en→de pack (shared vocab).
private func enDeConfigYaml() -> String {
    let dir = URL(fileURLWithPath: packsRoot!).appendingPathComponent("ende")
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    return """
    models: [\(path("model.bin"))]
    vocabs: [\(path("vocab.spm")), \(path("vocab.spm"))]
    shortlist: [\(path("lex.s2t.bin")), false]
    beam-size: 1
    normalize: 1.0
    word-penalty: 0
    max-length-break: 128
    mini-batch-words: 1024
    workspace: 128
    max-length-factor: 2.0
    skip-cost: true
    cpu-threads: 0
    quiet: true
    quiet-translation: true
    gemm-precision: int8shiftAlphaAll
    alignment: soft
    """
}

/// Written by one thread before a semaphore signal, read by another after the wait.
private final class ResultBox<T>: @unchecked Sendable { var value: T? }

/// Runs `body` on a new thread of its own and waits for its result.
private func onNewThread<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        box.value = body()
        done.signal()
    }
    thread.start()
    done.wait()
    return box.value!
}

@Suite(.serialized) struct BergamotBridgeTests {
    let bridge: any NativeBridge = BergamotBridge()

    @Test("malformed config fails with an error")
    func malformedConfig() {
        #expect(bridge.load(configYaml: "not: [valid") == 0)
        #expect(!bridge.lastError().isEmpty)
    }

    @Test("lastError is the calling thread's own (the C library keeps it per thread)")
    func lastErrorIsPerThread() {
        let bridge = self.bridge
        let (mine, afterOtherThread, other, afterUnload) = onNewThread { () -> (String, String, String, String) in
            _ = bridge.load(configYaml: "not: [valid")
            let mine = bridge.lastError()
            // Another thread fails differently in between.
            let other = onNewThread { () -> String in
                _ = bridge.translate(handle: 0, text: "Hello")
                return bridge.lastError()
            }
            let afterOtherThread = bridge.lastError()
            bridge.unload(handle: 0)  // a call that succeeds clears this thread's error
            return (mine, afterOtherThread, other, bridge.lastError())
        }
        #expect(!mine.isEmpty)
        #expect(!other.isEmpty)
        #expect(other != mine)
        #expect(afterOtherThread == mine)
        #expect(afterUnload == "")
    }

    @Test("translates english to german", needsPacks)
    func translatesEnDe() throws {
        let handle = bridge.load(configYaml: enDeConfigYaml())
        try #require(handle != 0, "load failed: \(bridge.lastError())")
        defer { bridge.unload(handle: handle) }
        let out = bridge.translate(handle: handle, text: "The weather is nice today.")
        #expect(out?.contains("Wetter") == true, "got: \(out ?? "nil") / \(bridge.lastError())")
    }

    @Test("emoji and Cyrillic round-trip without a crash", needsPacks)
    func emojiAndCyrillic() throws {
        let handle = bridge.load(configYaml: enDeConfigYaml())
        try #require(handle != 0, "load failed: \(bridge.lastError())")
        defer { bridge.unload(handle: handle) }
        let text = "She waved 👋🏽 and said «Привет, мир» to the café owner 🎉."
        let out = bridge.translate(handle: handle, text: text)
        #expect(out != nil, "\(bridge.lastError())")
    }

    @Test("the throwing surface carries the real bridge's message for that call")
    func realBridgeThrows() {
        var thrown: BergamotError?
        do { _ = try bridge.loadOrThrow(configYaml: "not: [valid") } catch { thrown = error }
        #expect(thrown?.message.contains("yaml") == true, "\(String(describing: thrown))")
        #expect(thrown?.message == bridge.lastError())

        thrown = nil
        do { _ = try bridge.translateOrThrow(handle: 0, text: "Hello") } catch { thrown = error }
        #expect(thrown?.message.contains("unknown handle") == true, "\(String(describing: thrown))")
    }

    @Test("the throwing surface returns the translation", needsPacks)
    func realBridgeThrowingSurfaceTranslates() throws {
        let handle = try bridge.loadOrThrow(configYaml: enDeConfigYaml())
        defer { bridge.unload(handle: handle) }
        #expect(try bridge.translateOrThrow(handle: handle, text: "The weather is nice today.").contains("Wetter"))
    }
}

/// A `NativeBridge` whose calls succeed or fail as scripted. Each call sets `error` the way the C
/// library does (its own message on failure, "" on success); it starts with a stale message.
private final class FakeBridge: NativeBridge, @unchecked Sendable {  // used from one test thread
    var loadHandle: Int64 = 0
    var translation: String?
    var failure = ""
    private var error = "stale error from an earlier call"

    func load(configYaml: String) -> Int64 {
        error = loadHandle == 0 ? failure : ""
        return loadHandle
    }

    func translate(handle: Int64, text: String) -> String? {
        error = translation == nil ? failure : ""
        return translation
    }

    func unload(handle: Int64) { error = "" }

    func lastError() -> String { error }
}

struct NativeBridgeThrowingTests {
    @Test("a failing load throws the message reported for that call")
    func loadThrows() {
        let fake = FakeBridge()
        fake.failure = "vocab missing"
        #expect(throws: BergamotError(message: "vocab missing")) { try fake.loadOrThrow(configYaml: "x") }
    }

    @Test("a failing translate throws the message reported for that call")
    func translateThrows() {
        let fake = FakeBridge()
        fake.failure = "model failed earlier"
        #expect(throws: BergamotError(message: "model failed earlier")) { try fake.translateOrThrow(handle: 7, text: "x") }
    }

    @Test("a failure without a message still throws a non-empty one")
    func emptyMessage() {
        let fake = FakeBridge()
        #expect(throws: BergamotError(message: "bergamot_load failed without a message")) {
            try fake.loadOrThrow(configYaml: "x")
        }
        #expect(throws: BergamotError(message: "bergamot_translate failed without a message")) {
            try fake.translateOrThrow(handle: 7, text: "x")
        }
    }

    @Test("succeeding calls return the value")
    func successReturns() throws {
        let fake = FakeBridge()
        fake.loadHandle = 42
        fake.translation = "Das Wetter ist schön."
        #expect(try fake.loadOrThrow(configYaml: "x") == 42)
        #expect(try fake.translateOrThrow(handle: 42, text: "x") == "Das Wetter ist schön.")
    }
}

#endif
