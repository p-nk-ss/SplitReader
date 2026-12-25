import Foundation
import MirrolitCore
import Observation

/// The open book's bookmarks (ReaderViewModel.kt's bookmark part, as its own unit): the list the
/// repository reports, whether a place is bookmarked, and the two writes the Bookmarks sheet makes.
///
/// Differs from Android (the plan's "Differs from Android" 1–3): the toggle row adds or removes as
/// the list it shows says, and a tap while the previous toggle's write runs is dropped, so a double
/// tap leaves one bookmark; the list's × only removes; a failed write is reported, never a crash,
/// and changes nothing here.
@MainActor
@Observable
final class ReaderBookmarks {
    static let writeFailedMessage = "Bookmark write failed"

    let uri: String
    /// Ordered by chapter, then paragraph (the repository's order).
    private(set) var bookmarks: [Bookmark] = []
    /// A toggle's write is running: another toggle is dropped.
    private(set) var isWriting = false

    @ObservationIgnored private let repository: any BookmarkRepository
    @ObservationIgnored private let crashReporter: any CrashReporter

    init(uri: String, repository: any BookmarkRepository, crashReporter: any CrashReporter) {
        self.uri = uri
        self.repository = repository
        self.crashReporter = crashReporter
    }

    /// Follows `observeForBook(uri)` until the calling task is cancelled (the stream never ends by
    /// itself: a failed read is observed again in Data, and the last list stays meanwhile).
    func follow() async {
        for await list in repository.observeForBook(uri) {
            bookmarks = list
        }
    }

    /// Whether `position`'s paragraph is bookmarked (the offset is ignored).
    func isBookmarked(_ position: ReadingPosition) -> Bool {
        bookmarks.contains { $0.isAt(position) }
    }

    /// The toggle row: `remove` when `position`'s paragraph is bookmarked, else `add`. Nil, and
    /// nothing is called, while another toggle's write runs.
    @discardableResult
    func toggle(at position: ReadingPosition) -> Task<Void, Never>? {
        guard !isWriting else { return nil }
        isWriting = true
        let bookmarked = isBookmarked(position)
        let (repository, uri) = (repository, uri)
        let (chapter, paragraph) = (position.chapter, position.paragraph)
        return Task {
            await write {
                if bookmarked {
                    try await repository.remove(uri, chapterIndex: chapter, paragraphIndex: paragraph)
                } else {
                    try await repository.add(uri, chapterIndex: chapter, paragraphIndex: paragraph)
                }
            }
            isWriting = false
        }
    }

    /// The list's ×: `remove` only (Android calls the toggle, which adds a bookmark that is already
    /// gone back).
    @discardableResult
    func remove(chapter: Int, paragraph: Int) -> Task<Void, Never> {
        let (repository, uri) = (repository, uri)
        return Task {
            await write { try await repository.remove(uri, chapterIndex: chapter, paragraphIndex: paragraph) }
        }
    }

    /// Runs `body`; a failure is reported once (a cancellation is not). The list changes only through
    /// the repository's stream.
    private func write(_ body: () async throws -> Void) async {
        do {
            try await body()
        } catch is CancellationError {
        } catch {
            crashReporter.recordNonFatal(error, message: Self.writeFailedMessage)
        }
    }
}
