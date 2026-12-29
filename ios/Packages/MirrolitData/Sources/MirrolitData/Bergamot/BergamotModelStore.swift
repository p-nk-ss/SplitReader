import CryptoKit
import Foundation
import MirrolitCore
import Synchronization

/// Offline HQ packs on disk (`data/bergamot/BergamotModelStore.kt`):
/// `<root>/<src>-<tgt>/{manifest.version, model.bin, vocab.spm, [vocab.trg.spm], lex.s2t.bin, hashes.v1, installed.v1}`.
///
/// Each file's `.gz` is downloaded to `<name>.gz.part` (resumed with `Range`), inflated to
/// `<name>.tmp` (through Gunzip's own `<name>.tmp.inflating`), hashed and renamed into place. The
/// model's hash is checked against the manifest, as on Android. When every file is in place the
/// store writes `hashes.v1` (the sha256 of each pack file, "Differs from Android" 7) and then the
/// marker `installed.v1`: a pack is installed only when its marker holds this manifest's version.
/// `manifest.version` is written first into a fresh directory; a directory stamped by another
/// version is wiped before downloading, so a v1 `.part` is never resumed into a v2 pack. The app's
/// start removes the folders nobody asked for again (`removeLeftovers`).
///
/// One writer per pair: an `ensure` that finds the pair's download running mirrors its progress
/// while it waits for the pair's lock, then either finds the pack installed, shares a final failure
/// (corrupt after the retry, or no room) of an attempt that ended after it asked, or makes its own
/// attempt (resuming the `.part` a cut or cancelled download left).
///
/// Errors out of `ensure`: `OfflinePackDownloadError` (network and file-system failures, with the
/// cause), `OfflinePackCorruptError` (also a file that inflates past its cap: the model's manifest
/// `size`, 64 MB for the others), `InsufficientStorageError` (also a write that ran out of space on
/// the way). A caller's own cancellation ends its stream without an error; nothing else does.
///
/// The stall ceiling (`stallTimeout`, 90 s) is checked when a chunk arrives, measured from the
/// previous one: it bounds a trickling source, not a silent socket (the fetcher's request timeout
/// does that).
public final class BergamotModelStore: OfflineModelStore {
    public static let model = "model.bin"
    public static let vocab = "vocab.spm"
    public static let shortlist = "lex.s2t.bin"
    /// Present only for packs whose manifest entry has `targetVocab`.
    public static let targetVocab = "vocab.trg.spm"
    /// Written last, holding the manifest version the pack was installed under.
    public static let marker = "installed.v1"
    /// Written first into a fresh pack directory, so a resume can tell whose leftovers these are.
    public static let stamp = "manifest.version"
    /// `<sha256 hex>  <name>` per pack file, written just before the marker.
    public static let hashes = "hashes.v1"
    /// Ceiling for in-flight progress; an exact 1 is sent only once the pack is installed.
    static let almostDone: Float = 0.99
    /// The most a vocab, target vocab or shortlist may inflate to (they have no size in the manifest).
    static let smallFileCap: Int64 = 64 << 20
    /// How long an unfinished download is kept for resuming after its last change: 7 days.
    static let leftoverAge: TimeInterval = 7 * 24 * 3600

    private let rootDir: URL
    private let manifest: BergamotManifest
    private let fetcher: any PackFetcher
    private let stallTimeout: Duration
    private let usableSpace: @Sendable (URL) -> Int64
    /// Starts a stopwatch on the injected clock; the returned closure reads the time elapsed since.
    private let startStopwatch: @Sendable () -> @Sendable () -> Duration
    /// The manifest version every marker and stamp is compared against.
    private let version: String
    private let state = Mutex(State())
    /// How many times the root was scanned (tests: the constructor never scans).
    private let scans = Atomic<Int>(0)
    /// Every scan of the root and the publishing of its result run in this one serial section, so
    /// an older scan never overwrites a newer one's list.
    private let publishLock = PackLock()
    /// Test seams.
    let hooks = Mutex(TestHooks())

    struct TestHooks: Sendable {
        /// Runs after a scan, before its result is published.
        var afterScan: (@Sendable () async -> Void)?
        /// Runs under the pair's lock once a folder is judged a leftover, before it is removed.
        var beforeLeftoverRemoval: (@Sendable () async -> Void)?
        /// Removes a pack directory (`delete`, `markCorrupt`, `removeLeftovers`).
        var removeDirectory: @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
        /// Runs before a file (`model.bin`, …) is inflated; what it throws is read as gunzip's error.
        var beforeInflate: (@Sendable (String) throws -> Void)?
        /// The cap for the small files (a test lowers it rather than inflate 64 MB).
        var smallFileCap: Int64 = BergamotModelStore.smallFileCap
    }

    public init(rootDir: URL, manifest: BergamotManifest, fetcher: any PackFetcher,
                stallTimeout: Duration = .seconds(90),
                usableSpace: @escaping @Sendable (URL) -> Int64 = BergamotModelStore.volumeSpace,
                clock: any Clock<Duration> = ContinuousClock()) {
        self.rootDir = rootDir
        self.manifest = manifest
        self.fetcher = fetcher
        self.stallTimeout = stallTimeout
        self.usableSpace = usableSpace
        self.startStopwatch = Self.stopwatch(clock)
        self.version = String(manifest.version)
    }

    private static func stopwatch<C: Clock>(_ clock: C) -> @Sendable () -> @Sendable () -> Duration
    where C.Duration == Duration {
        {
            let start = clock.now
            return { start.duration(to: clock.now) }
        }
    }

    /// Free bytes for important usage on the volume holding `url` (0 when it cannot be read).
    public static let volumeSpace: @Sendable (URL) -> Int64 = { url in
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return Int64(values?.volumeAvailableCapacity ?? 0)
    }

    public func packDir(_ pair: ModelPair) -> URL {
        rootDir.appendingPathComponent(pair.id, isDirectory: true)
    }

    var scanCount: Int { scans.load(ordering: .relaxed) }

    // MARK: State

    private struct PairState {
        let lock = PackLock()
        /// The running download's last value; 0 when none runs (waiters ignore 0).
        var progress: Float = 0
        var watchers: [UInt64: Emitter] = [:]
        /// Attempts ended so far, and the last one that failed for good.
        var attemptsEnded = 0
        var finalFailure: (attempt: Int, error: any Error)?
        /// Bumped each time this store writes the pair's marker.
        var generation = 0
    }

    private struct State {
        var pairs: [String: PairState] = [:]
        /// Nil until something collects `installed()` (or an ensure/delete sets it).
        var installed: [InstalledPack]?
        var subscribers: [UInt64: InstalledSubscriber] = [:]
        var nextID: UInt64 = 0

        /// Drops the `installed()` streams whose consumer has ended. Under the state lock.
        mutating func dropEndedSubscribers() {
            subscribers = subscribers.filter { !$0.value.end.ended }
        }
    }

    /// An `installed()` stream. Its end only sets `end` (`StreamEndFlag`): a stream's end takes no
    /// lock a yield is made under, and `setInstalled` yields under the state lock.
    private struct InstalledSubscriber {
        let continuation: AsyncStream<[InstalledPack]>.Continuation
        let end: StreamEndFlag
    }

    /// This caller's sequence: only values above the last one sent go out, so it never decreases.
    private final class Emitter: Sendable {
        private let continuation: AsyncThrowingStream<Float, any Error>.Continuation
        private let sent = Mutex<Float>(0)

        init(_ continuation: AsyncThrowingStream<Float, any Error>.Continuation) {
            self.continuation = continuation
        }

        func emit(_ value: Float) {
            sent.withLock { sent in
                guard value > sent else { return }
                sent = value
                continuation.yield(value)
            }
        }
    }

    private func pairLock(_ pair: ModelPair) -> PackLock {
        state.withLock { state in
            if let existing = state.pairs[pair.id] { return existing.lock }
            let fresh = PairState()
            state.pairs[pair.id] = fresh
            return fresh.lock
        }
    }

    /// How many times this store has installed the pair (0 for a pack installed by an earlier
    /// process). A caller that finds a pack damaged reads this before it reports the damage, so
    /// `markCorrupt` never deletes a pack installed again in between.
    public func installGeneration(_ pair: ModelPair) -> Int {
        _ = pairLock(pair)
        return state.withLock { $0.pairs[pair.id]!.generation }
    }

    /// Callers waiting to publish the installed list (tests).
    var publishQueued: Int { publishLock.waiting }

    /// Waiters on the pair's lock (tests use it to know a caller is queued).
    func queuedCount(_ pair: ModelPair) -> Int { pairLock(pair).waiting }

    /// Whether someone holds the pair's lock (tests use it to know an attempt has ended).
    func isBusy(_ pair: ModelPair) -> Bool { pairLock(pair).isLocked }

    // MARK: OfflineModelStore

    public func isInstalled(_ pair: ModelPair) -> Bool { isInstalled(dir: packDir(pair)) }

    public func ensure(_ pair: ModelPair) -> AsyncThrowingStream<Float, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.run(pair, Emitter(continuation))
                    continuation.finish()
                } catch is CancellationError where Task.isCancelled {
                    continuation.finish()   // the caller's own cancellation: no error is invented
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ pair: ModelPair, _ emitter: Emitter) async throws {
        if isInstalled(pair) { emitter.emit(1); return }
        let lock = pairLock(pair)
        // Mirror the running download (if any) while waiting, and note the attempts ended so far.
        let (watcher, asked) = state.withLock { state -> (UInt64, Int) in
            state.nextID += 1
            let id = state.nextID
            state.pairs[pair.id]!.watchers[id] = emitter
            let current = state.pairs[pair.id]!.progress
            if current > 0 { emitter.emit(current) }
            return (id, state.pairs[pair.id]!.attemptsEnded)
        }
        let stopMirroring = { _ = self.state.withLock { $0.pairs[pair.id]!.watchers.removeValue(forKey: watcher) } }
        do {
            try await lock.lock(cancellable: true)
        } catch {
            stopMirroring()
            throw error
        }
        defer { lock.unlock() }
        stopMirroring()
        if isInstalled(pair) { emitter.emit(1); return }
        // An attempt that ended after this caller asked failed for good: share its error.
        let shared = state.withLock { state -> (any Error)? in
            guard let failure = state.pairs[pair.id]!.finalFailure, failure.attempt > asked else { return nil }
            return failure.error
        }
        if let shared { throw shared }
        try Task.checkCancellation()

        var finalFailure: (any Error)?
        defer {
            state.withLock { state in
                state.pairs[pair.id]!.attemptsEnded += 1
                if let finalFailure {
                    state.pairs[pair.id]!.finalFailure = (state.pairs[pair.id]!.attemptsEnded, finalFailure)
                }
                state.pairs[pair.id]!.progress = 0
            }
        }
        do {
            try await download(pair) { value in
                self.state.withLock { state in
                    state.pairs[pair.id]!.progress = value
                    for watcher in state.pairs[pair.id]!.watchers.values { watcher.emit(value) }
                }
                emitter.emit(value)
            }
        } catch let error as OfflinePackCorruptError {
            finalFailure = error
            throw error
        } catch let error as InsufficientStorageError {
            finalFailure = error
            throw error
        }
    }

    public func delete(_ pair: ModelPair) async {
        await removeUnderLock(pair, observed: nil)
    }

    /// Deletes a pack found damaged (the engine, "Differs from Android" 6) under the pair's lock, so
    /// it waits for a running download of that pair; then the installed list is refreshed.
    /// `observed` is the `installGeneration` the caller read before it found the damage: when the
    /// pack was installed again since, the fresh pack is left in place.
    public func markCorrupt(_ pair: ModelPair, observed: Int) async {
        await removeUnderLock(pair, observed: observed)
    }

    /// `markCorrupt(pair, observed:)` with the generation read now, before waiting for the lock.
    public func markCorrupt(_ pair: ModelPair) async {
        await markCorrupt(pair, observed: installGeneration(pair))
    }

    private func removeUnderLock(_ pair: ModelPair, observed: Int?) async {
        let lock = pairLock(pair)
        // Never thrown: a started delete finishes even if its caller is cancelled.
        try? await lock.lock(cancellable: false)
        let current = state.withLock { $0.pairs[pair.id]!.generation }
        if observed == nil || observed == current {
            removeFolder(packDir(pair))
        }
        lock.unlock()
        await refreshInstalled()
    }

    /// Removes a pack folder, best effort, under the pair's lock. The marker first: a failed or
    /// killed removal never leaves a marker over missing files, and the lock-free fast path of
    /// `ensure` stops answering 1 at once. Then the stamp: a directory left without it is wiped by
    /// the next download (or by the next start's clean-up), never reused file by file (only the model
    /// has a manifest hash to catch a damaged leftover).
    private func removeFolder(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.marker))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.stamp))
        let remove = hooks.withLock { $0.removeDirectory }
        try? remove(dir)
    }

    /// The clean-up at the app's start: removes the pack folders nothing will use again. One whose
    /// stamp is not this manifest's version (or that has none) goes at once: `ensure` would wipe it
    /// too. An unfinished one of this version goes once nothing in it has changed for `leftoverAge`:
    /// until then `ensure` resumes it.
    ///
    /// Each folder is judged and removed under its pair's lock, and only if the lock is free: a
    /// download running or queued for the pair keeps its folder and is not waited for. Never touched:
    /// an installed pack, a folder whose marker, stamp or dates cannot be read (before the device's
    /// first unlock an installed pack looks so), a name the store does not give, a file, a link. A
    /// removal that fails is left for the next start. The age trusts the device's clock, and an
    /// `ensure` arriving in the instant before the removal starts from 0; both can lose only an
    /// unfinished download, never a pack.
    public func removeLeftovers(now: Date) async {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: rootDir.path)) ?? []
        for pair in names.sorted().compactMap(Self.pair(named:)) {
            await removeLeftover(pair, now: now)
        }
    }

    private func removeLeftover(_ pair: ModelPair, now: Date) async {
        let lock = pairLock(pair)
        guard lock.lockIfFree() else { return }
        defer { lock.unlock() }
        let dir = packDir(pair)
        guard isLeftover(dir, now: now) else { return }
        if let judged = hooks.withLock({ $0.beforeLeftoverRemoval }) { await judged() }
        // Someone asked for the pair while the folder was judged: it is theirs.
        guard lock.waiting == 0 else { return }
        removeFolder(dir)
    }

    public func installed() -> AsyncStream<[InstalledPack]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            // The end handler is in place before the stream is registered: an end at any point is seen.
            let end = StreamEndFlag()
            continuation.onTermination = { _ in end.end() }
            // Registered and given the current list in one step: no publish falls between them.
            let known = state.withLock { state -> Bool in
                state.dropEndedSubscribers()
                state.nextID += 1
                state.subscribers[state.nextID] = InstalledSubscriber(continuation: continuation, end: end)
                if let current = state.installed { continuation.yield(current) }
                return state.installed != nil
            }
            guard !known else { return }
            // Only if nothing set it meanwhile: an ensure that finished first is not undone.
            Task.detached { await self.refreshInstalled(onlyIfUnknown: true) }
        }
    }

    /// Scans the root and publishes the result, in the store-wide serial section.
    private func refreshInstalled(onlyIfUnknown: Bool = false) async {
        try? await publishLock.lock(cancellable: false)
        defer { publishLock.unlock() }
        if onlyIfUnknown && state.withLock({ $0.installed != nil }) { return }
        let packs = scanInstalled()
        if let pause = hooks.withLock({ $0.afterScan }) { await pause() }
        setInstalled(packs)
    }

    /// Stores `packs` and yields them to every `installed()` stream when they changed (internal for
    /// the tests that publish without scanning).
    func setInstalled(_ packs: [InstalledPack]) {
        state.withLock { state in
            state.dropEndedSubscribers()
            guard state.installed != packs else { return }
            state.installed = packs
            for subscriber in state.subscribers.values where !subscriber.end.ended {
                subscriber.continuation.yield(packs)
            }
        }
    }

    // MARK: Download

    private struct NotInManifest: Error, CustomStringConvertible {
        var description: String { "not in manifest" }
    }

    private struct Stalled: Error, CustomStringConvertible {
        var description: String { "stalled" }
    }

    private struct RenameFailed: Error, CustomStringConvertible {
        let underlying: any Error
        var description: String { "rename failed" }
    }

    /// Android walks up to a directory that exists: a path that does not exist yet reports no space.
    /// Nil for a root that is not an absolute file path or never reaches an existing directory
    /// (then there is no room to report); at most one step per path component.
    private func nearestExisting(_ dir: URL) -> URL? {
        guard dir.isFileURL, dir.path.hasPrefix("/") else { return nil }
        var url = dir
        for _ in 0...dir.pathComponents.count {
            if FileManager.default.fileExists(atPath: url.path) { return url }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return nil }
            url = parent
        }
        return nil
    }

    private func download(_ pair: ModelPair, emit: @escaping @Sendable (Float) -> Void) async throws {
        guard let entry = manifest.find(pair) else {
            throw OfflinePackDownloadError(pair: pair, bytes: 0, cause: NotInManifest())
        }
        let needed = (entry.model.size ?? 0) * 2
        // Checked before anything is created, so a refused download leaves nothing behind.
        let free = nearestExisting(rootDir).map(usableSpace) ?? 0
        if free < needed { throw InsufficientStorageError(neededBytes: needed) }

        let fileManager = FileManager.default
        let dir = packDir(pair)
        do {
            if !stampMatches(dir) && fileManager.fileExists(atPath: dir.path) {
                try fileManager.removeItem(at: dir)   // leftovers from another manifest version
            }
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            // Each folder itself: iOS does not report a child of an excluded folder as excluded.
            try excludeFromBackup(rootDir)
            try excludeFromBackup(dir)
            try Data(version.utf8).write(to: dir.appendingPathComponent(Self.stamp), options: .atomic)
        } catch {
            throw OfflinePackDownloadError(pair: pair, bytes: 0, cause: error)
        }

        var files: [(ManifestFile, String)] = [(entry.model, Self.model), (entry.vocab, Self.vocab)]
        if let targetVocab = entry.targetVocab { files.append((targetVocab, Self.targetVocab)) }
        files.append((entry.shortlist, Self.shortlist))
        // Byte-weighted on the model; the small files share the remaining 10 %.
        let small = Float(files.count - 1)
        let weights = [Float(0.9)] + Array(repeating: Float(0.1) / small, count: files.count - 1)
        // Monotonic across the corrupt retry, which restarts the model at offset 0.
        let progress = Mutex<(done: Float, maxEmitted: Float)>((0, 0))
        var hashLines: [String] = []
        for (index, (file, name)) in files.enumerated() {
            var attempt = 0
            while true {
                do {
                    let hash = try await downloadOne(pair, dir: dir, file: file, name: name, needed: needed) { fraction in
                        let value = progress.withLock { p -> Float in
                            p.maxEmitted = min(max(p.maxEmitted, p.done + fraction * weights[index]), Self.almostDone)
                            return p.maxEmitted
                        }
                        emit(value)
                    }
                    hashLines.append("\(hash)  \(name)")
                    break
                } catch let error as OfflinePackCorruptError {
                    if attempt >= 1 { throw error }
                    attempt += 1
                    try? fileManager.removeItem(at: dir.appendingPathComponent(name + ".gz.part"))
                }
            }
            progress.withLock { $0.done += weights[index] }
        }
        do {
            removeTransientFiles(dir)
            let listing = hashLines.joined(separator: "\n") + "\n"
            try Data(listing.utf8).write(to: dir.appendingPathComponent(Self.hashes), options: .atomic)
            try Data(version.utf8).write(to: dir.appendingPathComponent(Self.marker), options: .atomic)
        } catch {
            throw OfflinePackDownloadError(pair: pair, bytes: 0, cause: error)
        }
        state.withLock { $0.pairs[pair.id]!.generation += 1 }
        // Before the terminal value: a caller that stops at 1 cancels this producer.
        await refreshInstalled()
        emit(1)
    }

    /// One file into place; returns the sha256 hex of the installed file. `needed`: the room the
    /// pack asks for, reported when a write runs out of space.
    private func downloadOne(_ pair: ModelPair, dir: URL, file: ManifestFile, name: String, needed: Int64,
                             progress: @escaping @Sendable (Float) -> Void) async throws -> String {
        let fileManager = FileManager.default
        let part = dir.appendingPathComponent(name + ".gz.part")
        let tmp = dir.appendingPathComponent(name + ".tmp")
        let final = dir.appendingPathComponent(name)
        let bytes = file.size ?? 0
        // Only a file this manifest version put there is reused (download() wiped any other).
        if fileManager.fileExists(atPath: final.path) && stampMatches(dir) {
            let hash: String
            do {
                hash = try Self.sha256(final)
            } catch {
                throw OfflinePackDownloadError(pair: pair, bytes: bytes, cause: error)
            }
            // A reused model is trusted only if it is the manifest's model.
            if let expected = file.sha256, hash != expected {
                try? fileManager.removeItem(at: final)
                try? fileManager.removeItem(at: part)
                throw OfflinePackCorruptError(pair: pair)
            }
            progress(1)
            return hash
        }
        guard let url = manifest.url(file) else {
            throw OfflinePackDownloadError(pair: pair, bytes: bytes, cause: URLError(.badURL))
        }

        do {
            // An empty body then inflates as an empty file: corrupt, as on Android.
            if !fileManager.fileExists(atPath: part.path) {
                guard fileManager.createFile(atPath: part.path, contents: nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            let start = Self.fileSize(part)
            do {
                try await fetch(url, into: part, from: start, sizeHint: file.size, progress: progress)
            } catch let error where Self.mustRestart(error, offset: start) {
                // The server ignored Range, or the .part is already whole (killed mid-gunzip: a
                // range past the end is answered 416): start over from 0, never append.
                try fileManager.removeItem(at: part)
                guard fileManager.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                try await fetch(url, into: part, from: 0, sizeHint: file.size, progress: progress)
            }
        } catch is CancellationError where Task.isCancelled {
            throw CancellationError()   // the .part stays for resume
        } catch where Self.isOutOfSpace(error) {
            throw InsufficientStorageError(neededBytes: needed)   // the .part stays
        } catch {
            throw OfflinePackDownloadError(pair: pair, bytes: bytes, cause: error)   // the .part stays
        }

        do {
            let (before, smallFileCap) = hooks.withLock { ($0.beforeInflate, $0.smallFileCap) }
            if let before { try before(name) }
            // The model is exactly its manifest size; the small files have a fixed cap.
            let cap = name == Self.model ? file.size : smallFileCap
            try Gunzip.inflate(from: part, to: tmp, maxBytes: cap, isCancelled: { Task.isCancelled })
        } catch is CancellationError {
            throw CancellationError()
        } catch is GunzipError {
            try? fileManager.removeItem(at: part)
            try? fileManager.removeItem(at: tmp)
            throw OfflinePackCorruptError(pair: pair)
        } catch {
            // Reading the part or writing the output failed: not the file's fault.
            try? fileManager.removeItem(at: tmp)
            if Self.isOutOfSpace(error) { throw InsufficientStorageError(neededBytes: needed) }
            throw OfflinePackDownloadError(pair: pair, bytes: bytes, cause: error)
        }
        let hash: String
        do {
            hash = try Self.sha256(tmp)
        } catch {
            try? fileManager.removeItem(at: tmp)
            throw OfflinePackDownloadError(pair: pair, bytes: bytes, cause: error)
        }
        if let expected = file.sha256, hash != expected {
            try? fileManager.removeItem(at: part)
            try? fileManager.removeItem(at: tmp)
            throw OfflinePackCorruptError(pair: pair)
        }
        do {
            if fileManager.fileExists(atPath: final.path) { try fileManager.removeItem(at: final) }
            try fileManager.moveItem(at: tmp, to: final)
        } catch {
            try? fileManager.removeItem(at: part)
            try? fileManager.removeItem(at: tmp)
            throw OfflinePackDownloadError(pair: pair, bytes: bytes, cause: RenameFailed(underlying: error))
        }
        try? fileManager.removeItem(at: part)
        progress(1)
        return hash
    }

    /// "No space left on device", however it is reported: `CocoaError.fileWriteOutOfSpace`, POSIX
    /// `ENOSPC` (a `POSIXError` or a bridged `NSError`), or either as the underlying error.
    static func isOutOfSpace(_ error: any Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError { return isOutOfSpace(underlying) }
        return false
    }

    private static func mustRestart(_ error: any Error, offset: Int64) -> Bool {
        if error is RangeNotSupported { return true }
        if let http = error as? PackHTTPError, http.status == 416, offset > 0 { return true }
        return false
    }

    /// Appends the body from `offset` to `part`. In-file progress is reported for the model only
    /// (the file with a size): compressed bytes over the response's full length when the server
    /// gives one ("Differs from Android" 8), else over the uncompressed size, as on Android.
    private func fetch(_ url: URL, into part: URL, from offset: Int64, sizeHint: Int64?,
                       progress: @escaping @Sendable (Float) -> Void) async throws {
        struct Transfer { var received: Int64; var total: Int64?; var sinceLastChunk: @Sendable () -> Duration }
        let transfer = Mutex(Transfer(received: offset, total: sizeHint, sinceLastChunk: startStopwatch()))
        let stallTimeout = self.stallTimeout
        let startStopwatch = self.startStopwatch
        let reportsProgress = (sizeHint ?? 0) > 0
        _ = try await fetcher.fetch(url, offset: offset, onStart: { expected in
            guard let expected, expected > 0 else { return }
            transfer.withLock { $0.total = offset + expected }
        }, onChunk: { data in
            let stalled = transfer.withLock { t -> Bool in
                if t.sinceLastChunk() > stallTimeout { return true }
                t.sinceLastChunk = startStopwatch()
                return false
            }
            if stalled { throw Stalled() }
            let handle = try FileHandle(forWritingTo: part)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            let fraction = transfer.withLock { t -> Float? in
                t.received += Int64(data.count)
                guard reportsProgress, let total = t.total, total > 0 else { return nil }
                return min(max(Float(t.received) / Float(total), 0), Self.almostDone)
            }
            if let fraction { progress(fraction) }
        })
    }

    // MARK: Disk

    private func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }

    /// The `.gz.part`, `.tmp` and `.inflating` files a cut or killed attempt may leave.
    private func removeTransientFiles(_ dir: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where name.hasSuffix(".gz.part") || name.hasSuffix(".tmp") || name.hasSuffix(".inflating") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    private func isInstalled(dir: URL) -> Bool { holds(dir.appendingPathComponent(Self.marker)) }

    private func stampMatches(_ dir: URL) -> Bool { holds(dir.appendingPathComponent(Self.stamp)) }

    private func holds(_ file: URL) -> Bool { versionIn(file) == .current }

    private enum VersionFile { case current, other, missing, unreadable }

    /// What a marker or stamp file says.
    private func versionIn(_ file: URL) -> VersionFile {
        do {
            return String(decoding: try Data(contentsOf: file), as: UTF8.self) == version ? .current : .other
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
    }

    /// Whether `dir` is a folder no `ensure` will reuse, or an unfinished one left alone for
    /// `leftoverAge` (`removeLeftovers`). Anything that cannot be read says no.
    private func isLeftover(_ dir: URL, now: Date) -> Bool {
        // The entry itself, a link not followed.
        let attributes = try? FileManager.default.attributesOfItem(atPath: dir.path)
        guard attributes?[.type] as? FileAttributeType == .typeDirectory else { return false }
        switch versionIn(dir.appendingPathComponent(Self.marker)) {
        case .current, .unreadable: return false
        case .other, .missing: break
        }
        switch versionIn(dir.appendingPathComponent(Self.stamp)) {
        case .unreadable: return false
        case .other, .missing: return true
        case .current:
            guard let changed = Self.lastChange(dir) else { return false }
            return now.timeIntervalSince(changed) >= Self.leftoverAge
        }
    }

    /// The newest modification date of `dir` and everything in it; nil when one cannot be read.
    private static func lastChange(_ dir: URL) -> Date? {
        let fileManager = FileManager.default
        guard let names = try? fileManager.subpathsOfDirectory(atPath: dir.path) else { return nil }
        var newest: Date?
        for path in [dir.path] + names.map({ dir.appendingPathComponent($0).path }) {
            guard let date = (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return nil }
            newest = max(newest ?? date, date)
        }
        return newest
    }

    /// The pair whose folder is named `name`; nil for a name the store does not give.
    private static func pair(named name: String) -> ModelPair? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let source = Language.fromCodeOrNull(String(parts[0])),
              let target = Language.fromCodeOrNull(String(parts[1])) else { return nil }
        return ModelPair(source: source, target: target)
    }

    private func scanInstalled() -> [InstalledPack] {
        scans.add(1, ordering: .relaxed)
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: rootDir.path)) ?? []
        return names.compactMap { name -> InstalledPack? in
            let dir = rootDir.appendingPathComponent(name, isDirectory: true)
            guard isInstalled(dir: dir), let pair = Self.pair(named: name) else { return nil }
            return InstalledPack(pair: pair, bytes: Self.treeSize(dir))
        }.sorted { $0.pair.id < $1.pair.id }
    }

    private static func treeSize(_ dir: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Verify

    /// Checks the pack's files against `hashes.v1`: every pack file listed once, nothing else
    /// listed, each hash matching. Throws `OfflinePackCorruptError` otherwise (a missing or
    /// unreadable `hashes.v1` included). Deletes nothing: `markCorrupt` does.
    public func verify(_ pair: ModelPair) throws {
        let corrupt = OfflinePackCorruptError(pair: pair)
        let dir = packDir(pair)
        guard let entry = manifest.find(pair),
              let data = try? Data(contentsOf: dir.appendingPathComponent(Self.hashes)) else { throw corrupt }
        var expected: Set<String> = [Self.model, Self.vocab, Self.shortlist]
        if entry.targetVocab != nil { expected.insert(Self.targetVocab) }
        var listed: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { continue }
            let fields = line.components(separatedBy: "  ")
            guard fields.count == 2, fields[0].count == 64, expected.contains(fields[1]),
                  listed[fields[1]] == nil else { throw corrupt }
            listed[fields[1]] = fields[0]
        }
        guard Set(listed.keys) == expected else { throw corrupt }
        for (name, hash) in listed {
            guard let actual = try? Self.sha256(dir.appendingPathComponent(name)), actual == hash else { throw corrupt }
        }
    }
}

/// One writer per pack: `Mutex.withLock` for async code, first come first served. A waiter that
/// asked for a cancellable lock leaves the queue when its task is cancelled.
final class PackLock: Sendable {
    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var locked = false
        var waiters: [Waiter] = []
        var nextID: UInt64 = 0
    }

    private let state = Mutex(State())

    var waiting: Int { state.withLock { $0.waiters.count } }
    var isLocked: Bool { state.withLock { $0.locked } }

    func lock(cancellable: Bool) async throws {
        let id = state.withLock { state -> UInt64 in
            state.nextID += 1
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome = state.withLock { state -> Bool? in
                    if cancellable && Task.isCancelled { return nil }
                    if !state.locked {
                        state.locked = true
                        return true
                    }
                    state.waiters.append(Waiter(id: id, continuation: continuation))
                    return false
                }
                switch outcome {
                case nil: continuation.resume(throwing: CancellationError())
                case true?: continuation.resume()
                case false?: break
                }
            }
        } onCancel: {
            guard cancellable else { return }
            let removed = state.withLock { state -> Waiter? in
                guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return state.waiters.remove(at: index)
            }
            removed?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Takes the lock if nobody holds it; false (and no waiting) otherwise.
    func lockIfFree() -> Bool {
        state.withLock { state in
            guard !state.locked else { return false }
            state.locked = true
            return true
        }
    }

    /// Hands the lock to the next waiter, or frees it.
    func unlock() {
        let next = state.withLock { state -> Waiter? in
            if state.waiters.isEmpty {
                state.locked = false
                return nil
            }
            return state.waiters.removeFirst()
        }
        next?.continuation.resume()
    }
}
