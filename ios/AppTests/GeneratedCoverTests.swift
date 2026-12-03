import Testing
@testable import Mirrolit

/// A generated cover keeps its look across launches: its hash is FNV-1a, not Swift's per-process
/// seeded `hashValue`.
struct GeneratedCoverTests {
    @Test("the cover hash is FNV-1a of the key's UTF-8")
    func stableHash() {
        // Published FNV-1a 64-bit test vectors.
        #expect(CoverSpec.fnv1a("") == 0xcbf2_9ce4_8422_2325)
        #expect(CoverSpec.fnv1a("a") == 0xaf63_dc4c_8601_ec8c)
        #expect(CoverSpec.fnv1a("foobar") == 0x8594_4171_f739_67e8)
    }

    @Test("a book's palette and motif come from the stable hash of its key")
    func specFromStableHash() {
        // Expected values computed from FNV-1a outside Swift: `hashValue` would give others.
        #expect(CoverSpec(key: String(repeating: "a", count: 64)) == CoverSpec(background: 0x604163, ink: 0xEFDAB6, motif: .leaf))
        #expect(CoverSpec(key: String(repeating: "b", count: 64)) == CoverSpec(background: 0x1E1A12, ink: 0xC49645, motif: .cathedral))
        #expect(CoverSpec(key: String(repeating: "0123456789abcdef", count: 4)) == CoverSpec(background: 0x3C4663, ink: 0xE5DAB8, motif: .cathedral))
    }
}
