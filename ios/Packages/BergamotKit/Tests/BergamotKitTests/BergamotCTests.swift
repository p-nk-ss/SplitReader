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
private func configYaml(pair: String) -> String {
    let dir = URL(fileURLWithPath: packsRoot!).appendingPathComponent(pair)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    let target = FileManager.default.fileExists(atPath: path("vocab.trg.spm")) ? path("vocab.trg.spm") : path("vocab.spm")
    return """
    models: [\(path("model.bin"))]
    vocabs: [\(path("vocab.spm")), \(target)]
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
}
