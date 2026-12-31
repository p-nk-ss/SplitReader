import Foundation
import MirrolitCore
import Testing
import UniformTypeIdentifiers
@testable import Mirrolit

/// The file picker's types against real files: Files offers a file when its content type conforms to
/// one of them, so each test writes a file and asks the system for its type. (What an app that claims
/// the same extension does cannot be tested here: it takes a second installed app.)
@MainActor
struct BookFileTypesTests {
    /// What the app passes to the picker: the parsers' extensions and `.fb2.zip`.
    private static func appTypes() throws -> [UTType] {
        let h = try LibraryHarness(parsers: ParseBookUseCase.standardParsers(crashReporter: .none))
        defer { h.close() }
        return h.viewModel.pickerTypes()
    }

    /// Whether the picker offers a file called `name` for `types`.
    private static func offers(_ name: String, _ types: [UTType]) throws -> Bool {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name)
        try Data("x".utf8).write(to: file)
        let type = try #require(try file.resourceValues(forKeys: [.contentTypeKey]).contentType)
        return types.contains { type.conforms(to: $0) }
    }

    @Test("every book file is offered", arguments: [
        "a.epub", "a.fb2", "a.fb2.xml", "a.mobi", "a.prc", "a.azw", "a.fb2.zip",
        "A.EPUB", "A.FB2", "A.FB2.XML", "A.MOBI", "A.PRC", "A.AZW", "A.FB2.ZIP", "Война и мир.Epub",
    ])
    func booksAreOffered(_ name: String) throws {
        #expect(try Self.offers(name, Self.appTypes()))
    }

    @Test("a file that is no book is dimmed", arguments: [
        "a.pdf", "a.jpg", "a.txt", "a.mp3", "a.mp4", "a.docx", "a.html", "A.PDF", "a.unknownext",
    ])
    func othersAreDimmed(_ name: String) throws {
        #expect(try !Self.offers(name, Self.appTypes()))
    }

    /// As when no installed app declares it: the system makes a type up from the name.
    @Test("an extension nobody has declared is offered all the same", arguments: ["a.mirrolitbook", "A.MIRROLITBOOK"])
    func undeclaredExtension(_ name: String) throws {
        let types = BookFileTypes.types(for: ["mirrolitbook"])
        try #require(!types.contains { $0.isDeclared }, "precondition: nobody declares it")
        #expect(try Self.offers(name, types))
        #expect(try !Self.offers("a.mirrolitother", types))
    }

    /// As when two apps claim one extension: the system itself knows two types for `xml`.
    @Test("every type known for an extension is asked for, not only the preferred one")
    func everyKnownType() throws {
        let known = UTType.types(tag: "xml", tagClass: .filenameExtension, conformingTo: .data)
        try #require(known.count > 1, "precondition: two types for one extension")
        #expect(Set(known).isSubset(of: BookFileTypes.types(for: ["xml"])))
    }

    /// Another app may declare its book type without saying that it is data; `rtfd` is such a type.
    @Test("a type that is not declared as data is asked for too")
    func typeThatIsNotData() throws {
        try #require(!UTType.rtfd.conforms(to: .data), "precondition")
        #expect(BookFileTypes.types(for: ["rtfd"]).contains(.rtfd))
    }
}
