import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The protected prefixes ("Mrs", "Dr", …) for both splitters. Port of `SplitPrefixesTest.kt`'s cases
/// that survive "Differs from Android" 10 (the lists are read in place: nothing is copied out, so
/// the copy-once, failed-copy and empty-copy cases have no subject), plus the iOS rules: an empty
/// file is no list, a list is parsed once, an unreadable one is `.none`, and the 12 shipped lists.
@Suite
struct SplitPrefixesTests {
    /// Android's shipped lists: `app/src/main/assets/bergamot/ssplit`, read where they are.
    static let shipped = repoRoot.appendingPathComponent("app/src/main/assets/bergamot/ssplit", isDirectory: true)

    static func write(_ text: String, _ code: String, in dir: URL) throws -> URL {
        let file = dir.appendingPathComponent("nonbreaking_prefix.\(code)")
        try Data(text.utf8).write(to: file)
        return file
    }

    // MARK: Ported from SplitPrefixesTest.kt

    @Test("the app's splitter gets the same list, parsed")
    func parsedList() throws {
        try withTempDir { dir in
            _ = try Self.write("Mr\nMrs\n", "en", in: dir)
            #expect(SplitPrefixes(directory: dir).forLanguage(.english).always == ["Mr", "Mrs"])
            #expect(SplitPrefixes(directory: dir).forLanguage(.japanese).always == [])
        }
    }

    @Test("a language without a list gets none")
    func noList() throws {
        try withTempDir { dir in
            _ = try Self.write("Mr\nMrs\n", "en", in: dir)
            #expect(SplitPrefixes(directory: dir).fileFor(.japanese) == nil)
        }
    }

    // MARK: iOS

    @Test("a list's file is the file in the folder, read in place")
    func fileInPlace() throws {
        try withTempDir { dir in
            let file = try Self.write("Mr\nMrs\n", "en", in: dir)
            let prefixes = SplitPrefixes(directory: dir)
            #expect(prefixes.fileFor(.english) == file)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["nonbreaking_prefix.en"])
        }
    }

    @Test("an empty list file, or a folder in its place, gives no file and no list")
    func emptyFile() throws {
        try withTempDir { dir in
            _ = try Self.write("", "en", in: dir)
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("nonbreaking_prefix.de"),
                                                    withIntermediateDirectories: false)
            let prefixes = SplitPrefixes(directory: dir)
            #expect(prefixes.fileFor(.english) == nil)
            #expect(prefixes.fileFor(.german) == nil)
            #expect(prefixes.forLanguage(.english).always == [])
            #expect(prefixes.forLanguage(.german).always == [])
        }
    }

    @Test("a list is parsed once per language and kept")
    func memoised() throws {
        try withTempDir { dir in
            let file = try Self.write("Mr\nMrs\n", "en", in: dir)
            let prefixes = SplitPrefixes(directory: dir)
            #expect(prefixes.forLanguage(.english).always == ["Mr", "Mrs"])
            try Data("Dr\n".utf8).write(to: file)
            #expect(prefixes.forLanguage(.english).always == ["Mr", "Mrs"])
        }
    }

    @Test("a list that cannot be read gives none and is not retried")
    func unreadable() throws {
        try withTempDir { dir in
            let file = try Self.write("Mr\nMrs\n", "en", in: dir)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
            let prefixes = SplitPrefixes(directory: dir)
            #expect(prefixes.forLanguage(.english).always == [])
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            #expect(prefixes.forLanguage(.english).always == [])
        }
    }

    @Test("the 12 shipped lists parse; English holds Mr; none for the other six languages")
    func shippedLists() {
        let prefixes = SplitPrefixes(directory: Self.shipped)
        let withList: [Language] = [.czech, .german, .english, .spanish, .french, .italian, .dutch, .polish,
                                    .portuguese, .russian, .swedish, .chinese]
        for language in withList {
            #expect(prefixes.fileFor(language) != nil, "\(language.code)")
            let list = prefixes.forLanguage(language)
            #expect(list.always.count + list.beforeNumber.count >= 1, "\(language.code)")
        }
        #expect(prefixes.forLanguage(.english).always.contains("Mr"))
        #expect(prefixes.fileFor(.russian)?.lastPathComponent == "nonbreaking_prefix.ru")
        for language in Language.allCases where !withList.contains(language) {
            #expect(prefixes.fileFor(language) == nil, "\(language.code)")
            #expect(prefixes.forLanguage(language).always.isEmpty, "\(language.code)")
        }
    }
}
