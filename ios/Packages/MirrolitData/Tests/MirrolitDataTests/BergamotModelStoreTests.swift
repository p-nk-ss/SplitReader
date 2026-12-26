import CryptoKit
import Foundation
import MirrolitCore
import Synchronization
import Testing
@testable import MirrolitData

/// The store is the only code that turns a manifest entry into files on disk: resume from where a
/// cut download stopped, never leave a half pack installed, refuse to start without room, treat a
/// bad hash as "delete, retry once, then give up", one writer per pair. Port of
/// `BergamotModelStoreTest.kt` (same fixture), plus the iOS rules ("Differs from Android" 7, 8, 11)
/// and Review Focus 1–3.
@Suite(.timeLimit(.minutes(1)))
struct BergamotModelStoreTests {
    static let enRu = ModelPair(source: .english, target: .russian)!
    static let enJa = ModelPair(source: .english, target: .japanese)!

    /// 10,000 seeded random bytes: incompressible, so the gz body is ~10 KB and a cut is mid-transfer.
    static let modelBytes = seededBytes(10_000, seed: 1, alphabet: nil)
    static let vocabBytes = Data("vocab".utf8)
    static let lexBytes = Data("lex".utf8)
    static let trgBytes = Data("trg".utf8)
    static let badHash = String(repeating: "0", count: 64)

    static func seededBytes(_ count: Int, seed: UInt64, alphabet: Int?) -> Data {
        var state = seed
        func next() -> UInt64 {   // SplitMix64
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        return Data((0..<count).map { _ in
            let value = next()
            return alphabet.map { UInt8(ascii: "a") + UInt8(value % UInt64($0)) } ?? UInt8(truncatingIfNeeded: value)
        })
    }

    static func gz(_ data: Data) -> Data { GunzipTests.gzip(data) }

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func manifest(sha: String? = nil, model: Data = modelBytes, targetVocab: Bool = false,
                         target: String = "ru") -> BergamotManifest {
        let trg = targetVocab ? #","targetVocab":{"path":"models/t.gz"}"# : ""
        let json = """
        {"version":1,"baseUrl":"https://bucket","packs":[{"source":"en","target":"\(target)","architecture":"base-memory",
        "model":{"path":"models/m.gz","size":\(model.count),"sha256":"\(sha ?? sha256(model))"},
        "vocab":{"path":"models/v.gz"}\(trg),"shortlist":{"path":"models/l.gz"}}]}
        """
        return try! BergamotManifest.parse(Data(json.utf8))
    }

    static func bodies(model: Data = modelBytes) -> [String: Data] {
        ["https://bucket/models/m.gz": gz(model), "https://bucket/models/v.gz": gz(vocabBytes),
         "https://bucket/models/l.gz": gz(lexBytes), "https://bucket/models/t.gz": gz(trgBytes)]
    }

    static func fetcher(cutAfter: Int64 = -1, modelOnce: Data? = nil, ignoresRange: Bool = false,
                        reportsLength: Bool = false, model: Data = modelBytes) -> FakePackFetcher {
        FakePackFetcher(bodies: bodies(model: model), cutAfter: cutAfter, modelOnce: modelOnce,
                        ignoresRange: ignoresRange, reportsLength: reportsLength)
    }

    static func store(_ root: URL, _ fetcher: FakePackFetcher, manifest: BergamotManifest = manifest(),
                      space: Int64 = .max, clock: any Clock<Duration> = ContinuousClock()) -> BergamotModelStore {
        BergamotModelStore(rootDir: root, manifest: manifest, fetcher: fetcher, usableSpace: { _ in space }, clock: clock)
    }

    struct Outcome: Sendable {
        var values: [Float] = []
        var error: (any Error)?
        var isMonotonic: Bool { zip(values, values.dropFirst()).allSatisfy { $0 <= $1 } }
    }

    /// Collects the whole stream (or until `stop` says so).
    static func collect(_ stream: AsyncThrowingStream<Float, any Error>,
                        stop: @Sendable (Float) -> Bool = { _ in false }) async -> Outcome {
        var outcome = Outcome()
        do {
            for try await value in stream {
                outcome.values.append(value)
                if stop(value) { break }
            }
        } catch {
            outcome.error = error
        }
        return outcome
    }

    /// Spins (yielding) until `condition` holds; ends when the test is cancelled (its time limit),
    /// so a broken store fails the test instead of hanging the run.
    static func until(_ condition: () -> Bool) async {
        while !condition() && !Task.isCancelled { await Task.yield() }
    }

    /// `task.value`, cancelling `task` when the test is cancelled (its time limit).
    static func value<T: Sendable>(_ task: Task<T, Never>) async -> T {
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    static func firstInstalled(_ store: BergamotModelStore) async -> [ModelPair] {
        for await packs in store.installed() { return packs.map(\.pair) }
        return []
    }

    static func modelOnDisk(_ store: BergamotModelStore, _ pair: ModelPair = enRu) -> Data? {
        try? Data(contentsOf: store.packDir(pair).appendingPathComponent(BergamotModelStore.model))
    }

    // MARK: Ports of BergamotModelStoreTest.kt

    @Test("downloads all three files, verifies hash, marks installed")
    func downloadsAll() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher())
            let outcome = await Self.collect(s.ensure(Self.enRu))
            #expect(outcome.error == nil)
            #expect(s.isInstalled(Self.enRu))
            #expect(outcome.values.last == 1)
            #expect(outcome.isMonotonic)
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
        }
    }

    @Test("two concurrent ensures of the same pack download it once and both succeed")
    func concurrentOnce() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let gate = fetcher.pause("m.gz", atChunk: 1)
            let s = Self.store(root, fetcher)
            let a = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            let b = Task { await Self.collect(s.ensure(Self.enRu)) }
            await Self.until { s.queuedCount(Self.enRu) == 1 }
            gate.open()
            #expect(await Self.value(a).values.last == 1)
            #expect(await Self.value(b).values.last == 1)
            #expect(s.isInstalled(Self.enRu))
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
            #expect(fetcher.fetches(endingWith: "m.gz") == 1, "the model is fetched once")
        }
    }

    @Test("a caller waiting on a running download sees its progress")
    func waiterSeesProgress() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let gate = fetcher.pause("m.gz", atChunk: 2)
            let s = Self.store(root, fetcher)
            let a = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            let b = Task { await Self.collect(s.ensure(Self.enRu)) }
            await Self.until { s.queuedCount(Self.enRu) == 1 }
            gate.open()
            _ = await Self.value(a)
            let waited = await Self.value(b)
            // More than the value it found on arriving: it follows the download while it waits.
            #expect(waited.values.filter { $0 > 0 && $0 < 1 }.count >= 2, "waiter saw in-flight progress: \(waited.values)")
            #expect(waited.isMonotonic)
            #expect(waited.values.last == 1)
        }
    }

    /// A corrupt failure is shared (no takeover), so the takeover here follows a cut; the server then
    /// ignores Range, so the waiter's own attempt starts over from 0 after mirroring the leader.
    @Test("a waiter's progress never goes backwards when it takes over after a failure")
    func waiterMonotonicAfterFailure() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher(cutAfter: 5000, ignoresRange: true)
            let gate = fetcher.pause("m.gz", atChunk: 4)
            let s = Self.store(root, fetcher)
            let a = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            let b = Task { await Self.collect(s.ensure(Self.enRu)) }
            await Self.until { s.queuedCount(Self.enRu) == 1 }
            gate.open()
            #expect(await Self.value(a).error is OfflinePackDownloadError)
            let waited = await Self.value(b)
            #expect(waited.values.last == 1)
            #expect(fetcher.offsets.prefix(3) == [0, 4096, 0], "the waiter took over: \(fetcher.offsets)")
            #expect(waited.isMonotonic, "the takeover never goes backwards: \(waited.values)")
        }
    }

    /// Ruling R3: the leader's cancellation is not the waiter's; the waiter takes over and resumes.
    @Test("a waiter resumes from the bytes a cancelled download left behind")
    func waiterResumesAfterCancelledLeader() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let gate = fetcher.pause("m.gz", atChunk: 4)   // after 4,096 bytes: progress > 0.3
            let s = Self.store(root, fetcher)
            let leader = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            let waiter = Task { await Self.collect(s.ensure(Self.enRu)) }
            await Self.until { s.queuedCount(Self.enRu) == 1 }
            leader.cancel()
            gate.open()
            #expect(await Self.value(leader).values.contains { $0 > 0.3 })
            let waited = await Self.value(waiter)
            #expect(waited.error == nil, "the waiter never sees the leader's cancellation: \(String(describing: waited.error))")
            #expect(waited.values.last == 1)
            #expect(s.isInstalled(Self.enRu))
            #expect(fetcher.offsets.contains { $0 > 0 }, "resumed with a Range offset: \(fetcher.offsets)")
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
        }
    }

    @Test("when the running download fails, a waiting caller makes its own attempt")
    func waiterRetriesAfterCut() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher(cutAfter: 3000)
            let gate = fetcher.pause("m.gz", atChunk: 1)
            let s = Self.store(root, fetcher)
            let a = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            let b = Task { await Self.collect(s.ensure(Self.enRu)) }
            await Self.until { s.queuedCount(Self.enRu) == 1 }
            gate.open()
            #expect(await Self.value(a).error is OfflinePackDownloadError, "first download was cut")
            let waited = await Self.value(b)
            #expect(waited.values.last == 1)
            #expect(s.isInstalled(Self.enRu))
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
        }
    }

    @Test("a waiter shares a corrupt failure instead of downloading the pack again")
    func waiterSharesCorrupt() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let gate = fetcher.pause("m.gz", atChunk: 0)
            let s = Self.store(root, fetcher, manifest: Self.manifest(sha: Self.badHash))
            let a = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            let b = Task { await Self.collect(s.ensure(Self.enRu)) }
            await Self.until { s.queuedCount(Self.enRu) == 1 }
            gate.open()
            #expect(await Self.value(a).error as? OfflinePackCorruptError == OfflinePackCorruptError(pair: Self.enRu))
            #expect(await Self.value(b).error as? OfflinePackCorruptError == OfflinePackCorruptError(pair: Self.enRu))
            // The leader's attempt and its one retry; the waiter fetched nothing.
            #expect(fetcher.fetches(endingWith: "m.gz") == 2)
        }
    }

    @Test("a waiter arriving mid-download shares its corrupt failure too")
    func lateWaiterSharesCorrupt() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let gate = fetcher.pause("m.gz", atChunk: 3)
            let s = Self.store(root, fetcher, manifest: Self.manifest(sha: Self.badHash))
            let a = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            let b = Task { await Self.collect(s.ensure(Self.enRu)) }
            await Self.until { s.queuedCount(Self.enRu) == 1 }
            gate.open()
            #expect(await Self.value(a).error is OfflinePackCorruptError)
            #expect(await Self.value(b).error is OfflinePackCorruptError)
            #expect(fetcher.fetches(endingWith: "m.gz") == 2)
        }
    }

    @Test("asking again after a corrupt failure makes a new attempt")
    func askAgainAfterCorrupt() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher, manifest: Self.manifest(sha: Self.badHash))
            #expect(await Self.collect(s.ensure(Self.enRu)).error is OfflinePackCorruptError)
            #expect(await Self.collect(s.ensure(Self.enRu)).error is OfflinePackCorruptError)
            #expect(fetcher.fetches(endingWith: "m.gz") == 4)
        }
    }

    @Test("a cut transfer is resumed from the bytes already on disk")
    func cutResumes() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher(cutAfter: 2048)
            let s = Self.store(root, fetcher)
            _ = await Self.collect(s.ensure(Self.enRu))
            #expect(!s.isInstalled(Self.enRu))
            #expect(await Self.collect(s.ensure(Self.enRu)).error == nil)
            #expect(s.isInstalled(Self.enRu))
            #expect(fetcher.offsets.contains { $0 > 0 }, "second attempt resumed, offsets=\(fetcher.offsets)")
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
        }
    }

    @Test("interrupted download leaves nothing in the final pack directory")
    func interruptedLeavesNothing() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher(cutAfter: 100))
            let error = await Self.collect(s.ensure(Self.enRu)).error
            let download = try #require(error as? OfflinePackDownloadError)
            #expect(download.cause is URLError, "the fetcher's error is kept as the cause")
            let names = try FileManager.default.contentsOfDirectory(atPath: s.packDir(Self.enRu).path)
            // Only the version stamp: no model/vocab/shortlist, and above all no marker.
            #expect(names.filter { !$0.hasSuffix(".part") } == [BergamotModelStore.stamp])
        }
    }

    @Test("bad hash is retried once and then succeeds")
    func badHashRetried() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher(modelOnce: Self.gz(Data(Self.modelBytes.reversed())))
            let s = Self.store(root, fetcher)
            let outcome = await Self.collect(s.ensure(Self.enRu))
            #expect(s.isInstalled(Self.enRu))
            // model, model retry (part deleted → from 0), vocab, shortlist
            #expect(fetcher.offsets == [0, 0, 0, 0])
            #expect(outcome.isMonotonic, "progress went backwards: \(outcome.values)")
        }
    }

    @Test("persistent bad hash surfaces as corrupt after the retry")
    func persistentBadHash() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher(), manifest: Self.manifest(sha: Self.badHash))
            #expect(await Self.collect(s.ensure(Self.enRu)).error is OfflinePackCorruptError)
            #expect(!s.isInstalled(Self.enRu))
        }
    }

    @Test("refuses to start without twice the uncompressed size free")
    func refusesWithoutSpace() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher, space: Int64(Self.modelBytes.count) * 2 - 1)
            let error = await Self.collect(s.ensure(Self.enRu)).error
            #expect(error as? InsufficientStorageError == InsufficientStorageError(neededBytes: 20_000))
            #expect(fetcher.offsets.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: s.packDir(Self.enRu).path))
        }
    }

    /// Production's root does not exist before the first download; measuring a missing path refused
    /// every first pack. Uses the real probe.
    @Test("space is measured on the filesystem even when the root directory does not exist yet")
    func spaceOnMissingRoot() async throws {
        try await withTempDir { tmp in
            let missingRoot = tmp.appendingPathComponent("not-created-yet", isDirectory: true)
            #expect(!FileManager.default.fileExists(atPath: missingRoot.path))
            let s = BergamotModelStore(rootDir: missingRoot, manifest: Self.manifest(), fetcher: Self.fetcher())
            let error = await Self.collect(s.ensure(Self.enRu)).error
            #expect(error == nil, "free space must come from the real filesystem, not a missing path")
            #expect(s.isInstalled(Self.enRu))
        }
    }

    @Test("a pack with a target vocab downloads four files")
    func targetVocabPack() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher(), manifest: Self.manifest(targetVocab: true, target: "ja"))
            #expect(await Self.collect(s.ensure(Self.enJa)).error == nil)
            #expect(s.isInstalled(Self.enJa))
            let trg = try Data(contentsOf: s.packDir(Self.enJa).appendingPathComponent(BergamotModelStore.targetVocab))
            #expect(trg == Self.trgBytes)
        }
    }

    @Test("delete removes the pack and installed() reflects it")
    func deleteRemoves() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher())
            _ = await Self.collect(s.ensure(Self.enRu))
            #expect(await Self.firstInstalled(s) == [Self.enRu])
            await s.delete(Self.enRu)
            #expect(!s.isInstalled(Self.enRu))
            #expect(await Self.firstInstalled(s) == [])
        }
    }

    @Test("installed() lists the pack as soon as ensure reaches 1f")
    func installedAtOne() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher())
            #expect(await Self.firstInstalled(s) == [])   // the list is known (and empty) before
            _ = await Self.collect(s.ensure(Self.enRu), stop: { $0 >= 1 })
            #expect(await Self.firstInstalled(s) == [Self.enRu])
        }
    }

    @Test("a pack installed under an older manifest version is re-downloaded")
    func olderVersionRedownloaded() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher)
            let dir = s.packDir(Self.enRu)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("stale v0 model".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.model))
            try Data("0".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.marker))
            #expect(!s.isInstalled(Self.enRu), "a marker from manifest v0 is not installed under v1")
            _ = await Self.collect(s.ensure(Self.enRu))
            #expect(!fetcher.offsets.isEmpty, "the stale pack is downloaded again")
            #expect(s.isInstalled(Self.enRu))
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
        }
    }

    @Test("a leftover part file with no matching version stamp is not resumed")
    func leftoverPartWithoutStamp() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher)
            let dir = s.packDir(Self.enRu)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(count: 2048).write(to: dir.appendingPathComponent(BergamotModelStore.model + ".gz.part"))
            _ = await Self.collect(s.ensure(Self.enRu))
            #expect(fetcher.offsets.first == 0)
            #expect(s.isInstalled(Self.enRu))
        }
    }

    @Test("constructing the store does not walk the disk")
    func constructorDoesNoIO() async throws {
        try await withTempDir { tmp in
            let root = tmp.appendingPathComponent("packs", isDirectory: true)
            let s = Self.store(root, Self.fetcher())
            #expect(s.scanCount == 0, "the constructor must not list the pack root")
            #expect(!FileManager.default.fileExists(atPath: root.path), "nor create it")
            _ = await Self.firstInstalled(s)
            #expect(s.scanCount > 0, "collecting installed() is what scans")
        }
    }

    // MARK: iOS rules and Review Focus 1–3

    /// Review Focus 1 (Task 7 review): a kill mid-gunzip leaves a whole `.part`; resuming it asks for
    /// a range past the end, which a server answers 416. Start over from 0 instead of failing forever.
    @Test("a complete part left by a killed gunzip is fetched again from 0 after a 416")
    func completePartRestartsAfter416() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher)
            let dir = s.packDir(Self.enRu)
            let whole = Self.gz(Self.modelBytes)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("1".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.stamp))
            try whole.write(to: dir.appendingPathComponent(BergamotModelStore.model + ".gz.part"))
            try Data("half".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.model + ".tmp.inflating"))
            let outcome = await Self.collect(s.ensure(Self.enRu))
            #expect(outcome.error == nil, "\(String(describing: outcome.error))")
            #expect(fetcher.offsets == [Int64(whole.count), 0, 0, 0])
            #expect(s.isInstalled(Self.enRu))
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
        }
    }

    @Test("a leftover tmp from a killed gunzip is discarded and the file re-inflated")
    func leftoverTmpDiscarded() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher)
            let dir = s.packDir(Self.enRu)
            let whole = Self.gz(Self.modelBytes)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("1".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.stamp))
            try whole.prefix(4096).write(to: dir.appendingPathComponent(BergamotModelStore.model + ".gz.part"))
            try Data("garbage".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.model + ".tmp"))
            try Data("garbage".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.model + ".tmp.inflating"))
            // Killed after the vocab's rename and before its part was removed.
            try Self.vocabBytes.write(to: dir.appendingPathComponent(BergamotModelStore.vocab))
            try Data("stale".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.vocab + ".gz.part"))
            #expect(await Self.collect(s.ensure(Self.enRu)).error == nil)
            #expect(fetcher.offsets == [4096, 0], "the vocab is reused, the model resumed")
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
            try s.verify(Self.enRu)   // hashes.v1 covers the reused vocab too
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            #expect(!names.contains { $0.hasSuffix(".tmp") || $0.hasSuffix(".inflating") || $0.hasSuffix(".part") }, "\(names)")
            #expect(await Self.firstInstalled(s) == [Self.enRu])
        }
    }

    @Test("a 200 with an HTML body for the model is corrupt after one retry and nothing is installed")
    func htmlBodyIsCorrupt() async throws {
        try await withTempDir { root in
            var bodies = Self.bodies()
            bodies["https://bucket/models/m.gz"] = Data("<html><body>Sign in to Wi-Fi</body></html>".utf8)
            let fetcher = FakePackFetcher(bodies: bodies)
            let s = Self.store(root, fetcher)
            let error = await Self.collect(s.ensure(Self.enRu)).error
            #expect(error as? OfflinePackCorruptError == OfflinePackCorruptError(pair: Self.enRu))
            #expect(fetcher.fetches(endingWith: "m.gz") == 2)
            #expect(!s.isInstalled(Self.enRu))
            let names = try FileManager.default.contentsOfDirectory(atPath: s.packDir(Self.enRu).path)
            #expect(names == [BergamotModelStore.stamp], "\(names)")
        }
    }

    @Test("a server that ignores Range restarts the file from 0 and never appends")
    func rangeIgnoredRestarts() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher(ignoresRange: true)
            let s = Self.store(root, fetcher)
            let dir = s.packDir(Self.enRu)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("1".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.stamp))
            try Self.gz(Self.modelBytes).prefix(2048).write(to: dir.appendingPathComponent(BergamotModelStore.model + ".gz.part"))
            #expect(await Self.collect(s.ensure(Self.enRu)).error == nil)
            #expect(fetcher.offsets == [2048, 0, 0, 0])
            #expect(fetcher.fetches(endingWith: "m.gz") == 2, "no corrupt retry: nothing was appended")
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
        }
    }

    @Test("hashes.v1 lists every installed file with its real hash")
    func hashesListing() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher(), manifest: Self.manifest(targetVocab: true, target: "ja"))
            _ = await Self.collect(s.ensure(Self.enJa))
            let text = try String(contentsOf: s.packDir(Self.enJa).appendingPathComponent(BergamotModelStore.hashes), encoding: .utf8)
            #expect(text == """
            \(Self.sha256(Self.modelBytes))  model.bin
            \(Self.sha256(Self.vocabBytes))  vocab.spm
            \(Self.sha256(Self.trgBytes))  vocab.trg.spm
            \(Self.sha256(Self.lexBytes))  lex.s2t.bin

            """)
        }
    }

    @Test("verify passes on a freshly installed pack")
    func verifyFresh() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher())
            _ = await Self.collect(s.ensure(Self.enRu))
            try s.verify(Self.enRu)
        }
    }

    enum Damage: String, CaseIterable, Sendable {
        case truncatedModel, flippedShortlistByte, missingVocab, missingHashes, extraLine
    }

    /// Review Focus 3 and ruling P1: `verify` only throws; `markCorrupt` deletes.
    @Test("a damaged pack fails verify and markCorrupt removes it", arguments: Damage.allCases)
    func verifyDamaged(_ damage: Damage) async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher())
            _ = await Self.collect(s.ensure(Self.enRu))
            #expect(await Self.firstInstalled(s) == [Self.enRu])
            let dir = s.packDir(Self.enRu)
            let fm = FileManager.default
            switch damage {
            case .truncatedModel:
                try Self.modelBytes.prefix(5000).write(to: dir.appendingPathComponent(BergamotModelStore.model))
            case .flippedShortlistByte:
                var lex = Self.lexBytes
                lex[0] ^= 0x01
                try lex.write(to: dir.appendingPathComponent(BergamotModelStore.shortlist))
            case .missingVocab:
                try fm.removeItem(at: dir.appendingPathComponent(BergamotModelStore.vocab))
            case .missingHashes:
                try fm.removeItem(at: dir.appendingPathComponent(BergamotModelStore.hashes))
            case .extraLine:
                let url = dir.appendingPathComponent(BergamotModelStore.hashes)
                // A file that exists, with its real hash: only the name makes the line wrong.
                let extra = "\(Self.sha256(Data("1".utf8)))  \(BergamotModelStore.marker)\n"
                try (Data(contentsOf: url) + Data(extra.utf8)).write(to: url)
            }
            #expect(throws: OfflinePackCorruptError(pair: Self.enRu)) { try s.verify(Self.enRu) }
            #expect(fm.fileExists(atPath: dir.path), "verify deletes nothing")
            await s.markCorrupt(Self.enRu)
            #expect(!fm.fileExists(atPath: dir.path))
            #expect(!s.isInstalled(Self.enRu))
            #expect(await Self.firstInstalled(s) == [])
        }
    }

    /// The engine saw the pack damaged (generation `observed`); before its report got the lock the
    /// pack was deleted and downloaded again. The report waits for that download and leaves the
    /// fresh pack in place.
    @Test("markCorrupt queued behind a re-download of the same pair leaves the fresh pack in place")
    func markCorruptKeepsReinstalledPack() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher)
            _ = await Self.collect(s.ensure(Self.enRu))
            let observed = s.installGeneration(Self.enRu)
            await s.delete(Self.enRu)
            let gate = fetcher.pause("m.gz", atChunk: 2)
            let download = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            let removal = Task { await s.markCorrupt(Self.enRu, observed: observed) }
            await Self.until { s.queuedCount(Self.enRu) == 1 }
            gate.open()
            let outcome = await Self.value(download)
            #expect(outcome.error == nil, "the download was not pulled from under: \(String(describing: outcome.error))")
            #expect(outcome.values.last == 1)
            await Self.value(removal)
            #expect(s.isInstalled(Self.enRu), "the fresh pack stays")
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
            #expect(await Self.firstInstalled(s) == [Self.enRu])
        }
    }

    @Test("markCorrupt with no reinstall since the damage was seen deletes the pack")
    func markCorruptDeletesSamePack() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher())
            _ = await Self.collect(s.ensure(Self.enRu))
            let observed = s.installGeneration(Self.enRu)
            #expect(observed == 1)
            await s.markCorrupt(Self.enRu, observed: observed)
            #expect(!FileManager.default.fileExists(atPath: s.packDir(Self.enRu).path))
            #expect(await Self.firstInstalled(s) == [])
        }
    }

    /// Review minor 1: the marker goes first, so a delete whose directory removal fails (or is killed)
    /// leaves no marker over missing files.
    @Test("a delete whose directory removal fails leaves the pack not installed")
    func deleteRemovesMarkerFirst() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher())
            _ = await Self.collect(s.ensure(Self.enRu))
            s.hooks.withLock { $0.removeDirectory = { _ in throw CocoaError(.fileWriteNoPermission) } }
            await s.delete(Self.enRu)
            #expect(FileManager.default.fileExists(atPath: s.packDir(Self.enRu).path), "the removal failed")
            #expect(!s.isInstalled(Self.enRu))
            #expect(await Self.firstInstalled(s) == [])
        }
    }

    /// Final review Important 1: the stamp goes with the marker, so a delete whose directory removal
    /// fails (or is killed) leaves files the next download never reuses, a damaged one included.
    @Test("after a delete whose directory removal fails, the next ensure fetches every file again")
    func deleteRemovesStampToo() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher)
            _ = await Self.collect(s.ensure(Self.enRu))
            s.hooks.withLock { $0.removeDirectory = { _ in throw CocoaError(.fileWriteNoPermission) } }
            await s.delete(Self.enRu)
            let dir = s.packDir(Self.enRu)
            let fm = FileManager.default
            #expect(!fm.fileExists(atPath: dir.appendingPathComponent(BergamotModelStore.marker).path))
            #expect(!fm.fileExists(atPath: dir.appendingPathComponent(BergamotModelStore.stamp).path))
            // What the interrupted delete left behind is damaged (only the model has a manifest hash).
            try Data("damaged".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.vocab))
            let before = fetcher.offsets.count
            #expect(await Self.collect(s.ensure(Self.enRu)).error == nil)
            #expect(Array(fetcher.offsets.dropFirst(before)) == [0, 0, 0], "every file fetched from 0: \(fetcher.offsets)")
            try s.verify(Self.enRu)
            #expect(try Data(contentsOf: dir.appendingPathComponent(BergamotModelStore.vocab)) == Self.vocabBytes)
        }
    }

    // MARK: Inflate caps and running out of space (final review, small items 1 and 2)

    @Test("a model inflating past its manifest size is corrupt after the retry, even without a sha256")
    func modelPastSizeIsCorrupt() async throws {
        try await withTempDir { root in
            let json = """
            {"version":1,"baseUrl":"https://bucket","packs":[{"source":"en","target":"ru","architecture":"base-memory",
            "model":{"path":"models/m.gz","size":\(Self.modelBytes.count)},
            "vocab":{"path":"models/v.gz"},"shortlist":{"path":"models/l.gz"}}]}
            """
            let manifest = try BergamotManifest.parse(Data(json.utf8))
            let fetcher = Self.fetcher(model: Self.modelBytes + Data([0]))
            let s = Self.store(root, fetcher, manifest: manifest)
            let error = await Self.collect(s.ensure(Self.enRu)).error
            #expect(error as? OfflinePackCorruptError == OfflinePackCorruptError(pair: Self.enRu), "\(String(describing: error))")
            #expect(fetcher.fetches(endingWith: "m.gz") == 2)
            #expect(!s.isInstalled(Self.enRu))
            let names = try FileManager.default.contentsOfDirectory(atPath: s.packDir(Self.enRu).path)
            #expect(names == [BergamotModelStore.stamp], "nothing inflated is left: \(names)")
        }
    }

    @Test("the small files' cap is 64 MB")
    func smallFileCapIs64MB() {
        #expect(BergamotModelStore.smallFileCap == 64 * 1024 * 1024)
        #expect(BergamotModelStore.TestHooks().smallFileCap == BergamotModelStore.smallFileCap, "the store uses it")
    }

    /// The cap is lowered for the test: inflating 64 MB twice slows the parallel suites enough to
    /// break a timing test elsewhere in the simulator.
    @Test("a vocab inflating past the small files' cap is corrupt after the retry and leaves nothing")
    func vocabPastCapIsCorrupt() async throws {
        try await withTempDir { root in
            var bodies = Self.bodies()
            bodies["https://bucket/models/v.gz"] = Self.gz(Data(count: 1_001))
            let fetcher = FakePackFetcher(bodies: bodies)
            let s = Self.store(root, fetcher)
            s.hooks.withLock { $0.smallFileCap = 1_000 }
            let error = await Self.collect(s.ensure(Self.enRu)).error
            #expect(error as? OfflinePackCorruptError == OfflinePackCorruptError(pair: Self.enRu), "\(String(describing: error))")
            #expect(fetcher.fetches(endingWith: "v.gz") == 2)
            #expect(!s.isInstalled(Self.enRu))
            let names = try FileManager.default.contentsOfDirectory(atPath: s.packDir(Self.enRu).path).sorted()
            #expect(names == [BergamotModelStore.stamp, BergamotModelStore.model].sorted(), "\(names)")
        }
    }

    enum OutOfSpace: String, CaseIterable, Sendable {
        /// Appending a chunk to the `.part` (the error travels out through the fetcher).
        case chunkWrite
        /// Writing gunzip's output, as POSIX `ENOSPC` wrapped in a Cocoa error.
        case inflateWrite
    }

    @Test("a write that runs out of space is insufficient storage, not a download error", arguments: OutOfSpace.allCases)
    func outOfSpace(_ where_: OutOfSpace) async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher)
            switch where_ {
            case .chunkWrite:
                fetcher.fail("m.gz", with: [CocoaError(.fileWriteOutOfSpace)])
            case .inflateWrite:
                s.hooks.withLock {
                    $0.beforeInflate = { name in
                        guard name == BergamotModelStore.model else { return }
                        throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                                      userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
                    }
                }
            }
            let error = await Self.collect(s.ensure(Self.enRu)).error
            #expect(error as? InsufficientStorageError == InsufficientStorageError(neededBytes: 20_000),
                    "\(String(describing: error))")
            #expect(!s.isInstalled(Self.enRu))
        }
    }

    // MARK: The installed list is published in one serial section (review Important 1)

    static let enDe = ModelPair(source: .english, target: .german)!

    /// en-ru and en-de with the same files (a manifest with two packs, built from JSON).
    static func twoPackManifest() -> BergamotManifest {
        let pack = { (target: String) in
            """
            {"source":"en","target":"\(target)","architecture":"base-memory",
            "model":{"path":"models/m.gz","size":\(modelBytes.count),"sha256":"\(sha256(modelBytes))"},
            "vocab":{"path":"models/v.gz"},"shortlist":{"path":"models/l.gz"}}
            """
        }
        let json = #"{"version":1,"baseUrl":"https://bucket","packs":["# + pack("ru") + "," + pack("de") + "]}"
        return try! BergamotManifest.parse(Data(json.utf8))
    }

    /// Pauses the first scan that runs after this call, after it scanned and before it publishes.
    static func pauseFirstScan(_ s: BergamotModelStore) -> ReachGate {
        let gate = ReachGate()
        let first = Mutex(true)
        s.hooks.withLock {
            $0.afterScan = {
                let isFirst = first.withLock { value -> Bool in
                    defer { value = false }
                    return value
                }
                if isFirst { await gate.reach() }
            }
        }
        return gate
    }

    @Test("a delete's stale scan never publishes a pack another delete removed")
    func staleScanAfterOtherDelete() async throws {
        try await withTempDir { root in
            let s = Self.store(root, Self.fetcher(), manifest: Self.twoPackManifest())
            _ = await Self.collect(s.ensure(Self.enRu))
            _ = await Self.collect(s.ensure(Self.enDe))
            #expect(await Self.firstInstalled(s) == [Self.enDe, Self.enRu])
            let gate = Self.pauseFirstScan(s)
            let first = Task { await s.delete(Self.enRu) }   // scans [en-de], then pauses
            await gate.reached()
            let done = Mutex(false)
            let second = Task {
                await s.delete(Self.enDe)
                done.withLock { $0 = true }
            }
            await Self.until { done.withLock { $0 } || s.publishQueued == 1 }
            gate.open()
            await Self.value(first)
            await Self.value(second)
            #expect(await Self.firstInstalled(s) == [], "the list equals the disk")
        }
    }

    @Test("a delete's scan taken before another pack's marker never hides that pack")
    func staleScanBeforeOtherInstall() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher, manifest: Self.twoPackManifest())
            _ = await Self.collect(s.ensure(Self.enRu))
            #expect(await Self.firstInstalled(s) == [Self.enRu])
            let download = fetcher.pause("m.gz", atChunk: 1)
            let install = Task { await Self.collect(s.ensure(Self.enDe)) }
            await download.reached()
            let scan = Self.pauseFirstScan(s)
            let removal = Task { await s.delete(Self.enRu) }   // scans [] (no en-de marker yet), pauses
            await scan.reached()
            let done = Mutex(false)
            let installed = Task {
                let outcome = await Self.value(install)
                done.withLock { $0 = true }
                return outcome
            }
            download.open()
            await Self.until { done.withLock { $0 } || s.publishQueued == 1 }
            scan.open()
            await Self.value(removal)
            #expect(await Self.value(installed).values.last == 1)
            #expect(await Self.firstInstalled(s) == [Self.enDe], "the list equals the disk")
        }
    }

    @Test("the pack folder and its root are excluded from backup")
    func excludedFromBackup() async throws {
        try await withTempDir { tmp in
            let root = tmp.appendingPathComponent("bergamot", isDirectory: true)
            let s = Self.store(root, Self.fetcher())
            _ = await Self.collect(s.ensure(Self.enRu))
            let pack = try s.packDir(Self.enRu).resourceValues(forKeys: [.isExcludedFromBackupKey])
            let rootValues = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(pack.isExcludedFromBackup == true)
            #expect(rootValues.isExcludedFromBackup == true)
        }
    }

    @Test("AppPaths names the bergamot folder under filesDir")
    func appPathsBergamot() {
        let paths = AppPaths(filesDir: URL(fileURLWithPath: "/x/files"), cacheDir: URL(fileURLWithPath: "/x/cache"))
        #expect(paths.bergamotDir.path == "/x/files/bergamot")
    }

    /// "Differs from Android" 8: a compressible model (gz about half its size) over its uncompressed
    /// size would stop near 0.45 and jump to 0.9; over the response's length it moves to the end.
    @Test("model progress with a known expected length reaches 0.85 before the model ends")
    func progressByExpectedLength() async throws {
        try await withTempDir { root in
            let model = Self.seededBytes(40_000, seed: 2, alphabet: 16)
            let fetcher = Self.fetcher(reportsLength: true, model: model)
            let s = Self.store(root, fetcher, manifest: Self.manifest(model: model))
            let outcome = await Self.collect(s.ensure(Self.enRu))
            #expect(outcome.error == nil)
            // Below 0.9 = the model's in-flight values (0.9 is its completion).
            #expect(outcome.values.contains { $0 >= 0.85 && $0 < 0.9 }, "\(outcome.values)")
            #expect(outcome.isMonotonic)
        }
    }

    @Test("cancelling the only caller leaves the part file and no marker")
    func cancelLeavesPart() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let gate = fetcher.pause("m.gz", atChunk: 3)
            let s = Self.store(root, fetcher)
            let caller = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            caller.cancel()
            gate.open()
            _ = await Self.value(caller)
            await Self.until { !s.isBusy(Self.enRu) }
            let dir = s.packDir(Self.enRu)
            let part = try Data(contentsOf: dir.appendingPathComponent(BergamotModelStore.model + ".gz.part"))
            #expect(part.count == 3 * FakePackFetcher.chunkSize)
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(BergamotModelStore.marker).path))
            #expect(!s.isInstalled(Self.enRu))
        }
    }

    @Test("a waiter cancelled while queued leaves the queue and the download goes on")
    func cancelledWaiterLeaves() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let gate = fetcher.pause("m.gz", atChunk: 1)
            let s = Self.store(root, fetcher)
            let leader = Task { await Self.collect(s.ensure(Self.enRu)) }
            await gate.reached()
            let waiter = Task { await Self.collect(s.ensure(Self.enRu)) }
            await Self.until { s.queuedCount(Self.enRu) == 1 }
            waiter.cancel()
            await Self.until { s.queuedCount(Self.enRu) == 0 }
            _ = await Self.value(waiter)
            gate.open()
            #expect(await Self.value(leader).values.last == 1)
            #expect(fetcher.fetches(endingWith: "m.gz") == 1)
        }
    }

    @Test("a chunk arriving more than 90 s after the previous one is a stall; the part is resumed next time")
    func stallIsDownloadError() async throws {
        try await withTempDir { root in
            let clock = ManualClock()
            let fetcher = Self.fetcher()
            fetcher.before("m.gz", chunk: 2) { clock.advance(by: .seconds(91)) }
            let s = Self.store(root, fetcher, clock: clock)
            let error = await Self.collect(s.ensure(Self.enRu)).error
            #expect(error is OfflinePackDownloadError, "\(String(describing: error))")
            #expect(!s.isInstalled(Self.enRu))
            #expect(await Self.collect(s.ensure(Self.enRu)).error == nil)
            #expect(fetcher.offsets.first == 0)
            #expect(fetcher.offsets.dropFirst().first == Int64(2 * FakePackFetcher.chunkSize))
        }
    }

    @Test("a chunk 90 s after the previous one is not a stall")
    func ninetySecondsIsNotStall() async throws {
        try await withTempDir { root in
            let clock = ManualClock()
            let fetcher = Self.fetcher()
            fetcher.before("m.gz", chunk: 2) { clock.advance(by: .seconds(90)) }
            let s = Self.store(root, fetcher, clock: clock)
            #expect(await Self.collect(s.ensure(Self.enRu)).error == nil)
        }
    }

    // MARK: Review round 1 minors

    @Test("a reused model that is not the manifest's model is discarded and downloaded again")
    func reusedModelCheckedAgainstManifest() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher)
            let dir = s.packDir(Self.enRu)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("1".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.stamp))
            try Data("not the model".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.model))
            #expect(await Self.collect(s.ensure(Self.enRu)).error == nil)
            #expect(fetcher.fetches(endingWith: "m.gz") == 1)
            #expect(Self.modelOnDisk(s) == Self.modelBytes)
            try s.verify(Self.enRu)
        }
    }

    @Test("a root that is not an absolute file path has no room and is never probed")
    func relativeRootHasNoRoom() async throws {
        let probed = Mutex<[String]>([])
        let s = BergamotModelStore(rootDir: URL(string: "relative/packs")!, manifest: Self.manifest(),
                                   fetcher: Self.fetcher(), usableSpace: { url in
                                       probed.withLock { $0.append(url.path) }
                                       return 0
                                   })
        let error = await Self.collect(s.ensure(Self.enRu)).error
        #expect(error as? InsufficientStorageError == InsufficientStorageError(neededBytes: 20_000))
        #expect(probed.withLock { $0 } == [], "no relative path is walked or probed")
    }

    @Test("a fetcher's CancellationError while the caller is alive is a download error")
    func foreignCancellationIsWrapped() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            fetcher.fail("m.gz", with: [CancellationError()])
            let s = Self.store(root, fetcher)
            let error = await Self.collect(s.ensure(Self.enRu)).error
            let download = try #require(error as? OfflinePackDownloadError, "\(String(describing: error))")
            #expect(download.cause is CancellationError)
        }
    }

    @Test("a second refusal after the restart from 0 is a download error, not a loop",
          arguments: ["range", "416"])
    func secondRefusalEnds(_ kind: String) async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let refusal: any Error = kind == "range"
                ? RangeNotSupported() : PackHTTPError(status: 416, url: URL(string: "https://bucket/models/m.gz")!)
            fetcher.fail("m.gz", with: [refusal, refusal])
            let s = Self.store(root, fetcher)
            let dir = s.packDir(Self.enRu)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("1".utf8).write(to: dir.appendingPathComponent(BergamotModelStore.stamp))
            try Self.gz(Self.modelBytes).prefix(2048).write(to: dir.appendingPathComponent(BergamotModelStore.model + ".gz.part"))
            let error = await Self.collect(s.ensure(Self.enRu)).error
            #expect(error is OfflinePackDownloadError, "\(String(describing: error))")
            #expect(fetcher.offsets == [2048, 0], "one restart only")
        }
    }

    @Test("an expected length of 0 falls back to the model size")
    func zeroExpectedLength() async throws {
        try await withTempDir { root in
            let s = Self.store(root, FakePackFetcher(bodies: Self.bodies(), reportedLength: 0))
            let outcome = await Self.collect(s.ensure(Self.enRu))
            #expect(outcome.values.last == 1)
            #expect(outcome.values.allSatisfy { $0 > 0 && $0 <= 1 })
            #expect((outcome.values.first ?? 1) < 0.2, "proportional to the size, not a jump: \(outcome.values)")
        }
    }

    @Test("an expected length smaller than the bytes received keeps the model's share")
    func shortExpectedLength() async throws {
        try await withTempDir { root in
            let s = Self.store(root, FakePackFetcher(bodies: Self.bodies(), reportedLength: 100))
            let outcome = await Self.collect(s.ensure(Self.enRu))
            #expect(outcome.values.last == 1)
            #expect(outcome.isMonotonic)
            // Below 0.9 = the model's in-flight values; its fraction is capped, so it never spills over.
            let beforeModelEnd = outcome.values.prefix { $0 < 0.9 }
            #expect(!beforeModelEnd.isEmpty && beforeModelEnd.allSatisfy { $0 > 0 && $0 <= 0.9 * 0.99 + 0.0001 },
                    "\(outcome.values)")
            #expect(outcome.values.contains(0.9), "the model's completion is its own value: \(outcome.values)")
        }
    }

    @Test("an empty 200 body is corrupt after the retry")
    func emptyBodyIsCorrupt() async throws {
        try await withTempDir { root in
            var bodies = Self.bodies()
            bodies["https://bucket/models/m.gz"] = Data()
            let fetcher = FakePackFetcher(bodies: bodies)
            let s = Self.store(root, fetcher)
            let error = await Self.collect(s.ensure(Self.enRu)).error
            #expect(error as? OfflinePackCorruptError == OfflinePackCorruptError(pair: Self.enRu))
            #expect(fetcher.fetches(endingWith: "m.gz") == 2)
        }
    }

    @Test("files and hashes without a marker are reused with no fetch")
    func reinstallReusesFiles() async throws {
        try await withTempDir { root in
            let fetcher = Self.fetcher()
            let s = Self.store(root, fetcher)
            _ = await Self.collect(s.ensure(Self.enRu))
            try FileManager.default.removeItem(at: s.packDir(Self.enRu).appendingPathComponent(BergamotModelStore.marker))
            let before = fetcher.urls.count
            #expect(await Self.collect(s.ensure(Self.enRu)).values.last == 1)
            #expect(fetcher.urls.count == before, "no fetch: \(fetcher.urls)")
            #expect(s.isInstalled(Self.enRu))
            try s.verify(Self.enRu)
        }
    }
}
