import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The shipped manifest (the Android asset, read in place) is the only thing between a Language and
/// a download URL; it must be complete and sane. Port of `BergamotManifestTest.kt`.
struct BergamotManifestTests {
    private static func shipped() throws -> BergamotManifest {
        try BergamotManifest.parse(Data(contentsOf: repoRoot.appendingPathComponent("app/src/main/assets/bergamot/manifest.json")))
    }

    private static func pair(_ source: Language, _ target: Language) -> ModelPair {
        ModelPair(source: source, target: target)!
    }

    @Test("every non-English language has both directions")
    func bothDirections() throws {
        let manifest = try Self.shipped()
        let nonEnglish = Language.allCases.filter { $0 != .english }
        #expect(manifest.packs.count == nonEnglish.count * 2)
        for lang in nonEnglish {
            #expect(manifest.find(Self.pair(.english, lang)) != nil, "en→\(lang.code)")
            #expect(manifest.find(Self.pair(lang, .english)) != nil, "\(lang.code)→en")
        }
    }

    @Test("model entries carry a 64-hex sha256 and a positive size")
    func modelHashAndSize() throws {
        for p in try Self.shipped().packs {
            #expect((p.model.sha256 ?? "").wholeMatch(of: /[0-9a-f]{64}/) != nil, "\(p.pair.id)")
            #expect((p.model.size ?? 0) > 0, "\(p.pair.id)")
        }
    }

    @Test("paths are relative and baseUrl is https")
    func relativePathsHttpsBase() throws {
        let manifest = try Self.shipped()
        #expect(manifest.baseUrl.hasPrefix("https://"))
        for p in manifest.packs {
            for f in [p.model, p.vocab, p.shortlist] + (p.targetVocab.map { [$0] } ?? []) {
                #expect(f.path.hasPrefix("models/") && f.path.hasSuffix(".gz"), "\(f.path)")
            }
        }
    }

    @Test("split-vocab packs carry a target vocab and shared-vocab packs do not")
    func targetVocab() throws {
        let manifest = try Self.shipped()
        for lang in [Language.japanese, .korean, .chinese] {
            #expect(manifest.find(Self.pair(.english, lang))?.targetVocab != nil, "\(lang.code)")
        }
        #expect(manifest.find(Self.pair(.english, .russian))?.targetVocab == nil)
        #expect(manifest.find(Self.pair(.english, .russian)) != nil)
    }

    private static func onePack(source: String, target: String) -> Data {
        Data("""
        {"version":1,"baseUrl":"https://x","packs":[{"source":"\(source)","target":"\(target)","architecture":"tiny",
        "model":{"path":"models/a.gz","size":1,"sha256":"\(String(repeating: "a", count: 64))"},"vocab":{"path":"models/v.gz"},"shortlist":{"path":"models/s.gz"}}]}
        """.utf8)
    }

    @Test("parse rejects a manifest with an unknown language code")
    func unknownCode() {
        #expect(throws: BergamotManifestError(message: "unknown language code xx")) {
            try BergamotManifest.parse(Self.onePack(source: "en", target: "xx"))
        }
    }

    @Test("parse accepts the one-pack fixture with known codes")
    func onePackParses() throws {
        let manifest = try BergamotManifest.parse(Self.onePack(source: "en", target: "de"))
        #expect(manifest.version == 1)
        #expect(manifest.packs.map(\.pair) == [Self.pair(.english, .german)])
        #expect(manifest.packs[0].model == ManifestFile(path: "models/a.gz", size: 1, sha256: String(repeating: "a", count: 64)))
        #expect(manifest.packs[0].vocab == ManifestFile(path: "models/v.gz", size: nil, sha256: nil))
    }

    @Test("parse rejects a pack with no English side")
    func nonEnglishPair() {
        #expect(throws: BergamotManifestError(message: "no model pair ru-de")) {
            try BergamotManifest.parse(Self.onePack(source: "ru", target: "de"))
        }
    }

    @Test("parse rejects an empty object")
    func emptyObject() {
        #expect(throws: (any Error).self) { try BergamotManifest.parse(Data("{}".utf8)) }
    }

    @Test("parse rejects truncated JSON")
    func truncated() throws {
        let whole = try Data(contentsOf: repoRoot.appendingPathComponent("app/src/main/assets/bergamot/manifest.json"))
        #expect(throws: (any Error).self) { try BergamotManifest.parse(whole.prefix(whole.count / 2)) }
    }

    @Test("find returns the first pack of the pair and nil for a pair not listed")
    func findFirst() throws {
        let manifest = try BergamotManifest.parse(Self.onePack(source: "en", target: "de"))
        #expect(manifest.find(Self.pair(.english, .german))?.source == "en")
        #expect(manifest.find(Self.pair(.german, .english)) == nil)
    }

    @Test("a file's URL is baseUrl without its trailing slashes, a slash and the path")
    func fileURL() throws {
        let manifest = BergamotManifest(version: 1, baseUrl: "https://host.example/bucket//", packs: [])
        let file = ManifestFile(path: "models/en-de/model.bin.gz", size: nil, sha256: nil)
        #expect(manifest.url(file)?.absoluteString == "https://host.example/bucket/models/en-de/model.bin.gz")
        let shipped = try Self.shipped()
        let pack = try #require(shipped.find(Self.pair(.english, .ukrainian)))
        #expect(shipped.url(pack.model)?.absoluteString == shipped.baseUrl + "/" + pack.model.path)
    }
}
