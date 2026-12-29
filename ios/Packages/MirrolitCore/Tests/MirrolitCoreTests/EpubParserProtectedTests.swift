import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// A port of `EpubParserProtectedTest.kt`. An EPUB whose text is encrypted says so, as a protected MOBI
/// does, instead of opening as an empty book. `META-INF/encryption.xml` alone proves nothing: it also
/// lists obfuscated fonts.
@Suite struct EpubParserProtectedTests {
    private let refused = "refused: This EPUB is DRM-protected and can't be opened."
    private let opened = #"opened: ["One", "Two"]"#
    private static let aes = "http://www.w3.org/2001/04/xmlenc#aes128-cbc"

    private func encrypted(_ uri: String, algorithm: String? = aes) -> String {
        let method = algorithm.map { #"<enc:EncryptionMethod Algorithm="\#($0)"/>"# } ?? ""
        return #"<enc:EncryptedData>\#(method)<enc:CipherData><enc:CipherReference URI="\#(uri)"/></enc:CipherData></enc:EncryptedData>"#
    }

    private func encryption(_ data: String...) -> Data {
        Data(#"<?xml version="1.0"?><encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">\#(data.joined())</encryption>"#.utf8)
    }

    private let one = Data(TestEpub.html(#"<h1>One</h1><p>Text.</p><div><img src="p.png" alt="a picture"/></div>"#).utf8)
    private let two = Data(TestEpub.html("<h1>Two</h1><p>Text.</p>").utf8)
    private let noise = pseudoRandomBytes(20_000, seed: 7)

    /// What the user gets from a book of two chapters, readable unless told otherwise, with this encryption.xml.
    private func outcome(
        _ encryptionXml: Data?,
        first: Data? = nil,
        second: Data? = nil,
        xmlName: String = "META-INF/encryption.xml",
        left: (([String]) -> Void)? = nil
    ) async throws -> String {
        try await withTempDir { dir in
            let file = try TestEpub.write(
                dir,
                [("OEBPS/nav.xhtml", noise), ("OEBPS/c1.xhtml", first ?? one), ("OEBPS/Text/ch 2.xhtml", second ?? two),
                 ("OEBPS/p.png", TestEpub.picture("P")), ("OEBPS/f.otf", pseudoRandomBytes(100, seed: 1))]
                    + (encryptionXml.map { [(xmlName, $0)] } ?? []),
                manifest: TestEpub.doc("nav", "nav.xhtml", #"properties="nav""#) + TestEpub.doc("c1", "c1.xhtml") + TestEpub.doc("c2", "Text/ch%202.xhtml") +
                    #"<item id="cover" href="p.png" media-type="image/png"/><item id="f" href="f.otf" media-type="font/otf"/>"#,
                spine: ["nav", "c1", "c2"]
            )
            let env = try EpubFixtures.environment(dir)
            let result = try await ParseBookUseCase(parsers: [EpubParser()], environment: env, crashReporter: FakeCrashReporter())(EpubFixtures.source(file))
            left?([env.filesDir.appendingPathComponent("covers"), env.filesDir.appendingPathComponent("images"), env.cacheDir]
                .flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] })
            switch result {
            case .success(let book): return "opened: \(book.chapters.map(\.title))"
            case .error(let message): return "refused: \(message)"
            }
        }
    }

    @Test("an encrypted chapter refuses the book and leaves no file")
    func encryptedChapterRefuses() async throws {
        var files: [String]?
        #expect(try await outcome(encryption(encrypted("OEBPS/c1.xhtml"), encrypted("OEBPS/Text/ch 2.xhtml")), first: noise, second: noise) { files = $0 } == refused)
        #expect(files == [])
    }

    @Test("one encrypted chapter is enough, its name percent-encoded or not")
    func oneIsEnough() async throws {
        #expect(try await outcome(encryption(encrypted("OEBPS/Text/ch 2.xhtml")), second: noise) == refused)
        #expect(try await outcome(encryption(encrypted("OEBPS/Text/ch%202.xhtml")), second: noise) == refused)
        #expect(try await outcome(encryption(encrypted("OEBPS/Text/ch+2.xhtml")), second: noise) == refused)
    }

    @Test("ciphertext that begins like markup is refused")
    func beginsLikeMarkup() async throws {
        #expect(try await outcome(encryption(encrypted("OEBPS/c1.xhtml")), first: Data("<".utf8) + noise) == refused)
    }

    @Test("a book whose protection was removed opens though its list stayed")
    func protectionRemoved() async throws {
        let list = encryption(encrypted("OEBPS/c1.xhtml"), encrypted("OEBPS/Text/ch 2.xhtml"))
        #expect(try await outcome(list) == opened)
        #expect(try await outcome(list, first: Data([0xEF, 0xBB, 0xBF]) + one, second: Data("\n <!-- note -->\n".utf8) + two) == opened)
        let utf16 = Data([0xFF, 0xFE]) + String(decoding: two, as: UTF8.self).data(using: .utf16LittleEndian)!
        #expect(try await outcome(list, second: utf16) == opened)
    }

    @Test("one listed chapter that cannot be read refuses the book though another can")
    func oneOfTwoCannotBeRead() async throws {
        #expect(try await outcome(encryption(encrypted("OEBPS/c1.xhtml"), encrypted("OEBPS/Text/ch 2.xhtml")), second: noise) == refused)
    }

    @Test("an unreadable chapter that is not listed does not count")
    func notListed() async throws {
        #expect(try await outcome(encryption(encrypted("OEBPS/c1.xhtml")), second: noise) == #"opened: ["One"]"#)
    }

    @Test("an entry without a method or with another prefix counts")
    func withoutMethodOrPrefix() async throws {
        #expect(try await outcome(encryption(encrypted("OEBPS/c1.xhtml", algorithm: nil)), first: noise) == refused)
        let plain = String(decoding: encryption(encrypted("OEBPS/c1.xhtml")), as: UTF8.self).replacingOccurrences(of: "enc:", with: "")
        #expect(try await outcome(Data(plain.utf8), first: noise) == refused)
        #expect(try await outcome(encryption(encrypted("OEBPS/c1.xhtml")), first: noise, xmlName: "meta-inf/Encryption.xml") == refused)
    }

    @Test("obfuscated fonts, encrypted pictures and the navigation document do not count")
    func fontsDoNotCount() async throws {
        #expect(try await outcome(encryption(encrypted("OEBPS/f.otf", algorithm: "http://www.idpf.org/2008/embedding"), encrypted("OEBPS/f.otf", algorithm: "http://ns.adobe.com/pdf/enc#RC"))) == opened)
        #expect(try await outcome(encryption(encrypted("OEBPS/f.otf"), encrypted("OEBPS/p.png"), encrypted("OEBPS/nav.xhtml"), encrypted("OEBPS/gone.xhtml"))) == opened)
    }

    @Test("font obfuscation named for a chapter is not protection")
    func obfuscationOfAChapter() async throws {
        for method in ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC", " http://www.idpf.org/2008/embedding\u{A0}"] {
            #expect(try await outcome(encryption(encrypted("OEBPS/c1.xhtml", algorithm: method)), first: noise) == #"opened: ["Two"]"#, "\(method)")
        }
        // Swift only: the method is compared to the letter.
        #expect(try await outcome(encryption(encrypted("OEBPS/c1.xhtml", algorithm: "http://www.IDPF.org/2008/embedding")), first: noise) == refused)
    }

    @Test("the method that counts is the file's own, not its key's")
    func ownMethod() async throws {
        let key = #"<KeyInfo><enc:EncryptedKey><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#rsa-1_5"/><enc:CipherData><enc:CipherReference URI="OEBPS/c1.xhtml"/></enc:CipherData></enc:EncryptedKey></KeyInfo>"#
        let data = #"<enc:EncryptedData>\#(key)<enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/><enc:CipherData><enc:CipherReference URI="OEBPS/f.otf"/></enc:CipherData></enc:EncryptedData>"#
        #expect(try await outcome(encryption(data), first: noise) == #"opened: ["Two"]"#)
    }

    @Test("a malformed encryption xml does not stop a book that opens")
    func malformedList() async throws {
        for bytes in [
            Data(), pseudoRandomBytes(500, seed: 3), Data("<encryption><<<".utf8), Data("not xml".utf8),
            Data("<encryption><EncryptedData/><EncryptedData><CipherData/></EncryptedData><EncryptedData><CipherData><CipherReference/></CipherData></EncryptedData></encryption>".utf8),
            encryption(encrypted("%zz"), encrypted(""), encrypted("../..")),
        ] {
            #expect(try await outcome(bytes) == opened, "\(bytes as NSData)")
        }
        #expect(try await outcome(nil) == opened)
    }
}
