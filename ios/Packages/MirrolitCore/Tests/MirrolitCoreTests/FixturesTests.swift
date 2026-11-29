import Foundation
import Testing

/// The test support every parser test relies on: the temp folder exists for the whole closure and
/// is gone afterwards, whether the closure returns or throws, sync or async.
@Suite struct FixturesTests {
    private struct Boom: Error {}
    private let fm = FileManager.default

    @Test func withTempDirKeepsTheFolderForTheClosureAndRemovesItAfter() throws {
        let url = try withTempDir { tmp in
            #expect(fm.fileExists(atPath: tmp.path))
            return tmp
        }
        #expect(!fm.fileExists(atPath: url.path))
    }

    @Test func withTempDirRemovesTheFolderWhenTheClosureThrows() {
        var seen: URL?
        #expect(throws: Boom.self) {
            try withTempDir { tmp in
                seen = tmp
                throw Boom()
            }
        }
        #expect(seen.map { !fm.fileExists(atPath: $0.path) } == true)
    }

    @Test func asyncWithTempDirKeepsTheFolderAcrossASuspensionAndRemovesItAfter() async throws {
        let url = try await withTempDir { tmp in
            await Task.yield()
            #expect(fm.fileExists(atPath: tmp.path))
            return tmp
        }
        #expect(!fm.fileExists(atPath: url.path))
    }

    @Test func asyncWithTempDirRemovesTheFolderWhenTheClosureThrows() async {
        let box = URLBox()
        await #expect(throws: Boom.self) {
            try await withTempDir { tmp in
                await Task.yield()
                box.url = tmp
                throw Boom()
            }
        }
        #expect(box.url.map { !fm.fileExists(atPath: $0.path) } == true)
    }

    @Test func fixturePointsIntoE2EBooks() {
        #expect(fixture("x.epub").path.hasSuffix("/e2e/books/x.epub"))
        #expect(fm.fileExists(atPath: repoRoot.appendingPathComponent("e2e/books").path))
    }
}

private final class URLBox: @unchecked Sendable { var url: URL? }
