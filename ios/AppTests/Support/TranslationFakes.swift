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

/// Logs "fetch <file name>" for every fetch, then asks the wrapped fetcher.
struct RecordingFetcher: PackFetcher {
    let wrapped: any PackFetcher
    let log: EventLog

    func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
               onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        log.add("fetch \(url.lastPathComponent)")
        return try await wrapped.fetch(url, offset: offset, onStart: onStart, onChunk: onChunk)
    }
}

/// A local pack folder (`<root>/packs/ende/…`, the `-debugPacks` layout) and a manifest naming en→de
/// and en→fr (en→fr has no folder: its download fails) under bucket-like paths.
enum TestPacks {
    static let model = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    static let enDe = ModelPair(source: .english, target: .german)!

    static func write(in root: URL) throws -> (folder: URL, manifest: BergamotManifest) {
        let folder = root.appendingPathComponent("packs", isDirectory: true)
        let ende = folder.appendingPathComponent("ende", isDirectory: true)
        try FileManager.default.createDirectory(at: ende, withIntermediateDirectories: true)
        try model.write(to: ende.appendingPathComponent("model.bin"))
        try Data("vocab".utf8).write(to: ende.appendingPathComponent("vocab.spm"))
        try Data("lex".utf8).write(to: ende.appendingPathComponent("lex.s2t.bin"))
        let sha = SHA256.hash(data: model).map { String(format: "%02x", $0) }.joined()
        func pack(_ target: String) -> String {
            let dir = "models/en-\(target)/run_x/exported"
            return """
            {"source":"en","target":"\(target)","architecture":"base-memory",
             "model":{"path":"\(dir)/model.en\(target).intgemm.alphas.bin.gz","size":\(model.count),"sha256":"\(sha)"},
             "vocab":{"path":"\(dir)/vocab.en\(target).spm.gz"},
             "shortlist":{"path":"\(dir)/lex.50.50.en\(target).s2t.bin.gz"}}
            """
        }
        let json = #"{"version":1,"baseUrl":"https://packs.test/bucket","packs":["# + pack("de") + "," + pack("fr") + "]}"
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
