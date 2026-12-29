import Foundation
import Testing
@testable import MirrolitCore

/// The parser golden: every fixture book in `e2e/books/` (`.epub`, `.fb2`, `.mobi`, `.azw3`; not
/// recursive), parsed through `ParseBookUseCase` with the standard parsers and compared with
/// `golden/<file>.json` — what the Android parsers produce. Reading positions and bookmarks are
/// chapter/paragraph coordinates, so the output must be equal exactly (scalar by scalar).
/// Differences are fixed in the Swift parser, never in the golden.
@Suite struct ParserGoldenTests {

    static let fixtureDir = repoRoot.appendingPathComponent("e2e/books", isDirectory: true)
    static let goldenDir = repoRoot.appendingPathComponent("golden", isDirectory: true)

    /// File names of every fixture book: each one is compared with its golden.
    static let fixtures: [String] = GoldenExporter.booksIn(fixtureDir).map(\.lastPathComponent)

    /// File names of the goldens (`<fixture>.json` -> `<fixture>`).
    static let goldenNames: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: goldenDir.path)) ?? [])
        .filter { $0.hasSuffix(".json") }
        .map { String($0.dropLast(".json".count)) }
        .sorted { Array($0.unicodeScalars).lexicographicallyPrecedes(Array($1.unicodeScalars)) }

    private static func golden(_ name: String) throws -> GoldenBook {
        let data = try Data(contentsOf: goldenDir.appendingPathComponent("\(name).json"))
        return try JSONDecoder().decode(GoldenBook.self, from: data)
    }

    /// How many fixtures each format has in `e2e/books`, so a fixture that a wrong filter drops cannot
    /// disappear from the golden check silently. 62 in all.
    static let expectedFixtureCounts: [String: Int] = ["epub": 42, "fb2": 9, "mobi": 10, "azw3": 1]

    /// The fixtures Android cannot open either (`"fails": true`); each is compared like any other.
    static let expectedFailing: [String] = [
        "corrupt.epub", "corrupt.fb2", "corrupt.mobi", "drm.mobi", "huffcdic.mobi", "kf8.azw3", "no-chapters.fb2", "protected.epub", "short-header.epub",
    ]

    @Test("every fixture is compared: 62 books, the expected number per format")
    func fixturesFound() {
        #expect(Self.fixtures.count >= 62, "only \(Self.fixtures.count) fixtures found in \(Self.fixtureDir.path)")
        var counts: [ExactKey: Int] = [:]
        for name in Self.fixtures { counts[ExactKey((name as NSString).pathExtension.asciiLowercased()), default: 0] += 1 }
        let expected = Dictionary(uniqueKeysWithValues: Self.expectedFixtureCounts.map { (ExactKey($0.key), $0.value) })
        #expect(counts == expected, "fixtures compared: \(Self.fixtures)")
    }

    @Test("every fixture has a golden and every golden has a fixture")
    func goldenAndFixturesMatch() {
        let fixtures = Set(Self.fixtures.map(ExactKey.init)), goldens = Set(Self.goldenNames.map(ExactKey.init))
        let noGolden = Self.fixtures.filter { !goldens.contains(ExactKey($0)) }
        let noFixture = Self.goldenNames.filter { !fixtures.contains(ExactKey($0)) }
        #expect(noGolden.isEmpty, "no golden for: \(noGolden)")
        #expect(noFixture.isEmpty, "golden files without a fixture in e2e/books: \(noFixture)")
    }

    @Test("the goldens that record a failure are the expected nine")
    func failingGoldens() throws {
        let failing = try Self.goldenNames.filter { try Self.golden($0).fails }
        #expect(scalarsEqual(failing, Self.expectedFailing), "\(failing)")
    }

    /// Why each of them fails: a fixture that starts failing for another reason (the harness, a new
    /// parser bug) still matches `fails: true`, so the message the user sees is pinned here.
    static let expectedFailureMessages: [(name: String, message: String)] = [
        ("corrupt.epub", "Invalid EPUB: missing META-INF/container.xml"),
        ("corrupt.fb2", "Dangling <"),
        ("corrupt.mobi", "Index 78 out of bounds for length 78"),
        ("drm.mobi", "This MOBI is DRM-protected and can't be opened."),
        ("huffcdic.mobi", "This MOBI uses HUFF/CDIC compression, which isn't supported yet."),
        ("kf8.azw3", "This looks like an AZW3/KF8 file, which isn't supported yet."),
        ("no-chapters.fb2", "No chapters found in fb2 file"),
        ("protected.epub", "This EPUB is DRM-protected and can't be opened."),
        ("short-header.epub", "Invalid EPUB: missing META-INF/container.xml"),
    ]

    @Test("each failing fixture fails with its own message", arguments: expectedFailureMessages.map(\.name))
    func failureMessage(_ name: String) async throws {
        let expected = try #require(Self.expectedFailureMessages.first { scalarsEqual($0.name, name) }?.message)
        let (golden, message) = try await withTempDir { workDir in
            try await GoldenExporter.exportWithMessage(Self.fixtureDir.appendingPathComponent(name), workDir: workDir)
        }
        #expect(golden.fails)
        #expect(message.map { scalarsEqual($0, expected) } == true, "\(name): \(message ?? "nil")")
    }

    @Test("the message table covers exactly the failing goldens")
    func failureMessagesCoverFailing() {
        #expect(scalarsEqual(Self.expectedFailureMessages.map(\.name), Self.expectedFailing))
    }

    @Test("the golden parses under the Android test JVM's heap, whatever this machine's memory")
    func goldenMemoryLimit() {
        #expect(GoldenExporter.androidTestHeap == 2_147_483_648) // Runtime.maxMemory() with -Xmx2g
    }

    @Test("golden matches the Swift parsers", arguments: fixtures)
    func goldenMatches(_ name: String) async throws {
        let expected = try Self.golden(name)
        let actual = try await withTempDir { workDir in
            try await GoldenExporter.export(Self.fixtureDir.appendingPathComponent(name), workDir: workDir)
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
