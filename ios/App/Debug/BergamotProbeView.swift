#if DEBUG
import CryptoKit
import Foundation
import MirrolitData
import os
import SwiftUI

/// Debug tool: downloads the en→de Offline HQ pack and translates one fixed paragraph, to check
/// bergamot-translator on real hardware. Not the engine's pack store (no resume, no LRU, one pair).
struct BergamotProbeView: View {
    let palette: ReaderPalette
    @State private var progress = ""
    @State private var german = ""
    @State private var timing = ""
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Button("Download en→de") { Task { await download() } }
                    Button("Translate") { Task { await translate() } }
                }
                .prominentButton(palette)
                .disabled(busy)

                if !progress.isEmpty { Text(progress).font(.callout).monospacedDigit() }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if !timing.isEmpty { Text(timing).font(.headline).monospacedDigit() }
                if !german.isEmpty { Text(german).textSelection(.enabled) }

                Divider()
                Text(BergamotProbe.paragraph).foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle("Bergamot probe")
    }

    private func download() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = ""
        do {
            // Lines arrive from URLSession's delegate queue as well as from here.
            try await BergamotProbe.download { line in
                Task { @MainActor in progress = line }
            }
        } catch {
            self.error = "Download failed: \((error as? ProbeFailure)?.message ?? error.localizedDescription)"
        }
    }

    private func translate() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = ""
        german = ""
        timing = ""
        // The C calls block: run them off the main actor.
        let outcome = await Task.detached(priority: .userInitiated) { BergamotProbe.translateParagraph() }.value
        switch outcome {
        case .success(let result):
            german = result.text
            timing = "Load \(result.loadMs) ms · model read \(result.modelReadMs) ms · "
                + "translate \(BergamotProbe.paragraph.count) characters in \(result.translateMs) ms"
        case .failure(let failure):
            error = failure.message
        }
    }
}

struct ProbeFailure: Error, Sendable {
    let message: String
}

struct ProbeResult: Sendable {
    let text: String
    let loadMs: Int
    let modelReadMs: Int
    let translateMs: Int
}

enum BergamotProbe {
    /// Plain, neutral prose written for this probe (594 characters).
    static let paragraph = """
        On Saturday morning the rain stopped just after nine, and the streets of the little town began \
        to dry in the pale sun. I put on a light coat and walked down to the river, past the bakery, the \
        closed post office and the square where a few people were setting up tables for the weekly \
        market. The air smelled of wet stone and fresh bread. Near the bridge an old man was feeding the \
        ducks, and two children were racing paper boats along the edge of the water. By noon the clouds \
        had come back from the hills, so I bought a loaf of bread, turned around and walked home along \
        the quiet side streets.
        """

    static var packDir: URL {
        URL.applicationSupportDirectory.appendingPathComponent("bergamot-probe/ende", isDirectory: true)
    }

    // MARK: Download

    private struct Manifest: Decodable {
        struct File: Decodable {
            let path: String
            let size: Int?
            let sha256: String?
        }
        struct Pack: Decodable {
            let source: String
            let target: String
            let model: File
            let vocab: File
            let targetVocab: File?
            let shortlist: File
        }
        let baseUrl: String
        let packs: [Pack]
    }

    /// Fetches the en→de files named in the bundled manifest, gunzips them and names them as Android
    /// does (BergamotModelStore). The manifest's size and sha256 (of the decompressed file) are
    /// checked where it has them: only for the model.
    /// `@concurrent`: unpacking and hashing 30 MB must not run on the caller's (main) actor.
    @concurrent static func download(progress: @escaping @Sendable (String) -> Void) async throws {
        guard let url = Bundle.main.url(forResource: "manifest", withExtension: "json") else {
            throw ProbeFailure(message: "manifest.json is not in the app bundle")
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        guard let pack = manifest.packs.first(where: { $0.source == "en" && $0.target == "de" }) else {
            throw ProbeFailure(message: "no en→de pack in the manifest")
        }
        var files = [("model.bin", pack.model), ("vocab.spm", pack.vocab)]
        if let targetVocab = pack.targetVocab { files.append(("vocab.trg.spm", targetVocab)) }
        files.append(("lex.s2t.bin", pack.shortlist))

        try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)
        for (index, (name, file)) in files.enumerated() {
            guard let remote = URL(string: manifest.baseUrl + "/" + file.path) else {
                throw ProbeFailure(message: "bad URL for \(name)")
            }
            let label = "\(name) (\(index + 1)/\(files.count))"
            progress("Downloading \(label)…")
            let tmp = try await fetch(remote, name: name) { fraction in
                progress("Downloading \(label): \(Int(fraction * 100))%")
            }
            defer { try? FileManager.default.removeItem(at: tmp) }
            progress("Unpacking \(label)…")
            let data = try gunzip(Data(contentsOf: tmp), name: name)
            if let size = file.size, data.count != size {
                throw ProbeFailure(message: "\(name): \(data.count) bytes, expected \(size)")
            }
            if let sha256 = file.sha256 {
                let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard actual == sha256 else { throw ProbeFailure(message: "\(name): sha256 mismatch") }
            }
            try data.write(to: packDir.appendingPathComponent(name), options: .atomic)
        }
        progress("Downloaded to \(packDir.path)")
    }

    /// A gzip member (RFC 1952): header, raw DEFLATE body, CRC32 and size trailer. Foundation's
    /// `.zlib` decompression reads raw DEFLATE, so the header and trailer are stripped here and the
    /// trailer's size is checked (the manifest's hash covers the model).
    private static func gunzip(_ gz: Data, name: String) throws -> Data {
        let bytes = [UInt8](gz)
        func bad(_ why: String) -> ProbeFailure { ProbeFailure(message: "\(name): not a gzip file (\(why))") }
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { throw bad("header") }
        let flags = bytes[3]
        var at = 10
        if flags & 0x04 != 0 {  // FEXTRA
            guard at + 2 <= bytes.count else { throw bad("extra") }
            at += 2 + Int(bytes[at]) + Int(bytes[at + 1]) << 8
        }
        for flag in [UInt8(0x08), 0x10] where flags & flag != 0 {  // FNAME, FCOMMENT: zero-terminated
            guard let end = bytes[min(at, bytes.count)...].firstIndex(of: 0) else { throw bad("name") }
            at = end + 1
        }
        if flags & 0x02 != 0 { at += 2 }  // FHCRC
        guard at <= bytes.count - 8 else { throw bad("truncated") }
        let body = Data(bytes[at..<(bytes.count - 8)])
        let out = try (body as NSData).decompressed(using: .zlib) as Data
        let t = bytes.count - 4
        let isize = UInt32(bytes[t]) | UInt32(bytes[t + 1]) << 8 | UInt32(bytes[t + 2]) << 16 | UInt32(bytes[t + 3]) << 24
        guard UInt32(truncatingIfNeeded: out.count) == isize else { throw bad("size") }
        return out
    }

    /// Downloads `remote` to a temporary file and returns it, reporting the fraction done every
    /// quarter second. (The async `download(from:delegate:)` never called the delegate's progress.)
    private static func fetch(_ remote: URL, name: String, onFraction: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let running = OSAllocatedUnfairLock<URLSessionDownloadTask?>(initialState: nil)
        let poller = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if let progress = running.withLock({ $0?.progress }), progress.totalUnitCount > 0 {
                    onFraction(progress.fractionCompleted)
                }
            }
        }
        defer { poller.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.downloadTask(with: remote) { tmp, response, error in
                if let error { return continuation.resume(throwing: error) }
                guard let tmp, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    return continuation.resume(throwing: ProbeFailure(message: "\(name): HTTP \(status)"))
                }
                // URLSession deletes `tmp` when this handler returns.
                let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                do {
                    try FileManager.default.moveItem(at: tmp, to: kept)
                    continuation.resume(returning: kept)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            running.withLock { $0 = task }
            task.resume()
        }
    }

    // MARK: Translate

    /// Read with the model's first translate: marian loads model.bin lazily (bergamot_c.h).
    private static let warmUp = "The weather is nice today."

    /// Blocks: call off the main actor. Loads the pack (vocab and shortlist), translates `warmUp`
    /// (reads the model), then times `paragraph` alone, and unloads.
    static func translateParagraph() -> Result<ProbeResult, ProbeFailure> {
        let bridge = BergamotBridge()
        let model = packDir.appendingPathComponent("model.bin")
        guard FileManager.default.fileExists(atPath: model.path) else {
            return .failure(ProbeFailure(message: "No pack yet: tap Download first."))
        }
        let clock = ContinuousClock()
        let loadStart = clock.now
        let handle: Int64
        do {
            handle = try bridge.loadOrThrow(configYaml: configYaml())
        } catch {
            return .failure(ProbeFailure(message: "Load failed: \(error.message)"))
        }
        defer { bridge.unload(handle: handle) }
        do {
            let warmUpStart = clock.now
            _ = try bridge.translateOrThrow(handle: handle, text: warmUp)
            let translateStart = clock.now
            let text = try bridge.translateOrThrow(handle: handle, text: paragraph)
            let end = clock.now
            return .success(ProbeResult(
                text: text, loadMs: ms(warmUpStart - loadStart),
                modelReadMs: ms(translateStart - warmUpStart), translateMs: ms(end - translateStart)
            ))
        } catch {
            return .failure(ProbeFailure(message: "Translate failed: \(error.message)"))
        }
    }

    private static func ms(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    /// The Marian config Android uses (BergamotConfig.kt), without a sentence-split prefix file.
    private static func configYaml() -> String {
        func path(_ name: String) -> String { packDir.appendingPathComponent(name).path }
        let targetVocab = FileManager.default.fileExists(atPath: path("vocab.trg.spm")) ? "vocab.trg.spm" : "vocab.spm"
        return """
        models: [\(path("model.bin"))]
        vocabs: [\(path("vocab.spm")), \(path(targetVocab))]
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
}
#endif
