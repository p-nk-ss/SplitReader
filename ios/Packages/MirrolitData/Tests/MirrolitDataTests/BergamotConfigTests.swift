import Foundation
import Testing
@testable import MirrolitData

/// The Marian config is Android's text (HQ notes §3) with every path double-quoted.
struct BergamotConfigTests {
    /// HQ notes §3, verbatim, with `<dir>` for the pack folder and the second vocab given.
    static func expected(dir: String, targetVocab: String) -> String {
        """
        models: ["\(dir)/model.bin"]
        vocabs: ["\(dir)/vocab.spm", "\(dir)/\(targetVocab)"]
        shortlist: ["\(dir)/lex.s2t.bin", false]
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

    @Test("a pack without vocab.trg.spm reads vocab.spm twice")
    func sharedVocab() throws {
        try withTempDir { root in
            let dir = root.appendingPathComponent("en-de")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            #expect(bergamotConfigYaml(packDir: dir) == Self.expected(dir: dir.path, targetVocab: "vocab.spm"))
        }
    }

    @Test("a pack with vocab.trg.spm reads it as the target vocab")
    func targetVocab() throws {
        try withTempDir { root in
            let dir = root.appendingPathComponent("en-ja")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("trg".utf8).write(to: dir.appendingPathComponent("vocab.trg.spm"))
            #expect(bergamotConfigYaml(packDir: dir) == Self.expected(dir: dir.path, targetVocab: "vocab.trg.spm"))
        }
    }

    @Test("a prefix file is appended as the last line")
    func prefixFile() throws {
        try withTempDir { root in
            let dir = root.appendingPathComponent("ru-en")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let prefix = root.appendingPathComponent("ssplit/nonbreaking_prefix.ru")
            #expect(bergamotConfigYaml(packDir: dir, prefixFile: prefix)
                == Self.expected(dir: dir.path, targetVocab: "vocab.spm") + "\nssplit-prefix-file: \"\(prefix.path)\"")
        }
    }

    @Test("backslashes and double quotes in a path are escaped")
    func escaping() {
        let dir = URL(fileURLWithPath: "/a\\b \"c\" #d, [e]: f")
        let yaml = bergamotConfigYaml(packDir: dir)
        #expect(yaml.hasPrefix("models: [\"/a\\\\b \\\"c\\\" #d, [e]: f/model.bin\"]\n"))
    }
}

#if canImport(BergamotKit)
private let packsRoot: String? = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"].flatMap { $0.isEmpty ? nil : $0 }

/// The real bridge parses the quoted config (simulator, needs `TEST_RUNNER_BERGAMOT_PACKS`).
@Suite(.serialized, .enabled(if: packsRoot != nil,
                             "BERGAMOT_PACKS is unset: run ios/tools/bergamot/fetch-pack.sh en de and pass TEST_RUNNER_BERGAMOT_PACKS"))
struct BergamotConfigBridgeTests {
    @Test("a pack path with a space and a # loads and translates in the real bridge")
    func pathWithSpaceAndHash() throws {
        try withTempDir { root in
            let dir = root.appendingPathComponent("Application Support #1, [x]/en-de")
            try FileManager.default.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: packsRoot!).appendingPathComponent("ende"), to: dir)
            let bridge = BergamotBridge()
            let handle = try bridge.loadOrThrow(configYaml: bergamotConfigYaml(packDir: dir))
            defer { bridge.unload(handle: handle) }
            #expect(try bridge.translateOrThrow(handle: handle, text: "Good morning, my friend.").contains("Morgen"))
        }
    }
}
#endif
