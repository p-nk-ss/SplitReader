import Foundation
import Testing
@testable import MirrolitCore

/// The parser golden: every fixture book in `e2e/books/` whose extension a registered Swift parser
/// claims, parsed and compared with `golden/<file>.json` — what the Android parsers produce. Reading
/// positions and bookmarks are chapter/paragraph coordinates, so the output must be equal exactly
/// (scalar by scalar). Differences are fixed in the Swift parser, never in the golden.
@Suite struct ParserGoldenTests {

    /// The parsers of this phase so far (Task 5 adds Fb2Parser, Task 6 MobiParser).
    static let registry: [any BookParser] = [EpubParser()]

    static let fixtureDir = repoRoot.appendingPathComponent("e2e/books", isDirectory: true)
    static let goldenDir = repoRoot.appendingPathComponent("golden", isDirectory: true)

    /// File names of the fixtures a registered parser claims by extension.
    static let fixtures: [String] = GoldenExporter.booksIn(fixtureDir)
        .filter { url in registry.contains { $0.supportedExtensions.contains(url.pathExtension.asciiLowercased()) } }
        .map(\.lastPathComponent)

    private static func golden(_ name: String) throws -> GoldenBook {
        let data = try Data(contentsOf: goldenDir.appendingPathComponent("\(name).json"))
        return try JSONDecoder().decode(GoldenBook.self, from: data)
    }

    @Test("the registry claims fixtures")
    func fixturesFound() {
        #expect(Self.fixtures.contains("en-novel.epub"), "no fixture books found in \(Self.fixtureDir.path)")
    }

    @Test("golden matches the Swift parsers", arguments: fixtures)
    func goldenMatches(_ name: String) async throws {
        let expected = try Self.golden(name)
        let actual = try await withTempDir { workDir in
            try await GoldenExporter.export(Self.fixtureDir.appendingPathComponent(name), parsers: Self.registry, workDir: workDir)
        }
        let differences = GoldenExporter.differences(expected, actual)
        #expect(differences.isEmpty, "\(differences.joined(separator: "\n"))")
    }

    /// The comparison itself: a one-character change in one paragraph of a copy of a golden is found
    /// and named by file, chapter and paragraph. (`golden/` is only read.)
    @Test("differences name the file, chapter and paragraph of a changed paragraph")
    func differencesNameTheParagraph() throws {
        let expected = try Self.golden("en-novel.epub")
        var changed = expected
        var chapter = try #require(changed.chapters?[1])
        var scalars = Array(chapter.paragraphs[2].unicodeScalars)
        scalars[0] = scalars[0] == "X" ? "Y" : "X"
        chapter.paragraphs[2] = String(String.UnicodeScalarView(scalars))
        changed.chapters![1] = chapter

        #expect(GoldenExporter.differences(expected, expected).isEmpty)
        let differences = GoldenExporter.differences(expected, changed)
        #expect(differences.count == 1)
        #expect(differences.first?.hasPrefix("en-novel.epub: chapter 1 paragraph 2: expected ") == true, "\(differences)")
    }

    @Test("differences are scalar-exact: NFC and NFD of one text differ")
    func differencesAreScalarExact() throws {
        var a = try Self.golden("en-novel.epub")
        a.title = "caf\u{E9}"
        var b = a
        b.title = "cafe\u{301}"
        #expect(a.title == b.title) // String == hides it
        #expect(GoldenExporter.differences(a, b).count == 1)
    }
}
