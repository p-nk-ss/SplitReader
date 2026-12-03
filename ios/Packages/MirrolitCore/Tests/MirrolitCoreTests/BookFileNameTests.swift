import Foundation
import Testing
@testable import MirrolitCore

@Suite struct BookFileNameTests {
    /// The standard parsers' extensions, in registry order.
    private let supported = ["epub", "fb2", "fb2.xml", "mobi", "prc", "azw"]

    @Test("an upper-case extension is stored lower-case")
    func upperCase() {
        #expect(storedExtension(forDisplayName: "Book.EPUB", supported: supported) == "epub")
    }

    @Test("the longest matching extension wins")
    func longest() {
        #expect(storedExtension(forDisplayName: "a.fb2.xml", supported: supported) == "fb2.xml")
        #expect(storedExtension(forDisplayName: "a.fb2.xml", supported: ["xml", "fb2.xml"]) == "fb2.xml")
        #expect(storedExtension(forDisplayName: "a.fb2.xml", supported: ["fb2.xml", "xml"]) == "fb2.xml")
    }

    @Test("a name with no supported extension is stored as bin")
    func noExtension() {
        #expect(storedExtension(forDisplayName: "noext", supported: supported) == "bin")
        #expect(storedExtension(forDisplayName: "notes.txt", supported: supported) == "bin")
        #expect(storedExtension(forDisplayName: "epub", supported: supported) == "bin", "an extension needs its dot")
    }

    @Test("nothing but the extension is taken from a long name with a slash and an emoji")
    func awkwardName() {
        let name = String(repeating: "a/b📚", count: 75) + ".mobi"
        #expect(name.count > 300)
        #expect(storedExtension(forDisplayName: name, supported: supported) == "mobi")
    }
}
