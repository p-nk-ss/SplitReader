import Testing
@testable import MirrolitCore

@Suite struct FileKeysTests {
    @Test("deterministic_sameInput_sameId") func deterministicSameInputSameId() {
        #expect(stableId("content://book/1") == stableId("content://book/1"))
    }

    @Test("differentInputs_differentIds") func differentInputsDifferentIds() {
        #expect(stableId("content://book/1") != stableId("content://book/2"))
    }

    @Test("hexAndStableLength") func hexAndStableLength() {
        let id = stableId("file:///data/user/0/app/files/catalog/42.epub")
        #expect(id.utf16Length == 16)
        #expect(id.allSatisfy { "0123456789abcdef".contains($0) }, "id must be lowercase hex")
    }

    @Test("noCollisionsAcrossRealisticKeys") func noCollisionsAcrossRealisticKeys() {
        let keys = (1...1000).map { "content://com.android.providers/document/\($0)" }
        #expect(Set(keys.map { stableId($0) }).count == keys.count)
    }

    /// Not in the Kotlin test: pins the SHA-256 of the key's UTF-8 bytes, as Android names the files
    /// (values from `printf '%s' <key> | shasum -a 256`).
    @Test func matchesSha256OfTheUTF8Key() {
        #expect(stableId("content://book/1") == "bf3590247084f7d4")
        #expect(stableId("книга/𠀋") == "25b3764286bf1f32")
    }
}
