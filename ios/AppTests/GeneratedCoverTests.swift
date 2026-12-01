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
}
