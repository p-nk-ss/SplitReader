import Foundation
import MirrolitCore
import Testing
@testable import Mirrolit

/// Loading a book for the list: picture sizes, dropped pictures, the hyphenation language.
struct ReaderContentTests {
    @Test("the hyphenation language of en-novel is en, of ru-book ru, of pictures-only nil",
          arguments: [("en-novel.epub", "en"), ("ru-book.epub", "ru"), ("pictures-only.epub", nil)] as [(String, String?)])
    func hyphenationLanguage(name: String, expected: String?) async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let content = await ReaderContent.make(book: try await files.parse(name), showIllustrations: true, sizes: PictureSizes())
        #expect(content.hyphenationLanguage == expected)
    }

    @Test("a book with an unreadable picture has no row for it and the same paragraph positions")
    func unreadablePictureDropped() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let good = files.picture("good.png", width: 40, height: 30)
        let missing = files.root.appendingPathComponent("missing.png").path
        let svg = try files.file("vector.svg", Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>"#.utf8))
        let book = makeBook([
            ("One", prose(3), [
                ChapterImage(anchorParagraph: 0, path: missing),
                ChapterImage(anchorParagraph: 1, path: good),
                ChapterImage(anchorParagraph: 3, path: svg),
            ]),
            ("Two", prose(2, chapter: 1), []),
        ])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let expected = makeBook([("One", prose(3), [ChapterImage(anchorParagraph: 1, path: good)]), ("Two", prose(2, chapter: 1), [])])
        #expect(content.book == expected)
        #expect(content.index.rows == BookItemIndex(book: expected, showIllustrations: true).rows)
        #expect(content.index.rows.filter { if case .image = $0 { true } else { false } }.count == 1)
        #expect(content.pictureSizes == [good: PixelSize(width: 40, height: 30)])
        for (c, chapter) in book.chapters.enumerated() {
            #expect(content.book.chapters[c].paragraphs == chapter.paragraphs)
        }
    }

    @Test("every picture's size is read off the main actor, concurrently")
    func sizesReadConcurrently() async {
        let probe = ReadProbe()
        let book = makeBook([("One", prose(2), (0..<4).map { ChapterImage(anchorParagraph: 0, path: "/p\($0).png") })])
        let content = await ReaderContent.make(
            book: book, showIllustrations: true, sizes: PictureSizes { probe.read($0) })
        #expect(probe.calls == 4)
        #expect(probe.onMain == 0)
        #expect(probe.maxInFlight >= 2)
        #expect(content.pictureSizes.count == 4)
    }

    @Test("with(showIllustrations:) keeps the book and its sizes and changes the rows")
    func withShowIllustrations() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let good = files.picture("good.png", width: 40, height: 30)
        let book = makeBook([("One", prose(2), [ChapterImage(anchorParagraph: 1, path: good)])])
        let shown = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let hidden = shown.with(showIllustrations: false)
        #expect(hidden.index.rows == BookItemIndex(book: book, showIllustrations: false).rows)
        #expect(hidden.index.rows != shown.index.rows)
        #expect(hidden.book == shown.book)
        #expect(hidden.pictureSizes == shown.pictureSizes)
        #expect(hidden.hyphenationLanguage == shown.hyphenationLanguage)
        #expect(hidden.with(showIllustrations: true).index.rows == shown.index.rows)
    }
}

/// A size reader that records its calls: on which thread, how many at once. Each call waits (at
/// most 5 s) for a second one to be in flight, so a serial caller shows as one at a time.
final class ReadProbe: @unchecked Sendable {
    private let condition = NSCondition()
    private var inFlight = 0
    private(set) var calls = 0
    private(set) var onMain = 0
    private(set) var maxInFlight = 0

    func read(_ path: String) -> PixelSize? {
        condition.lock()
        calls += 1
        if Thread.isMainThread { onMain += 1 }
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        condition.broadcast()
        let deadline = Date().addingTimeInterval(5)
        while maxInFlight < 2, condition.wait(until: deadline) {}
        inFlight -= 1
        condition.unlock()
        return PixelSize(width: 10, height: 10)
    }
}
