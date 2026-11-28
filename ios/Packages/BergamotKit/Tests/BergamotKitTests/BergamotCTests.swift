import BergamotKit
import Foundation
import Testing

/// Directory holding `<src><tgt>/` packs from ios/tools/bergamot/fetch-pack.sh. xcodebuild passes
/// `TEST_RUNNER_BERGAMOT_PACKS` to the test process as `BERGAMOT_PACKS`.
private let packsRoot: String? = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"].flatMap { $0.isEmpty ? nil : $0 }

private let needsPacks = Testing.ConditionTrait.enabled(
    if: packsRoot != nil,
    "BERGAMOT_PACKS is unset: run ios/tools/bergamot/fetch-pack.sh en de and pass TEST_RUNNER_BERGAMOT_PACKS"
)

/// The same YAML shape the Android app loads packs with (BergamotConfig.kt), without a prefix file.
private func configYaml(model: String, vocab: String, targetVocab: String, shortlist: String) -> String {
    return """
    models: [\(model)]
    vocabs: [\(vocab), \(targetVocab)]
    shortlist: [\(shortlist), false]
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

private func packPath(_ pair: String, _ name: String) -> String {
    URL(fileURLWithPath: packsRoot!).appendingPathComponent(pair).appendingPathComponent(name).path
}

private func configYaml(pair: String) -> String {
    let trg = FileManager.default.fileExists(atPath: packPath(pair, "vocab.trg.spm")) ? "vocab.trg.spm" : "vocab.spm"
    return configYaml(
        model: packPath(pair, "model.bin"), vocab: packPath(pair, "vocab.spm"),
        targetVocab: packPath(pair, trg), shortlist: packPath(pair, "lex.s2t.bin")
    )
}

/// A fresh temporary directory for files a test writes.
private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bergamot-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func lastError() -> String { String(cString: bergamot_last_error()) }

/// Translates through the C API; nil when it returns NULL.
private func translate(_ handle: Int64, _ text: String) -> String? {
    guard let out = bergamot_translate(handle, text) else { return nil }
    defer { bergamot_free_string(out) }
    return String(cString: out)
}

private func loadEnDe() throws -> Int64 {
    let handle = bergamot_load(configYaml(pair: "ende"))
    try #require(handle != 0, "load failed: \(lastError())")
    return handle
}

private let paragraph600 = """
    The old lighthouse keeper climbed the narrow stairs every evening, carrying a lamp and a small \
    notebook in which he wrote down the colour of the sea. For forty years he had watched the ships \
    pass the rocks below, and he knew each captain by the way they turned their vessels into the \
    wind. His daughter, who lived in the city, wrote to him every month and asked him to come home, \
    but he always answered that the light could not keep itself. One winter a storm broke the great \
    window at the top of the tower, and he spent three nights holding a lantern in the cold. \
    By spring the glass was mended again.
    """

@Suite(.serialized) struct BergamotCTests {
    @Test("malformed config fails without crashing")
    func malformedConfig() {
        #expect(bergamot_load("not: [valid") == 0)
        #expect(!lastError().isEmpty)
    }

    @Test("translate on handle zero fails")
    func translateOnZero() {
        #expect(bergamot_translate(0, "Hello") == nil)
        #expect(!lastError().isEmpty)
    }

    @Test("unload of unknown handle is a no-op")
    func unloadUnknown() {
        bergamot_unload(12345)
    }

    @Test("valid config with missing files fails without crashing")
    func missingFiles() {
        let missing = "/nonexistent/bergamot-\(UUID().uuidString)"
        let yaml = configYaml(
            model: "\(missing)/model.bin", vocab: "\(missing)/vocab.spm",
            targetVocab: "\(missing)/vocab.spm", shortlist: "\(missing)/lex.s2t.bin"
        )
        #expect(bergamot_load(yaml) == 0)
        #expect(!lastError().isEmpty)
    }

    @Test("garbage pack files fail without crashing")
    func garbageFiles() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let garbage = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        for name in ["model.bin", "vocab.spm", "lex.s2t.bin"] {
            try garbage.write(to: dir.appendingPathComponent(name))
        }
        func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
        let yaml = configYaml(
            model: path("model.bin"), vocab: path("vocab.spm"),
            targetVocab: path("vocab.spm"), shortlist: path("lex.s2t.bin")
        )
        #expect(bergamot_load(yaml) == 0)
        #expect(!lastError().isEmpty)
    }

    @Test("translates english to german", needsPacks)
    func translatesEnDe() throws {
        let handle = try loadEnDe()
        defer { bergamot_unload(handle) }
        let input = "The weather is nice today."
        let out = try #require(translate(handle, input), "translate failed: \(lastError())")
        #expect(!out.isEmpty)
        #expect(out != input)
        #expect(out.contains("Wetter"), "got: \(out)")

        #expect(paragraph600.count >= 590 && paragraph600.count <= 610)
        let start = Date()
        let long = try #require(translate(handle, paragraph600), "translate failed: \(lastError())")
        let seconds = Date().timeIntervalSince(start)
        #expect(!long.isEmpty)
        print("BERGAMOT_TIMING: \(paragraph600.count)-character paragraph translated in \(String(format: "%.2f", seconds)) s: \(long.prefix(120))…")
    }

    @Test("empty text returns empty", needsPacks)
    func emptyText() throws {
        let handle = try loadEnDe()
        defer { bergamot_unload(handle) }
        #expect(translate(handle, "") == "")
    }

    @Test("eight concurrent calls all return", needsPacks)
    func concurrentCalls() async throws {
        let handle = try loadEnDe()
        defer { bergamot_unload(handle) }
        let input = "The children are playing in the garden behind the house."
        let expected = try #require(translate(handle, input), "translate failed: \(lastError())")
        let results = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<8 { group.addTask { translate(handle, input) } }
            var all: [String?] = []
            for await r in group { all.append(r) }
            return all
        }
        #expect(results.count == 8)
        #expect(results.allSatisfy { $0 == expected }, "\(results)")
    }

    @Test("load unload load", needsPacks)
    func loadUnloadLoad() throws {
        let first = try loadEnDe()
        bergamot_unload(first)
        let second = try loadEnDe()
        defer { bergamot_unload(second) }
        #expect(translate(second, "Good morning.")?.isEmpty == false, "\(lastError())")
        #expect(translate(first, "Good morning.") == nil)
        #expect(!lastError().isEmpty)
    }

    @Test("truncated model fails, then a good load still translates", needsPacks)
    func truncatedModel() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try Data(contentsOf: URL(fileURLWithPath: packPath("ende", "model.bin")))
        let truncated = dir.appendingPathComponent("model.bin")
        try model.prefix(model.count / 2).write(to: truncated)
        let yaml = configYaml(
            model: truncated.path, vocab: packPath("ende", "vocab.spm"),
            targetVocab: packPath("ende", "vocab.spm"), shortlist: packPath("ende", "lex.s2t.bin")
        )
        let bad = bergamot_load(yaml)
        if bad == 0 {
            #expect(!lastError().isEmpty)
        } else {
            // Loading may be lazy; then the first translation must fail instead.
            defer { bergamot_unload(bad) }
            #expect(translate(bad, "The weather is nice today.") == nil)
            #expect(!lastError().isEmpty)
        }

        let good = try loadEnDe()
        defer { bergamot_unload(good) }
        #expect(translate(good, "The weather is nice today.")?.contains("Wetter") == true, "\(lastError())")
    }
}
