import Foundation
import Testing
@testable import MirrolitCore

/// A port of `CiphertextTest.kt`.
@Suite struct CiphertextTests {
    private let page = #"<?xml version="1.0"?><html><head><title>Глава</title></head><body><p>Он пришёл. 他来了。</p></body></html>"#

    @Test("random bytes are ciphertext, whatever they begin with")
    func randomBytes() {
        let starts = ["", "<", "<?xml", "<html><p>"].map { Data($0.utf8) } + [Data([0xEF, 0xBB, 0xBF]), Data([0xFF, 0xFE]), Data([0xFE, 0xFF])]
        for start in starts {
            #expect((1...300).filter { !looksEncrypted(start + pseudoRandomBytes(1500, seed: $0)) } == [], "\(start as NSData)")
        }
    }

    @Test("most of the shortest ciphertexts are told too")
    func shortest() {
        #expect((1...1000).filter { looksEncrypted(pseudoRandomBytes(48, seed: $0)) }.count > 950)
    }

    @Test("markup is not, in any encoding and after anything that may stand before it")
    func markup() throws {
        let shiftJIS = String.Encoding.shiftJIS, iso2022 = String.Encoding.iso2022JP
        for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian, .utf16, .windowsCP1251, shiftJIS, iso2022] {
            for before in ["", "\u{FEFF}", "\r\n\t  \u{C}", String(repeating: "<!-- a comment, \u{1} -->\n", count: 3)] {
                let bytes = try #require((before + page).data(using: encoding, allowLossyConversion: true))
                #expect(!looksEncrypted(bytes), "\(encoding) after '\(before)'")
            }
        }
    }

    @Test("a long page in Cyrillic or Chinese UTF-16 is not")
    func longUTF16() throws {
        for text in ["Он пришёл домой поздно. ", "他来了又走了丁上下不与世界"] {
            for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
                #expect(!looksEncrypted(try #require(("<html><body><p>" + String(repeating: text, count: 500)).data(using: encoding))))
            }
        }
    }

    @Test("text with no tag, nothing at all and a page with a few stray control bytes are not")
    func strayControls() throws {
        #expect(!looksEncrypted(Data("Just some text, not a page.".utf8)))
        #expect(!looksEncrypted(try #require("Привет".data(using: .windowsCP1251))))
        #expect(!looksEncrypted(Data()))
        #expect(!looksEncrypted(Data("<p>A\u{1} page with\u{2} dirt in it, as old converters left it behind.</p>".utf8)))
        #expect(!looksEncrypted(Data("<p>A page</p>".utf8) + Data(count: 3000)), "cut off by zeros")
        #expect(!looksEncrypted((Data([1, 2, 3]) + Data("<p>A page</p>".utf8))[3...]), "a slice is read from its own start")
    }
}
