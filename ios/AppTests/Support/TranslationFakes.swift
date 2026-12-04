import CryptoKit
import Foundation
import MirrolitCore
import MirrolitData
import Synchronization
import UIKit
@testable import Mirrolit

/// Events in the order they happened, from any thread.
final class EventLog: Sendable {
    private let entries = Mutex<[String]>([])

    func add(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }
}

/// The library played by a dictionary: a load gives a handle for the pack folder named in the
/// config (`en-de`), a translate answers `[en-de]<text>`. Counts every call.
final class EchoBridge: NativeBridge {
    private struct State {
        var next: Int64 = 1
        var keys: [Int64: String] = [:]
        var loads = 0
        var translates = 0
        var unloads = 0
    }

    private let state = Mutex(State())

    var loads: Int { state.withLock { $0.loads } }
    var translates: Int { state.withLock { $0.translates } }
    var unloads: Int { state.withLock { $0.unloads } }

    func load(configYaml: String) -> Int64 {
        let key = configYaml.firstMatch(of: /\/([a-z]{2}-[a-z]{2})\//).map { String($0.output.1) } ?? "?"
        return state.withLock { s in
            s.loads += 1
            let handle = s.next
            s.next += 1
            s.keys[handle] = key
            return handle
        }
    }

    func translate(handle: Int64, text: String) -> String? {
        state.withLock { s in
            s.translates += 1
            return s.keys[handle].map { "[\($0)]\(text)" }
        }
    }

    func unload(handle: Int64) {
        state.withLock { s in
            s.unloads += 1
            s.keys[handle] = nil
        }
    }

    func lastError() -> String { "" }
}

/// Says every text is English; counts the questions.
final class CountingDetector: LanguageDetector {
    private let count = Mutex(0)
    var calls: Int { count.withLock { $0 } }

    func identify(_ text: String) async -> String? {
        count.withLock { $0 += 1 }
        return "en"
    }

    func identifyConfident(_ text: String) async -> String? {
        count.withLock { $0 += 1 }
        return "en"
    }
}

/// Runs the body at once, logging "begin <name>" before and "end <name>" (or "threw <name>") after.
struct RecordingBackgroundWork: BackgroundWork {
    let log: EventLog

    func run<T: Sendable>(_ name: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        log.add("begin \(name)")
        do {
            let value = try await body()
            log.add("end \(name)")
            return value
        } catch {
            log.add("threw \(name)")
            throw error
        }
    }
}

/// Logs "fetch <file name>" for every fetch and "chunk <file name>" after each chunk handed over,
/// then asks the wrapped fetcher. `beforeModel`: a model fetch waits there before it starts;
/// `afterModelChunk`: a model fetch waits there after each chunk (both end early on cancellation).
struct RecordingFetcher: PackFetcher {
    let wrapped: any PackFetcher
    let log: EventLog
    var beforeModel: AsyncGate?
    var afterModelChunk: AsyncGate?

    func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
               onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        let name = url.lastPathComponent
        let isModel = name.hasPrefix("model.")
        log.add("fetch \(name)")
        if isModel, let beforeModel { await beforeModel.wait() }
        let after = isModel ? afterModelChunk : nil
        let log = log
        return try await wrapped.fetch(url, offset: offset, onStart: onStart) { chunk in
            try await onChunk(chunk)
            log.add("chunk \(name)")
            if let after { await after.wait() }
        }
    }
}

/// A gate: `wait()` suspends until `open()` (or until the waiting task is cancelled).
final class AsyncGate: Sendable {
    private struct State {
        var isOpen = false
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Mutex(State())

    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let goOn = state.withLock { state -> Bool in
                    if state.isOpen || Task.isCancelled { return true }
                    state.waiting[id] = continuation
                    return false
                }
                if goOn { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.waiting.removeValue(forKey: id) }?.resume()
        }
    }

    func open() {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isOpen = true
            let waiting = Array(state.waiting.values)
            state.waiting = [:]
            return waiting
        }
        waiting.forEach { $0.resume() }
    }
}

/// Plays `UIApplication`'s background tasks: grants ids 1, 2, …, keeps each expiration handler so
/// the test can fire it, records every end, and logs "begin <name>" to `log`.
@MainActor
final class FakeHost: BackgroundTaskHost {
    var granted = true
    var begun: [(name: String?, id: UIBackgroundTaskIdentifier)] = []
    var ended: [UIBackgroundTaskIdentifier] = []
    var expirations: [@MainActor @Sendable () -> Void] = []
    nonisolated let log: EventLog

    init(log: EventLog = EventLog()) {
        self.log = log
    }

    func beginBackgroundTask(
        withName taskName: String?, expirationHandler handler: (@MainActor @Sendable () -> Void)?
    ) -> UIBackgroundTaskIdentifier {
        guard granted else { return .invalid }
        let id = UIBackgroundTaskIdentifier(rawValue: begun.count + 1)
        begun.append((taskName, id))
        log.add("begin \(taskName ?? "")")
        if let handler { expirations.append(handler) }
        return id
    }

    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {
        ended.append(identifier)
    }
}

/// A local pack folder (the `-debugPacks` layout: `<root>/packs/ende/…`, `deen/`, `enfr/`) and a
/// manifest naming en→de, de→en, en→fr and en→it under bucket-like paths. en→it has no folder: its
/// download fails as without network.
enum TestPacks {
    static let model = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    static let enDe = ModelPair(source: .english, target: .german)!
    static let deEn = ModelPair(source: .german, target: .english)!
    static let enFr = ModelPair(source: .english, target: .french)!

    static func write(in root: URL) throws -> (folder: URL, manifest: BergamotManifest) {
        let folder = root.appendingPathComponent("packs", isDirectory: true)
        for pair in ["ende", "deen", "enfr"] {
            let dir = folder.appendingPathComponent(pair, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try model.write(to: dir.appendingPathComponent("model.bin"))
            try Data("vocab".utf8).write(to: dir.appendingPathComponent("vocab.spm"))
            try Data("lex".utf8).write(to: dir.appendingPathComponent("lex.s2t.bin"))
        }
        let sha = SHA256.hash(data: model).map { String(format: "%02x", $0) }.joined()
        func pack(_ source: String, _ target: String) -> String {
            let dir = "models/\(source)-\(target)/run_x/exported"
            return """
            {"source":"\(source)","target":"\(target)","architecture":"base-memory",
             "model":{"path":"\(dir)/model.\(source)\(target).intgemm.alphas.bin.gz","size":\(model.count),"sha256":"\(sha)"},
             "vocab":{"path":"\(dir)/vocab.\(source)\(target).spm.gz"},
             "shortlist":{"path":"\(dir)/lex.50.50.\(source)\(target).s2t.bin.gz"}}
            """
        }
        let packs = [pack("en", "de"), pack("de", "en"), pack("en", "fr"), pack("en", "it")].joined(separator: ",")
        let json = #"{"version":1,"baseUrl":"https://packs.test/bucket","packs":["# + packs + "]}"
        return (folder, try BergamotManifest.parse(Data(json.utf8)))
    }
}

/// A fresh temp folder, removed afterwards.
func withTempRoot<T>(
    isolation: isolated (any Actor)? = #isolation, _ body: (URL) async throws -> T
) async throws -> T {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    return try await body(root)
}
