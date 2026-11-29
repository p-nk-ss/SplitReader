import Foundation
import Testing
@testable import MirrolitCore

/// The parser golden: every fixture book in `e2e/books/` whose extension a registered Swift parser
/// claims, parsed and compared with `golden/<file>.json` — what the Android parsers produce. Reading
/// positions and bookmarks are chapter/paragraph coordinates, so the output must be equal exactly
/// (scalar by scalar). Differences are fixed in the Swift parser, never in the golden.
@Suite struct ParserGoldenTests {

    /// The parsers of this phase.
    static let registry: [any BookParser] = [EpubParser(), Fb2Parser(), MobiParser()]

    static let fixtureDir = repoRoot.appendingPathComponent("e2e/books", isDirectory: true)
    static let goldenDir = repoRoot.appendingPathComponent("golden", isDirectory: true)

    /// File names of the fixtures a registered parser claims: by extension, or -- as `kf8.azw3`, whose
    /// extension no parser lists -- by the magic bytes `GoldenExporter.export` routes it with.
    static let fixtures: [String] = GoldenExporter.booksIn(fixtureDir)
        .filter { url in
            registry.contains { $0.supportedExtensions.contains(url.pathExtension.asciiLowercased()) } ||
                selectParser(registry, fileName: url.lastPathComponent, mimeType: "", header: GoldenExporter.header(url)) != nil
        }
        .map(\.lastPathComponent)

    private static func golden(_ name: String) throws -> GoldenBook {
        let data = try Data(contentsOf: goldenDir.appendingPathComponent("\(name).json"))
        return try JSONDecoder().decode(GoldenBook.self, from: data)
    }

    /// How many fixtures each registered format has in `e2e/books` -- the task that registers a
    /// parser adds its line (Task 5: fb2, Task 6: mobi / azw3), so a fixture that a wrong filter
    /// drops cannot disappear from the golden check silently.
    static let expectedFixtureCounts: [String: Int] = ["epub": 29, "fb2": 4, "mobi": 9, "azw3": 1]

    @Test("the registry claims the expected number of fixtures per format")
    func fixturesFound() {
        #expect(Self.fixtures.contains("en-novel.epub"), "no fixture books found in \(Self.fixtureDir.path)")
        var counts: [String: Int] = [:]
        for name in Self.fixtures { counts[(name as NSString).pathExtension.asciiLowercased(), default: 0] += 1 }
        #expect(counts == Self.expectedFixtureCounts, "fixtures compared: \(Self.fixtures)")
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

    @Test("differences report a changed cover hash and a changed image hash")
    func differencesReportHashes() throws {
        let expected = try Self.golden("image-chapter.epub")
        var changed = expected
        changed.coverSha256 = "00"
        changed.chapters![0].images[0].sha256 = "11"
        let differences = GoldenExporter.differences(expected, changed)
        #expect(differences.count == 2, "\(differences)")
        #expect(differences.contains { $0.hasPrefix("image-chapter.epub: coverSha256: ") })
        #expect(differences.contains { $0.hasPrefix("image-chapter.epub: chapter 0 image 0 sha256: ") })
    }
}
