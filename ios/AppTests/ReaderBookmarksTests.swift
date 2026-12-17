import Foundation
import MirrolitCore
import Testing
@testable import Mirrolit

/// `ReaderBookmarks` over `FakeBookmarkRepository`: the bookmark part of `ReaderViewModel.kt`
/// (`observeBookmarks`, `isCurrentPositionBookmarked`, `toggleBookmarkAtCurrentPosition`,
/// `removeBookmarkAt`) with the plan's "Differs from Android" 1–3.
@MainActor
struct ReaderBookmarksTests {
    private let uri = ReaderHarness.uri

    private func at(_ chapter: Int, _ paragraph: Int, _ offset: Int = 0) -> ReadingPosition {
        ReadingPosition(chapter: chapter, paragraph: paragraph, offset: offset)
    }

    /// The unit over `repository`, following it; the list `seeded` has arrived.
    private func following(
        _ repository: FakeBookmarkRepository, seeded: [Bookmark] = [], crashReporter: any CrashReporter = .none
    ) async -> (ReaderBookmarks, Task<Void, Never>) {
        repository.seed(seeded)
        let bookmarks = ReaderBookmarks(uri: uri, repository: repository, crashReporter: crashReporter)
        let task = Task { await bookmarks.follow() }
        await eventually { bookmarks.bookmarks == seeded && repository.streamsTerminated == 0 }
        return (bookmarks, task)
    }

    // ── Following ───────────────────────────────────────────────────────────

    @Test("follow delivers the stored list; a paragraph is bookmarked at any offset, its neighbour is not")
    func followDeliversTheList() async throws {
        let repository = FakeBookmarkRepository()
        repository.seed([bookmark(1, 1, 2), bookmark(2, 2, 0)])
        let bookmarks = ReaderBookmarks(uri: uri, repository: repository, crashReporter: .none)
        let task = Task { await bookmarks.follow() }
        defer { task.cancel() }

        await eventually { bookmarks.bookmarks == [bookmark(1, 1, 2), bookmark(2, 2, 0)] }
        #expect(bookmarks.uri == uri)
        #expect(bookmarks.isBookmarked(at(1, 2)))
        #expect(bookmarks.isBookmarked(at(1, 2, 340)))
        #expect(!bookmarks.isBookmarked(at(1, 3)))
        #expect(!bookmarks.isBookmarked(at(2, 2)))
    }

    @Test("cancelling the task that follows ends the stream")
    func cancellingEndsTheStream() async throws {
        let repository = FakeBookmarkRepository()
        let (_, task) = await following(repository, seeded: [bookmark(1, 1, 2)])

        task.cancel()
        await task.value

        #expect(repository.streamsTerminated == 1)
    }

    @Test("a stream that ends keeps the last list")
    func endedStreamKeepsTheList() async throws {
        let repository = FakeBookmarkRepository()
        let (bookmarks, task) = await following(repository, seeded: [bookmark(1, 1, 2)])

        repository.endStreams()
        await task.value

        #expect(bookmarks.bookmarks == [bookmark(1, 1, 2)])
        #expect(bookmarks.isBookmarked(at(1, 2)))
    }

    // ── Toggle and remove ───────────────────────────────────────────────────

    @Test("toggle adds at a paragraph with no bookmark and removes at a bookmarked one")
    func toggleAddsOrRemoves() async throws {
        let repository = FakeBookmarkRepository()
        let (bookmarks, task) = await following(repository, seeded: [bookmark(1, 0, 4)])
        defer { task.cancel() }

        await bookmarks.toggle(at: at(1, 2, 80))?.value
        #expect(repository.calls == [.add(uri, 1, 2)])
        await eventually { bookmarks.isBookmarked(at(1, 2)) }

        await bookmarks.toggle(at: at(0, 4, 12))?.value
        #expect(repository.calls == [.add(uri, 1, 2), .remove(uri, 0, 4)])
        await eventually { !bookmarks.isBookmarked(at(0, 4)) }
        #expect(bookmarks.bookmarks.map(\.paragraphIndex) == [2])
    }

    @Test("a toggle while another toggle's write runs is dropped; after it ends the next one runs")
    func toggleDuringAWriteIsDropped() async throws {
        let repository = FakeBookmarkRepository()
        let (bookmarks, task) = await following(repository)
        defer { task.cancel() }
        let gate = Gate()
        repository.writeGate = gate

        let first = try #require(bookmarks.toggle(at: at(1, 2)))
        await eventually { gate.reached }
        #expect(bookmarks.isWriting)

        let second = bookmarks.toggle(at: at(1, 2))
        let third = bookmarks.toggle(at: at(0, 7))
        #expect(second == nil)
        #expect(third == nil)

        gate.open()
        await first.value
        // A toggle that was not dropped would have run by now.
        await second?.value
        await third?.value
        #expect(repository.calls == [.add(uri, 1, 2)])
        #expect(!bookmarks.isWriting)
        await eventually { bookmarks.isBookmarked(at(1, 2)) }

        let next = try #require(bookmarks.toggle(at: at(1, 2)))
        await next.value
        #expect(repository.calls == [.add(uri, 1, 2), .remove(uri, 1, 2)])
    }

    @Test("a × while a toggle's write runs still removes, and its end does not end the toggle's: another toggle stays dropped")
    func removeDuringAToggleWrite() async throws {
        let repository = FakeBookmarkRepository()
        let (bookmarks, task) = await following(repository, seeded: [bookmark(1, 0, 4)])
        defer { task.cancel() }
        let gate = Gate()
        repository.writeGate = gate

        let toggle = try #require(bookmarks.toggle(at: at(1, 2)))
        await eventually { gate.reached }
        // The toggle's write holds the gate it took; the × takes none and ends now.
        repository.writeGate = nil

        await bookmarks.remove(chapter: 0, paragraph: 4).value
        #expect(repository.calls == [.add(uri, 1, 2), .remove(uri, 0, 4)])
        #expect(bookmarks.isWriting)
        #expect(bookmarks.toggle(at: at(1, 2)) == nil)

        gate.open()
        await toggle.value
        #expect(!bookmarks.isWriting)
        #expect(repository.calls == [.add(uri, 1, 2), .remove(uri, 0, 4)])
        await eventually { bookmarks.bookmarks == [bookmark(2, 1, 2)] }
    }

    @Test("the list's × on a paragraph that is no longer bookmarked removes and never adds")
    func removeNeverAdds() async throws {
        let repository = FakeBookmarkRepository()
        let (bookmarks, task) = await following(repository, seeded: [bookmark(1, 0, 4)])
        defer { task.cancel() }

        await bookmarks.remove(chapter: 2, paragraph: 5).value
        await bookmarks.remove(chapter: 0, paragraph: 4).value
        await bookmarks.remove(chapter: 0, paragraph: 4).value

        #expect(repository.calls == [.remove(uri, 2, 5), .remove(uri, 0, 4), .remove(uri, 0, 4)])
        await eventually { bookmarks.bookmarks.isEmpty }
    }

    // ── Failures ────────────────────────────────────────────────────────────

    @Test("a failed write is reported once, changes nothing, and the next toggle runs")
    func failedWriteIsReported() async throws {
        let repository = FakeBookmarkRepository()
        let crashReporter = FakeCrashReporter()
        let (bookmarks, task) = await following(repository, seeded: [bookmark(1, 0, 4)], crashReporter: crashReporter)
        defer { task.cancel() }
        repository.writeFailure = FakeFailure("FOREIGN KEY constraint failed")

        await bookmarks.toggle(at: at(1, 2))?.value

        #expect(crashReporter.calls.count == 1)
        #expect(crashReporter.calls.first?.message == "Bookmark write failed")
        #expect(crashReporter.calls.first?.error as? FakeFailure == FakeFailure("FOREIGN KEY constraint failed"))
        #expect(bookmarks.bookmarks == [bookmark(1, 0, 4)])
        #expect(!bookmarks.isWriting)

        await bookmarks.remove(chapter: 0, paragraph: 4).value
        #expect(crashReporter.calls.count == 2)
        #expect(crashReporter.calls.last?.message == "Bookmark write failed")
        #expect(bookmarks.bookmarks == [bookmark(1, 0, 4)])

        repository.writeFailure = nil
        let next = try #require(bookmarks.toggle(at: at(1, 2)))
        await next.value
        #expect(repository.calls == [.add(uri, 1, 2), .remove(uri, 0, 4), .add(uri, 1, 2)])
        #expect(crashReporter.calls.count == 2)
    }

    @Test("a cancelled write is not reported")
    func cancelledWriteIsNotReported() async throws {
        let repository = FakeBookmarkRepository()
        let crashReporter = FakeCrashReporter()
        let (bookmarks, task) = await following(repository, crashReporter: crashReporter)
        defer { task.cancel() }
        repository.writeFailure = CancellationError()

        await bookmarks.toggle(at: at(1, 2))?.value
        await bookmarks.remove(chapter: 1, paragraph: 2).value

        #expect(repository.calls.count == 2)
        #expect(crashReporter.calls.isEmpty)
        #expect(!bookmarks.isWriting)
    }
}
