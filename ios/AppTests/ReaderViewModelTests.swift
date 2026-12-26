import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// `ReaderViewModel` over the fakes: a port of the reading-only cases of `ReaderViewModelTest.kt`
/// (open, restore, save, finished, chapter jump, illustrations, appearance) and
/// `ReaderChapterJumpTest.kt`.
@MainActor
struct ReaderViewModelTests {
    private let uri = ReaderHarness.uri

    private func opened(_ book: Book, saved: ReadingPosition? = nil, files: ReaderTestFiles) async throws -> ReaderHarness {
        let h = try ReaderHarness(files: files, book: book)
        if let saved { h.preferences.saveReadingPosition(uri, saved) }
        await h.viewModel.load()
        return h
    }

    /// Three chapters of ten paragraphs, a picture in chapter 2 before paragraph 1.
    private func illustratedBook(_ files: ReaderTestFiles) -> Book {
        let path = files.picture("p.png", width: 40, height: 30)
        return makeBook((0..<3).map { c in
            (title: "C\(c)", paragraphs: (0..<10).map { "c\(c)p\($0)" },
             images: c == 2 ? [ChapterImage(anchorParagraph: 1, path: path)] : [])
        })
    }

    private func hasPictureRow(_ content: ReaderContent?) -> Bool {
        content?.index.rows.contains { if case .image = $0 { true } else { false } } ?? false
    }

    // ── Open and restore ────────────────────────────────────────────────────

    @Test("a book opens at the saved place")
    func opensAtSavedPlace() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(), saved: ReadingPosition(chapter: 1, paragraph: 4, offset: 12), files: files)

        #expect(h.content != nil)
        #expect(h.viewModel.position == ReadingPosition(chapter: 1, paragraph: 4, offset: 12))
        #expect(h.viewModel.pendingJump == ReaderJump(position: ReadingPosition(chapter: 1, paragraph: 4, offset: 12)))
        #expect(!h.viewModel.startsAtTop)
    }

    @Test("a book never read starts at the top with no jump")
    func neverReadStartsAtTop() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(), files: files)

        #expect(h.viewModel.pendingJump == nil)
        #expect(h.viewModel.startsAtTop)
        #expect(h.viewModel.position == .START)
    }

    @Test("a saved place past the book's end is clamped")
    func pastEndIsClamped() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(), saved: ReadingPosition(chapter: 99, paragraph: 9999, offset: 50), files: files)

        #expect(h.viewModel.position == ReadingPosition(chapter: 2, paragraph: 9, offset: 0))
        #expect(h.viewModel.pendingJump == ReaderJump(position: ReadingPosition(chapter: 2, paragraph: 9, offset: 0)))
    }

    @Test("an empty first chapter saved at (1,0,0) is the start: no jump")
    func emptyFirstChapterIsStart() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let book = makeBook([(title: "", paragraphs: [], images: []), (title: "One", paragraphs: ["c1p0", "c1p1"], images: [])])
        let h = try await opened(book, saved: ReadingPosition(chapter: 1, paragraph: 0, offset: 0), files: files)

        #expect(h.viewModel.pendingJump == nil)
        #expect(h.viewModel.startsAtTop)
    }

    // ── Saving ──────────────────────────────────────────────────────────────

    @Test("a position change saves the position, the progress and the excerpt")
    func positionChangeSaves() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(chapters: 1), files: files)

        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 0, paragraph: 5, offset: 7))

        #expect(h.viewModel.position == ReadingPosition(chapter: 0, paragraph: 5, offset: 7))
        #expect(h.preferences.getReadingPosition(uri) == ReadingPosition(chapter: 0, paragraph: 5, offset: 7))
        #expect(h.preferences.getProgress(uri) == 0.5)
        #expect(h.preferences.getExcerpt(uri) == "c0p5")
    }

    @Test("no excerpt at the start")
    func noExcerptAtStart() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let book = makeBook([(title: "", paragraphs: [], images: []), (title: "One", paragraphs: ["c1p0", "c1p1"], images: [])])
        let h = try await opened(book, files: files)

        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 1, paragraph: 0, offset: 0))
        #expect(h.preferences.getExcerpt(uri) == nil)
        #expect(h.preferences.getReadingPosition(uri) == ReadingPosition(chapter: 1, paragraph: 0, offset: 0))

        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 1, paragraph: 1, offset: 0))
        #expect(h.preferences.getExcerpt(uri) == "c1p1")
    }

    @Test("progress is by paragraph ((0,5,0) of 10 → 0.5)")
    func progressByParagraph() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(chapters: 1), files: files)

        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 0, paragraph: 5, offset: 0))

        #expect(h.viewModel.progress == 0.5)
        #expect(h.viewModel.currentChapterIndex == 0)
    }

    // ── End of book ─────────────────────────────────────────────────────────

    @Test("reaching the end marks the book finished once and shows 100 %")
    func endMarksFinishedOnce() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(chapters: 1), files: files)
        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 0, paragraph: 8, offset: 0))

        h.viewModel.bookEndChanged(true)
        h.viewModel.bookEndChanged(true)

        #expect(h.preferences.isFinished(uri))
        #expect(h.preferences.markFinishedCalls == 1)
        #expect(h.viewModel.bookEndVisible)
        #expect(h.viewModel.progress == 1)
        #expect(percentText(h.viewModel.progress) == "100%")
    }

    @Test("leaving the end shows the paragraph percentage again and the book stays finished")
    func leavingEndKeepsFinished() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(chapters: 1), files: files)
        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 0, paragraph: 8, offset: 0))
        h.viewModel.bookEndChanged(true)

        h.viewModel.bookEndChanged(false)

        #expect(!h.viewModel.bookEndVisible)
        #expect(h.viewModel.progress == 0.8)
        #expect(h.preferences.isFinished(uri))
    }

    // ── Chapters ────────────────────────────────────────────────────────────

    @Test("a chapter jump targets the masthead and saves nothing by itself")
    func chapterJump() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(), files: files)

        h.viewModel.selectChapter(2)

        #expect(h.viewModel.position == ReadingPosition(chapter: 2, paragraph: 0, offset: 0))
        #expect(h.viewModel.pendingJump == ReaderJump(position: ReadingPosition(chapter: 2, paragraph: 0, offset: 0), atChapterStart: true))
        #expect(h.viewModel.currentChapterIndex == 2)
        #expect(h.preferences.getProgress(uri) == nil)
        #expect(h.preferences.getReadingPosition(uri) == .START)
    }

    @Test("a chapter out of range is ignored")
    func chapterOutOfRange() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(), saved: ReadingPosition(chapter: 1, paragraph: 2, offset: 0), files: files)
        h.viewModel.consumePendingJump()

        h.viewModel.selectChapter(3)
        h.viewModel.selectChapter(-1)

        #expect(h.viewModel.pendingJump == nil)
        #expect(h.viewModel.position == ReadingPosition(chapter: 1, paragraph: 2, offset: 0))
    }

    // ── Appearance ──────────────────────────────────────────────────────────

    @Test("hiding illustrations re-anchors at the same place with its offset")
    func hidingIllustrationsReanchors() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(illustratedBook(files), files: files)
        #expect(hasPictureRow(h.content))
        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 2, paragraph: 1, offset: 37))

        h.viewModel.updateAppearance(AppearanceControls.set(\.showIllustrations, false))

        #expect(!hasPictureRow(h.content))
        #expect(h.content?.showIllustrations == false)
        #expect(h.viewModel.pendingJump == ReaderJump(position: ReadingPosition(chapter: 2, paragraph: 1, offset: 37)))
        #expect(h.preferences.appearance.showIllustrations == false)
    }

    @Test("hide then show in one turn makes one content with pictures and a jump")
    func hideThenShow() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(illustratedBook(files), files: files)
        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 2, paragraph: 1, offset: 37))

        h.viewModel.updateAppearance(AppearanceControls.set(\.showIllustrations, false))
        h.viewModel.updateAppearance(AppearanceControls.set(\.showIllustrations, true))

        #expect(hasPictureRow(h.content))
        #expect(h.content?.showIllustrations == true)
        #expect(h.viewModel.pendingJump == ReaderJump(position: ReadingPosition(chapter: 2, paragraph: 1, offset: 37)))
        // No signal: the view model hears the appearance through an `Observations` sequence, which
        // coalesces values and reports nothing for a value that changes nothing it shows (seam: a count
        // of the appearance values the view model has handled).
        await settle(.milliseconds(100))
        #expect(hasPictureRow(h.content))
    }

    @Test("a text-size change makes no jump request")
    func textSizeMakesNoJump() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(illustratedBook(files), saved: ReadingPosition(chapter: 1, paragraph: 3, offset: 9), files: files)
        h.viewModel.consumePendingJump()

        h.viewModel.updateAppearance(AppearanceControls.set(\.textSize, 30))
        // No signal: the view model hears the appearance through an `Observations` sequence, which
        // coalesces values and reports nothing for a value that changes nothing it shows (seam: a count
        // of the appearance values the view model has handled).
        await settle(.milliseconds(100))

        #expect(h.viewModel.appearance.textSize == 30)
        #expect(h.preferences.appearance.textSize == 30)
        #expect(h.viewModel.pendingJump == nil)
    }

    @Test("a change made through another holder of the preferences reaches the reader")
    func otherHolderReachesReader() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(illustratedBook(files), files: files)
        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 2, paragraph: 1, offset: 5))

        h.preferences.updateAppearance { var a = $0; a.textSize = 26; a.showIllustrations = false; return a }

        await eventually { h.viewModel.appearance.textSize == 26 }
        await eventually { !hasPictureRow(h.content) }
        #expect(h.viewModel.pendingJump == ReaderJump(position: ReadingPosition(chapter: 2, paragraph: 1, offset: 5)))
    }

    // ── Failures ────────────────────────────────────────────────────────────

    @Test("a missing file fails with the access message")
    func missingFile() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try ReaderHarness(files: files, results: [.success(plainBook())], fileExists: false)

        await h.viewModel.load()

        #expect(h.failure == "Can't access this file — reopen it via \"Open book\".")
        #expect(h.parser.calls == 0)
    }

    @Test("a parse error shows its message and a retry that succeeds shows the book")
    func parseErrorThenRetry() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try ReaderHarness(files: files, results: [.failure(FakeFailure("Book is too large to open safely.")), .success(plainBook())])

        await h.viewModel.load()
        #expect(h.failure == "Book is too large to open safely.")

        await h.viewModel.load()
        #expect(h.content != nil)
        #expect(h.failure == nil)
        #expect(h.parser.calls == 2)
    }

    @Test("load twice parses once")
    func loadTwiceParsesOnce() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try ReaderHarness(files: files, book: plainBook())

        await h.viewModel.load()
        await h.viewModel.load()

        #expect(h.parser.calls == 1)
        #expect(h.content != nil)
    }

    @Test("a cancelled parse changes nothing, and a later open loads the book")
    func cancelledParse() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let gate = Gate()
        let h = try ReaderHarness(files: files, results: [.success(plainBook())], parseGate: gate)
        // A saved place: a load wrongly applied after the cancel would set a jump to it.
        let saved = ReadingPosition(chapter: 1, paragraph: 4, offset: 12)
        h.preferences.saveReadingPosition(uri, saved)

        let first = Task { await h.viewModel.load() }
        await eventually { gate.reached }
        first.cancel()
        gate.open()
        await first.value

        guard case .loading = h.viewModel.state else {
            Issue.record("the state changed: \(h.viewModel.state)")
            return
        }
        #expect(h.viewModel.pendingJump == nil)
        #expect(!h.viewModel.startsAtTop)

        await h.viewModel.load()
        #expect(h.content != nil)
        #expect(h.parser.calls == 2)
        #expect(h.viewModel.pendingJump == ReaderJump(position: saved))
    }

    // ── Leaving ─────────────────────────────────────────────────────────────

    @Test("before the screen leaves, a position report does not call onLeft")
    func noLeftBeforeLeaving() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(), files: files)
        var calls = 0
        h.viewModel.onLeft = { calls += 1 }

        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 1, paragraph: 2, offset: 0))
        h.viewModel.bookEndChanged(true)

        #expect(calls == 0)
    }

    @Test("leaving calls onLeft, and a position report after it calls it again, after the save")
    func reportAfterLeaving() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(), files: files)
        var seen: [ReadingPosition] = []
        h.viewModel.onLeft = { seen.append(h.preferences.getReadingPosition(ReaderHarness.uri)) }

        h.viewModel.hidden()
        h.viewModel.onReadingPositionChanged(ReadingPosition(chapter: 1, paragraph: 2, offset: 0))

        #expect(seen == [.START, ReadingPosition(chapter: 1, paragraph: 2, offset: 0)])
    }

    @Test("leaving, then reaching the end, calls onLeft again after the book is marked finished")
    func endAfterLeaving() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(), files: files)
        var finishedSeen: [Bool] = []
        h.viewModel.onLeft = { finishedSeen.append(h.preferences.isFinished(ReaderHarness.uri)) }

        h.viewModel.hidden()
        h.viewModel.bookEndChanged(true)

        #expect(finishedSeen == [false, true])
    }

    // ── Bookmarks ───────────────────────────────────────────────────────────

    private func at(_ chapter: Int, _ paragraph: Int) -> ReadingPosition {
        ReadingPosition(chapter: chapter, paragraph: paragraph, offset: 0)
    }

    @Test("jumping to a bookmark sets and then clears pendingJump")
    func jumpToBookmarkSetsAndClearsPendingJump() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let restored = ReadingPosition(chapter: 0, paragraph: 1, offset: 7)
        let h = try await opened(plainBook(chapters: 3, paragraphs: 4), saved: restored, files: files)
        h.viewModel.consumePendingJump()

        h.viewModel.jumpToBookmark(chapter: 1, paragraph: 2)

        #expect(h.viewModel.pendingJump == ReaderJump(position: at(1, 2)))
        #expect(h.viewModel.position == at(1, 2))
        h.viewModel.consumePendingJump()
        #expect(h.viewModel.pendingJump == nil)
        #expect(h.preferences.getReadingPosition(uri) == restored, "nothing is saved until the list reports")
    }

    @Test("a bookmark in a chapter past the book is ignored; a paragraph out of range lands on the nearest")
    func bookmarkJumpOutOfRange() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let restored = at(1, 2)
        let h = try await opened(plainBook(chapters: 3, paragraphs: 4), saved: restored, files: files)
        h.viewModel.consumePendingJump()

        h.viewModel.jumpToBookmark(chapter: 3, paragraph: 0)
        h.viewModel.jumpToBookmark(chapter: -1, paragraph: 0)
        #expect(h.viewModel.pendingJump == nil)
        #expect(h.viewModel.position == restored)

        h.viewModel.jumpToBookmark(chapter: 0, paragraph: 99)
        #expect(h.viewModel.pendingJump == ReaderJump(position: at(0, 3)))
        #expect(h.viewModel.position == at(0, 3))

        h.viewModel.jumpToBookmark(chapter: 0, paragraph: -5)
        #expect(h.viewModel.pendingJump == ReaderJump(position: at(0, 0)))
        #expect(h.viewModel.position == at(0, 0))
    }

    @Test("a bookmark on the first or the last paragraph is a plain jump; the second of two jumps wins")
    func bookmarkJumpEdges() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try await opened(plainBook(chapters: 3, paragraphs: 4), saved: at(1, 2), files: files)

        h.viewModel.jumpToBookmark(chapter: 0, paragraph: 0)
        #expect(h.viewModel.pendingJump == ReaderJump(position: .START))

        h.viewModel.jumpToBookmark(chapter: 2, paragraph: 3)
        #expect(h.viewModel.pendingJump == ReaderJump(position: at(2, 3)))
        #expect(h.viewModel.position == at(2, 3))

        h.viewModel.selectChapter(1)
        h.viewModel.jumpToBookmark(chapter: 1, paragraph: 3)
        h.viewModel.jumpToBookmark(chapter: 2, paragraph: 1)
        #expect(h.viewModel.pendingJump == ReaderJump(position: at(2, 1)))
        #expect(h.viewModel.position == at(2, 1))
    }

    @Test("a bookmark jump before the book is ready does nothing")
    func bookmarkJumpBeforeReady() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try ReaderHarness(files: files, book: plainBook(chapters: 3, paragraphs: 4))

        h.viewModel.jumpToBookmark(chapter: 1, paragraph: 2)

        #expect(h.viewModel.pendingJump == nil)
        #expect(h.viewModel.position == .START)
    }

    /// BMK-011 cannot happen on iOS ("Differs from Android" 4): the position is the target at once.
    @Test("right after a bookmark jump the place shown is that bookmark")
    func bookmarkedRightAfterTheJump() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let repository = FakeBookmarkRepository()
        repository.seed([bookmark(1, 2, 1)])
        let h = try ReaderHarness(
            files: files, results: [.success(plainBook(chapters: 3, paragraphs: 4))],
            makeBookmarks: { ReaderBookmarks(uri: $0, repository: repository, crashReporter: .none) })
        await h.viewModel.load()
        let bookmarks = try #require(h.viewModel.bookmarks)
        #expect(bookmarks.uri == uri)
        let following = Task { await bookmarks.follow() }
        defer { following.cancel() }
        await eventually { !bookmarks.bookmarks.isEmpty }
        #expect(!bookmarks.isBookmarked(h.viewModel.position))

        h.viewModel.jumpToBookmark(chapter: 2, paragraph: 1)

        #expect(bookmarks.isBookmarked(h.viewModel.position))
    }
}
