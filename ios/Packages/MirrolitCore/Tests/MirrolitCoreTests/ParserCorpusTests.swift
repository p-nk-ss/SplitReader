import Foundation
import Testing
@testable import MirrolitCore

/// The corpus check: every book of an arbitrary folder (e.g. `e2e/books/fetched`), parsed through
/// `ParseBookUseCase` and compared with what the Android corpus export wrote for it
/// (`ParserGoldenTest.corpus*`, see `golden/README.md`). Off unless both folders are given:
///
///     GOLDEN_EXTRA_GOLDEN=<Android export> GOLDEN_EXTRA_BOOKS=<books> swift test --package-path ios/Packages/MirrolitCore -c release --filter ParserCorpusTests
///
/// The size budgets are fractions of the memory limit (`effectiveMaxDecompressed`), so a book near a
/// budget compares only under the same limit as the Android run: `GOLDEN_EXTRA_MEMORY_LIMIT` (bytes),
/// by default 2 GiB — `Runtime.maxMemory()` of the Gradle test JVM (`maxHeapSize = "2g"`).
@Suite struct ParserCorpusTests {

    static let goldenDir = ProcessInfo.processInfo.environment["GOLDEN_EXTRA_GOLDEN"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    static let booksDir = ProcessInfo.processInfo.environment["GOLDEN_EXTRA_BOOKS"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    static let memoryLimit: Int64 = ProcessInfo.processInfo.environment["GOLDEN_EXTRA_MEMORY_LIMIT"].flatMap { Int64($0) } ?? 2 * 1024 * 1024 * 1024

    @Test("corpus: every book parses as the Android export", .enabled(if: goldenDir != nil && booksDir != nil, "GOLDEN_EXTRA_GOLDEN and GOLDEN_EXTRA_BOOKS are not both set"))
    func corpusMatches() async throws {
        let goldenDir = try #require(Self.goldenDir), booksDir = try #require(Self.booksDir)
        let books = GoldenExporter.booksIn(booksDir)
        #expect(!books.isEmpty, "no books found in \(booksDir.path)")

        var differing: [String] = []
        var details: [String] = []
        var lines: [String] = []
        for book in books {
            let name = book.lastPathComponent
            let jsonFile = goldenDir.appendingPathComponent("\(name).json")
            guard let data = try? Data(contentsOf: jsonFile) else {
                differing.append(name)
                details.append("\(name): no Android export at \(jsonFile.path)")
                continue
            }
            let expected = try JSONDecoder().decode(GoldenBook.self, from: data)
            let start = ContinuousClock.now
            let (actual, message) = try await withTempDir { workDir in
                try await GoldenExporter.exportWithMessage(book, workDir: workDir, memoryLimit: Self.memoryLimit)
            }
            let elapsed = ContinuousClock.now - start
            let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
            let differences = GoldenExporter.differences(expected, actual)
            if !differences.isEmpty {
                differing.append(name)
                details += differences
            }
            let outcome = differences.isEmpty ? (expected.fails ? "fails on both" : "same") : "DIFFERS"
            lines.append("corpus: \(name): \(outcome) in \(ms) ms" + (message.map { " (\"\($0)\")" } ?? ""))
        }
        print(lines.joined(separator: "\n"))
        print("corpus: memory limit \(Self.memoryLimit) bytes")
        print("corpus: \(books.count) compared, \(differing.count) differ: \(differing)")
        #expect(differing.isEmpty, "\(details.joined(separator: "\n"))")
    }
}
