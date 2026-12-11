import Foundation
import MirrolitCore
import Synchronization
import Testing
@testable import MirrolitData

/// The engine owns the only model handles in the process. Port of `BergamotEngineTest.kt`: at most
/// two models resident (a pivot needs two), least recently used goes first, `unloadAll` drops
/// everything and the next call reloads. Plus the iOS rules: one dedicated thread for every bridge
/// call, a failed translate retires its model ("Differs from Android" 6), a pack verified before its
/// first load ("Differs" 7).
@Suite(.timeLimit(.minutes(1)))
struct BergamotEngineTests {
    static let enRu = ModelPair(source: .english, target: .russian)!

    func dir(_ key: String) -> URL { URL(fileURLWithPath: "/packs/\(key)") }

    // MARK: Ported from BergamotEngineTest.kt

    @Test("translates through the loaded model")
    func translatesThroughLoadedModel() async throws {
        let e = BergamotEngine(bridge: FakeBridge())
        #expect(try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "hi") == "en-ru:hi")
    }

    @Test("keeps two models and evicts the least recently used third")
    func evictsLeastRecentlyUsed() async throws {
        let b = FakeBridge()
        let e = BergamotEngine(bridge: b)
        _ = try await e.translate(packDir: dir("ru-en"), key: "ru-en", text: "a")
        _ = try await e.translate(packDir: dir("en-de"), key: "en-de", text: "b")
        _ = try await e.translate(packDir: dir("ru-en"), key: "ru-en", text: "c")  // en-de is now LRU
        _ = try await e.translate(packDir: dir("en-fr"), key: "en-fr", text: "d")
        #expect(await e.loadedKeys == ["ru-en", "en-fr"])
        #expect(b.unloads == [2])  // en-de had handle 2
        #expect(b.loads.count == 3)
    }

    @Test("unloadAll drops everything and the next call reloads")
    func unloadAllThenReload() async throws {
        let b = FakeBridge()
        let e = BergamotEngine(bridge: b)
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        await e.unloadAll()
        #expect(await e.loadedKeys == [])
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "b")
        #expect(b.loads == ["en-ru", "en-ru"])
    }

    /// On iOS the library is linked into every build; a nil bridge stands for "no library" (macOS).
    @Test("missing library means unavailable and no bridge calls")
    func missingLibrary() async {
        let verifies = Recorder<String>()
        let e = BergamotEngine(bridge: nil, verify: { _, key in verifies.add(key) })
        #expect(!e.available)
        await #expect(throws: OfflineEngineUnavailableError(detail: "native library not loaded")) {
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "x")
        }
        #expect(verifies.all == [])
    }

    @Test("native load failure surfaces as unavailable exception with the native message")
    func loadFailureMessage() async {
        let e = BergamotEngine(bridge: FakeBridge(failLoadFor: ["en-ru"]))
        let error = await #expect(throws: OfflineEngineUnavailableError.self) {
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "x")
        }
        #expect(error?.detail == "load en-ru: fake error")
    }

    /// Android resolves its library lazily; on iOS there is nothing to resolve, but a trim of an
    /// untouched engine still makes no bridge call, and the first translation exactly one load.
    @Test("unloadAll before first use never loads the library")
    func unloadAllBeforeFirstUse() async throws {
        let b = FakeBridge()
        let e = BergamotEngine(bridge: b)
        await e.unloadAll()
        #expect(b.events == [], "trimming an untouched engine must not call the bridge")
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "hi")
        #expect(b.loads == ["en-ru"], "the first translation loads exactly once")
    }

    @Test("a failed load evicts resident models and retries once")
    func failedLoadEvictsAndRetries() async throws {
        let b = FakeBridge(failLoadFor: ["en-fr"])
        let e = BergamotEngine(bridge: b)
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        _ = try? await e.translate(packDir: dir("en-fr"), key: "en-fr", text: "b")
        #expect(b.loads == ["en-ru", "en-fr", "en-fr"])
        #expect(b.unloads == [1])
        #expect(await e.loadedKeys == [])
    }

    /// A memory warning arrives while a translation runs on the engine's thread: the actor queues
    /// the unload behind it, so it runs when that translation ends, never during it.
    @Test("unloadAll asked during a translation runs when it ends")
    func unloadAllDuringTranslation() async throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let b = FakeBridge(onTranslate: {
            entered.signal()
            _ = release.wait(timeout: .now() + 5)
        })
        let e = BergamotEngine(bridge: b)
        let translation = Task { try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "hi") }
        await waitOffPool(entered)
        let trim = Task { await e.unloadAll() }
        try await waitUntil { e.executor.queuedCount > 0 }  // the unload is queued behind the translation
        #expect(b.unloads == [], "the unload must not run during the translation")
        release.signal()
        #expect(try await translation.value == "en-ru:hi")
        await trim.value
        #expect(await e.loadedKeys == [], "a trim asked mid-translation must not be forgotten")
        #expect(b.unloads == [1])
        #expect(b.events.last == "unload 1")
    }

    @Test("a load failure drops the resident ceiling to one for the session")
    func loadFailureDropsCeiling() async throws {
        let b = FakeBridge(failFirstLoadFor: ["en-ru"])
        let e = BergamotEngine(bridge: b)
        #expect(try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a") == "en-ru:a",
                "the retry must rescue the call")
        #expect(await e.degraded, "the engine must report itself degraded")
        _ = try await e.translate(packDir: dir("en-de"), key: "en-de", text: "b")
        #expect(await e.loadedKeys == ["en-de"], "a degraded engine keeps one model, not two")
    }

    // MARK: iOS rules

    @Test("every bridge call and verify run on one thread named bergamot, not the main thread")
    func oneDedicatedThread() async throws {
        let b = FakeBridge(failFirstLoadFor: ["en-fr"], failTranslateOf: ["bad"])
        let verifyThreads = Recorder<ThreadInfo>()
        let e = BergamotEngine(bridge: b, verify: { _, _ in verifyThreads.add(.current) })
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        _ = try await e.translate(packDir: dir("en-de"), key: "en-de", text: "b")
        _ = try await e.translate(packDir: dir("en-fr"), key: "en-fr", text: "c")  // load fails, retried
        _ = try? await e.translate(packDir: dir("en-fr"), key: "en-fr", text: "bad")  // translate fails
        await e.unloadAll()
        let calls = b.threads + verifyThreads.all
        // 4 loads (en-fr's first fails), 4 translates, 3 unloads (en-ru and en-de when en-fr's load
        // fails, en-fr when its translate fails; unloadAll then finds nothing loaded), 3 verifies.
        #expect(calls.count == 14)
        #expect(calls.allSatisfy { $0.name == "bergamot" && !$0.isMain })
        #expect(Set(calls.map(\.id)).count == 1)
    }

    @Test("the engine's thread ends when the engine is released, after unloading its models")
    func threadEndsWithEngine() async throws {
        let b = FakeBridge()
        var engine: BergamotEngine? = BergamotEngine(bridge: b)
        _ = try await engine!.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        let ended = engine!.executor.endedCheck  // holds the thread's queue, not the executor
        #expect(!ended())
        engine = nil
        try await waitUntil(ended)
        #expect(ended())
        #expect(b.unloads == [1])
        #expect(b.threads.last?.name == "bergamot")
    }

    @Test("empty text returns empty without a bridge call")
    func emptyText() async throws {
        let b = FakeBridge()
        let verifies = Recorder<String>()
        let e = BergamotEngine(bridge: b, verify: { _, key in verifies.add(key) })
        #expect(try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "") == "")
        #expect(b.events == [])
        #expect(verifies.all == [])
    }

    @Test("a failed translate unloads the model and the next call loads it again")
    func failedTranslateReloads() async throws {
        let b = FakeBridge(failTranslateOf: ["bad"])
        let e = BergamotEngine(bridge: b)
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        let error = await #expect(throws: OfflineEngineUnavailableError.self) {
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")
        }
        #expect(error?.detail == "translate en-ru: fake error")
        #expect(b.unloads == [1])
        #expect(await e.loadedKeys == [])
        #expect(try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "b") == "en-ru:b")
        #expect(b.loads == ["en-ru", "en-ru"])
        #expect(await e.loadedKeys == ["en-ru"])
    }

    /// A verify that fails its call number `failing` (1-based), recording every call.
    private func verifyFailing(_ verifies: Recorder<String>, on failing: Int) -> @Sendable (URL, String) throws -> Void {
        { _, key in
            verifies.add(key)
            if verifies.all.count == failing { throw OfflinePackCorruptError(pair: BergamotEngine.pair(key)!) }
        }
    }

    @Test("two failures after fresh loads over a pack that fails its hash check call onCorrupt once and throw corrupt")
    func twoFreshFailuresAreCorrupt() async throws {
        let b = FakeBridge(failTranslateOf: ["bad"])
        let verifies = Recorder<String>()
        let corrupt = Recorder<String>()
        let e = BergamotEngine(bridge: b, verify: verifyFailing(verifies, on: 2),
                               onCorrupt: { key in corrupt.add(key) })
        await #expect(throws: OfflineEngineUnavailableError.self) {
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")
        }
        #expect(corrupt.all == [])
        #expect(verifies.all == ["en-ru"])
        await #expect(throws: OfflinePackCorruptError(pair: Self.enRu)) {
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")
        }
        #expect(corrupt.all == ["en-ru"])
        #expect(verifies.all == ["en-ru", "en-ru"], "the second fresh failure verifies the pack again")
        #expect(b.loads == ["en-ru", "en-ru"])
        #expect(b.unloads == [1, 2])
        // The replacement pack is verified again, and the count starts over.
        await #expect(throws: OfflineEngineUnavailableError.self) {
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")
        }
        #expect(corrupt.all == ["en-ru"])
        #expect(verifies.all == ["en-ru", "en-ru", "en-ru"])
    }

    /// Ruling R6: a hash-intact pack would download byte-identical; deleting it cannot help.
    @Test("two failures after fresh loads over a hash-intact pack delete nothing and throw unavailable, every time")
    func intactPackNeverCondemned() async throws {
        let b = FakeBridge(failTranslateOf: ["bad"])
        let verifies = Recorder<String>()
        let corrupt = Recorder<String>()
        let e = BergamotEngine(bridge: b, verify: { _, key in verifies.add(key) },
                               onCorrupt: { key in corrupt.add(key) })
        for call in 1...4 {
            let error = await #expect(throws: OfflineEngineUnavailableError.self, "call \(call)") {
                try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")
            }
            #expect(error?.detail == "translate en-ru: fake error", "call \(call)")
        }
        #expect(corrupt.all == [], "a pack that passes its hash check is never deleted")
        // The first load, then the second and the fourth failure (the count starts over after each).
        #expect(verifies.all == ["en-ru", "en-ru", "en-ru"])
        #expect(b.loads.count == 4)
        #expect(await e.degraded == false)
    }

    @Test("a success between two failures after fresh loads resets the count")
    func successResetsCount() async throws {
        let b = FakeBridge(failTranslateOf: ["bad"])
        let corrupt = Recorder<String>()
        let e = BergamotEngine(bridge: b, onCorrupt: { key in corrupt.add(key) })
        _ = try? await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")  // fresh load, fails
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "good")  // fresh load, works
        _ = try? await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")  // loaded model, fails
        await #expect(throws: OfflineEngineUnavailableError.self) {  // fresh load, fails: only the first in a row
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")
        }
        #expect(corrupt.all == [])
        #expect(b.loads.count == 3)
    }

    @Test("a key that is not a model pair is refused before verify, load or onCorrupt")
    func keyNotAPair() async throws {
        let b = FakeBridge()
        let verifies = Recorder<String>()
        let corrupt = Recorder<String>()
        let e = BergamotEngine(bridge: b, verify: { _, key in verifies.add(key) },
                               onCorrupt: { key in corrupt.add(key) })
        for key in ["xx-yy", "ru-de", "en"] {
            await #expect(throws: OfflineEngineUnavailableError(detail: "\(key) is not a model pair")) {
                try await e.translate(packDir: dir("xx-yy"), key: key, text: "a")
            }
        }
        #expect(b.events == [])
        #expect(verifies.all == [])
        #expect(corrupt.all == [])
    }

    @Test("a key is blocked while onCorrupt runs: calls for it wait for it to end, then throw corrupt without touching the bridge")
    func blockedWhileCondemned() async throws {
        let b = FakeBridge(failTranslateOf: ["bad"])
        let verifies = Recorder<String>()
        let corrupt = Recorder<String>()
        let order = Recorder<String>()
        let (entered, enteredSignal) = AsyncStream<Void>.makeStream()
        let (gate, gateOpen) = AsyncStream<Void>.makeStream()
        let e = BergamotEngine(bridge: b, verify: verifyFailing(verifies, on: 2), onCorrupt: { key in
            corrupt.add(key)
            enteredSignal.yield()
            for await _ in gate { break }
            order.add("onCorrupt done")
        })
        _ = try? await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")  // first fresh failure
        let p1 = Task { try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad") }
        for await _ in entered { break }  // P1 is now inside onCorrupt
        let eventsBefore = b.events
        let waiting = ["p2", "p3"].map { text in
            Task { () -> (any Error)? in
                defer { order.add("\(text) ended") }
                do {
                    _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: text)
                    return nil
                } catch {
                    return error
                }
            }
        }
        try await waitUntilAsync { await e.waitingForRemoval("en-ru") == 2 }
        gateOpen.yield()
        for task in waiting {
            #expect(await task.value as? OfflinePackCorruptError == OfflinePackCorruptError(pair: Self.enRu))
        }
        #expect(order.all.first == "onCorrupt done", "the waiting calls end after the removal: \(order.all)")
        #expect(b.events == eventsBefore, "no bridge call for a blocked key")
        #expect(verifies.all == ["en-ru", "en-ru"], "no verify for a blocked key (only P1's own re-check)")
        #expect(corrupt.all == ["en-ru"])
        #expect(await e.degraded == false)
        await #expect(throws: OfflinePackCorruptError(pair: Self.enRu)) { try await p1.value }
        #expect(try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "ok") == "en-ru:ok")
        #expect(verifies.all == ["en-ru", "en-ru", "en-ru"], "the replacement is verified again")
        #expect(corrupt.all == ["en-ru"])
    }

    @Test("delete unloads the key's model only, runs the removal, and the next call verifies and loads again")
    func deleteForgetsTheKey() async throws {
        let b = FakeBridge()
        let e = BergamotEngine(bridge: b, verify: { _, key in b.record("verify \(key)") })
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")  // handle 1
        _ = try await e.translate(packDir: dir("en-de"), key: "en-de", text: "b")  // handle 2
        await e.delete("en-ru") { b.record("remove en-ru") }
        #expect(await e.loadedKeys == ["en-de"])
        #expect(try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "c") == "en-ru:c")
        #expect(b.events.filter { !$0.hasPrefix("translate") } == [
            "verify en-ru", "load en-ru", "verify en-de", "load en-de",
            "unload 1", "remove en-ru", "verify en-ru", "load en-ru",
        ])
        #expect(await e.loadedKeys == ["en-de", "en-ru"])
    }

    @Test("a delete asked while onCorrupt runs for the key starts after it ends")
    func deleteWaitsForCondemn() async throws {
        let order = Recorder<String>()
        let (entered, enteredSignal) = AsyncStream<Void>.makeStream()
        let (gate, gateOpen) = AsyncStream<Void>.makeStream()
        let e = BergamotEngine(bridge: FakeBridge(), verify: { _, key in
            throw OfflinePackCorruptError(pair: BergamotEngine.pair(key)!)
        }, onCorrupt: { _ in
            enteredSignal.yield()
            for await _ in gate { break }
            order.add("onCorrupt done")
        })
        let call = Task { try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a") }
        for await _ in entered { break }
        let deletion = Task { await e.delete("en-ru") { order.add("remove") } }
        try await waitUntilAsync { await e.waitingForRemoval("en-ru") == 1 }
        gateOpen.yield()
        await deletion.value
        _ = try? await call.value
        #expect(order.all == ["onCorrupt done", "remove"])
    }

    @Test("a call for a key being deleted waits for the removal and throws corrupt; onCorrupt is not run")
    func callDuringDelete() async throws {
        let b = FakeBridge()
        let corrupt = Recorder<String>()
        let (entered, enteredSignal) = AsyncStream<Void>.makeStream()
        let (gate, gateOpen) = AsyncStream<Void>.makeStream()
        let e = BergamotEngine(bridge: b, onCorrupt: { key in corrupt.add(key) })
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        let deletion = Task {
            await e.delete("en-ru") {
                enteredSignal.yield()
                for await _ in gate { break }
            }
        }
        for await _ in entered { break }
        let call = Task { try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "b") }
        try await waitUntilAsync { await e.waitingForRemoval("en-ru") == 1 }
        gateOpen.yield()
        await deletion.value
        await #expect(throws: OfflinePackCorruptError(pair: Self.enRu)) { try await call.value }
        #expect(corrupt.all == [])
        #expect(b.loads == ["en-ru"], "nothing loads a pack being deleted")
    }

    @Test("a failed load between two failures after fresh loads resets the count")
    func failedLoadResetsCount() async throws {
        let b = FakeBridge(failTranslateOf: ["bad"], failLoadNumbers: [2])  // the second load fails once
        let corrupt = Recorder<String>()
        let verifies = Recorder<String>()
        // Every check after the first fails: only the count decides whether the pack is checked again.
        let e = BergamotEngine(bridge: b, verify: { _, key in
            verifies.add(key)
            if verifies.all.count > 1 { throw OfflinePackCorruptError(pair: Self.enRu) }
        }, onCorrupt: { key in corrupt.add(key) })
        _ = try? await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")  // fresh load, fails
        await #expect(throws: OfflineEngineUnavailableError.self) {  // load fails, retry loads, translate fails
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")
        }
        #expect(corrupt.all == [])
        #expect(b.loads == ["en-ru", "en-ru", "en-ru"])
        await #expect(throws: OfflinePackCorruptError(pair: Self.enRu)) {  // two in a row now
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "bad")
        }
    }

    @Test("a ceiling below one is read as one")
    func ceilingClamped() async throws {
        let b = FakeBridge()
        let e = BergamotEngine(bridge: b, maxLoaded: 0)
        #expect(try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a") == "en-ru:a")
        _ = try await e.translate(packDir: dir("en-de"), key: "en-de", text: "b")
        #expect(await e.loadedKeys == ["en-de"])
    }

    @Test("the engine's thread runs at user-initiated quality of service with a 2 MB stack")
    func threadQoSAndStack() async throws {
        let b = FakeBridge()
        let e = BergamotEngine(bridge: b)
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        let info = try #require(b.threads.first)
        #expect(info.qos == QOS_CLASS_USER_INITIATED.rawValue)
        // The system reports the stack with its guard page (2 MB + 16 KB); the default is 512 KB.
        #expect(info.stackSize >= 2 << 20 && info.stackSize < 3 << 20, "stack: \(info.stackSize)")
    }

    @Test("verify runs once per key per engine, before the key's first load")
    func verifyOncePerKey() async throws {
        let b = FakeBridge()
        let e = BergamotEngine(bridge: b, verify: { packDir, key in
            #expect(packDir == URL(fileURLWithPath: "/packs/\(key)"))
            b.record("verify \(key)")
        })
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "b")
        await e.unloadAll()
        _ = try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "c")
        _ = try await e.translate(packDir: dir("en-de"), key: "en-de", text: "d")
        #expect(b.events.filter { !$0.hasPrefix("translate") } == [
            "verify en-ru", "load en-ru", "unload 1", "load en-ru", "verify en-de", "load en-de",
        ])
    }

    @Test("a verify that throws calls onCorrupt, rethrows its error and loads nothing; the next use verifies again")
    func verifyFailure() async throws {
        let b = FakeBridge()
        let verifies = Recorder<String>()
        let corrupt = Recorder<String>()
        let e = BergamotEngine(bridge: b, verify: { _, key in
            verifies.add(key)
            if verifies.all.count == 1 { throw OfflinePackCorruptError(pair: Self.enRu) }
        }, onCorrupt: { key in corrupt.add(key) })
        await #expect(throws: OfflinePackCorruptError(pair: Self.enRu)) {
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        }
        #expect(corrupt.all == ["en-ru"])
        #expect(b.events == [])
        #expect(try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "b") == "en-ru:b")
        #expect(verifies.all == ["en-ru", "en-ru"])
    }

    @Test("an error other than corrupt from verify passes through as it is")
    func verifyOtherError() async {
        struct Unreadable: Error, Equatable {}
        let corrupt = Recorder<String>()
        let e = BergamotEngine(bridge: FakeBridge(), verify: { _, _ in throw Unreadable() },
                               onCorrupt: { key in corrupt.add(key) })
        await #expect(throws: Unreadable()) {
            try await e.translate(packDir: dir("en-ru"), key: "en-ru", text: "a")
        }
        #expect(corrupt.all == ["en-ru"])
    }

    @Test("a key names its model pair")
    func pairFromKey() {
        #expect(BergamotEngine.pair("en-ru") == Self.enRu)
        #expect(BergamotEngine.pair("ru-de") == nil)  // no English side
        #expect(BergamotEngine.pair("en") == nil)
        #expect(BergamotEngine.pair("en-ru-x") == nil)
        #expect(BergamotEngine.pair("xx-ru") == nil)  // no such language
    }
}

// MARK: Fakes and helpers

/// The thread a call ran on.
private struct ThreadInfo: Hashable, Sendable {
    let name: String?
    let isMain: Bool
    let id: UInt
    let qos: UInt32
    let stackSize: Int

    static var current: ThreadInfo {
        ThreadInfo(name: Thread.current.name, isMain: Thread.isMainThread, id: UInt(bitPattern: pthread_self()),
                   qos: qos_class_self().rawValue, stackSize: pthread_get_stacksize_np(pthread_self()))
    }
}

/// Values appended from any thread.
private final class Recorder<T: Sendable>: Sendable {
    private let values = Mutex<[T]>([])
    func add(_ value: T) { values.withLock { $0.append(value) } }
    var all: [T] { values.withLock { $0 } }
}

/// `BergamotEngineTest.kt`'s FakeBridge: the key is read from the pack path in the YAML, handles are
/// 1, 2, 3…, a translation is `"<key>:<text>"`. Texts in `failTranslateOf` fail; `lastError()` is
/// "fake error". Records every call with the thread it ran on.
private final class FakeBridge: NativeBridge {
    private struct State {
        var events: [String] = []
        var loads: [String] = []
        var unloads: [Int64] = []
        var threads: [ThreadInfo] = []
        var next: Int64 = 1
        var byHandle: [Int64: String] = [:]
        var failOnce: Set<String>
    }

    private let state: Mutex<State>
    private let failLoadFor: Set<String>
    private let failLoadNumbers: Set<Int>
    private let failTranslateOf: Set<String>
    private let onTranslate: @Sendable () -> Void

    /// `failLoadNumbers`: the load calls (1-based, counting every key) that fail.
    init(failLoadFor: Set<String> = [], failFirstLoadFor: Set<String> = [], failTranslateOf: Set<String> = [],
         failLoadNumbers: Set<Int> = [], onTranslate: @escaping @Sendable () -> Void = {}) {
        state = Mutex(State(failOnce: failFirstLoadFor))
        self.failLoadFor = failLoadFor
        self.failLoadNumbers = failLoadNumbers
        self.failTranslateOf = failTranslateOf
        self.onTranslate = onTranslate
    }

    var events: [String] { state.withLock { $0.events } }
    var loads: [String] { state.withLock { $0.loads } }
    var unloads: [Int64] { state.withLock { $0.unloads } }
    var threads: [ThreadInfo] { state.withLock { $0.threads } }

    /// Adds an event of the test's own (a verify) to the call log.
    func record(_ event: String) { state.withLock { $0.events.append(event) } }

    func load(configYaml: String) -> Int64 {
        let key = String(configYaml.firstMatch(of: /\/([a-z]{2}-[a-z]{2})\//)!.output.1)
        let thread = ThreadInfo.current
        return state.withLock { s in
            s.events.append("load \(key)")
            s.loads.append(key)
            s.threads.append(thread)
            if failLoadFor.contains(key) || s.failOnce.remove(key) != nil || failLoadNumbers.contains(s.loads.count) {
                return 0
            }
            let handle = s.next
            s.next += 1
            s.byHandle[handle] = key
            return handle
        }
    }

    func translate(handle: Int64, text: String) -> String? {
        onTranslate()
        let thread = ThreadInfo.current
        return state.withLock { s in
            s.events.append("translate \(handle) \(text)")
            s.threads.append(thread)
            if failTranslateOf.contains(text) { return nil }
            return s.byHandle[handle].map { "\($0):\(text)" }
        }
    }

    func unload(handle: Int64) {
        let thread = ThreadInfo.current
        state.withLock { s in
            s.events.append("unload \(handle)")
            s.unloads.append(handle)
            s.threads.append(thread)
            s.byHandle[handle] = nil
        }
    }

    func lastError() -> String { "fake error" }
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

/// Polls an actor-bound `condition` until it holds; fails after 5 s.
private func waitUntilAsync(_ condition: @Sendable () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while await !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("condition not met within 5 s")
            return
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

/// Polls `condition` until it holds; fails after 5 s.
private func waitUntil(_ condition: @Sendable () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("condition not met within 5 s")
            return
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

#if canImport(BergamotKit)
private let packsRoot: String? = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"].flatMap { $0.isEmpty ? nil : $0 }

/// The engine over the real bridge (simulator, needs `TEST_RUNNER_BERGAMOT_PACKS`).
@Suite(.serialized, .enabled(if: packsRoot != nil,
                             "BERGAMOT_PACKS is unset: run ios/tools/bergamot/fetch-pack.sh en de and pass TEST_RUNNER_BERGAMOT_PACKS"))
struct BergamotEngineBridgeTests {
    static let enDe = ModelPair(source: .english, target: .german)!

    var enDeDir: URL { URL(fileURLWithPath: packsRoot!).appendingPathComponent("ende") }

    @Test("the linked library is available and translates en→de")
    func translatesEnglishToGerman() async throws {
        let e = BergamotEngine()
        #expect(e.available)
        let out = try await e.translate(packDir: enDeDir, key: "en-de", text: "Good morning, my friend.")
        #expect(out.contains("Morgen"), "got: \(out)")
    }

    /// The pack passed its check at the first load and was damaged on disk afterwards: the second
    /// fresh failure checks it again (ruling R6), finds the damage and condemns it.
    @Test("a model.bin truncated after its check: unavailable, then corrupt with onCorrupt run; a good pack still translates")
    func truncatedModel() async throws {
        try await withTempDir { root in
            let bad = root.appendingPathComponent("en-de")
            try FileManager.default.copyItem(at: enDeDir, to: bad)  // never touch the shared test pack
            let goodHash = try BergamotModelStore.sha256(enDeDir.appendingPathComponent("model.bin"))
            let corrupt = Recorder<String>()
            let e = BergamotEngine(verify: { packDir, key in
                guard try BergamotModelStore.sha256(packDir.appendingPathComponent("model.bin")) == goodHash else {
                    throw OfflinePackCorruptError(pair: BergamotEngine.pair(key)!)
                }
            }, onCorrupt: { key in corrupt.add(key) })
            let first = try await e.translate(packDir: bad, key: "en-de", text: "Good morning, my friend.")
            #expect(first.contains("Morgen"), "got: \(first)")
            await e.unloadAll()
            let model = try FileHandle(forWritingTo: bad.appendingPathComponent("model.bin"))
            try model.truncate(atOffset: 4096)
            try model.close()

            await #expect(throws: OfflineEngineUnavailableError.self) {
                try await e.translate(packDir: bad, key: "en-de", text: "Good morning, my friend.")
            }
            #expect(corrupt.all == [])
            await #expect(throws: OfflinePackCorruptError(pair: Self.enDe)) {
                try await e.translate(packDir: bad, key: "en-de", text: "Good morning, my friend.")
            }
            #expect(corrupt.all == ["en-de"])
            #expect(await e.loadedKeys == [])

            let out = try await e.translate(packDir: enDeDir, key: "en-de", text: "Good morning, my friend.")
            #expect(out.contains("Morgen"), "got: \(out)")
        }
    }
}
#endif
