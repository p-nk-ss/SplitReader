import Foundation
import Testing
@testable import MirrolitCore

/// A port of `Fb2ParserOrphanCleanupTest.kt`. A parse that writes a cover file and then fails later
/// (here: an FB2 whose <body> has no sections, so "No chapters found" is thrown right after the cover
/// was already decoded and saved) must not leave that file behind in filesDir/covers -- nothing else
/// ever deletes it (the book never reaches the library), so every failed re-attempt on the same file
/// would add one more orphan.
@Suite struct Fb2ParserOrphanCleanupTests {

    private func chapterlessFb2WithCover(_ dir: URL) throws -> URL {
        let f = dir.appendingPathComponent("b\(DispatchTime.now().uptimeNanoseconds).fb2")
        try Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <FictionBook>
              <description>
                <title-info>
                  <book-title>T</book-title>
                  <coverpage><image l:href="#cover.jpg"/></coverpage>
                </title-info>
              </description>
              <body></body>
              <binary id="cover.jpg" content-type="image/jpeg">Y292ZXI=</binary>
            </FictionBook>
            """.utf8).write(to: f)
        return f
    }

    @Test("a cover written before a later failure is deleted, not left orphaned")
    func coverWrittenBeforeLaterFailureIsDeleted() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            let coversDir = env.filesDir.appendingPathComponent("covers", isDirectory: true)

            // expected -- the FB2 has no sections at all
            await #expect(throws: IllegalStateException(message: "No chapters found in fb2 file")) {
                try await Fb2Parser().parse(EpubFixtures.source(try chapterlessFb2WithCover(dir)), in: env)
            }

            let left = (try? FileManager.default.contentsOfDirectory(atPath: coversDir.path)) ?? []
            #expect(left == [], "cover file from the failed parse must not survive it")
        }
    }
}
