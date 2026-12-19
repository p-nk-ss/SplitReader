import Foundation
import MirrolitCore
import Observation

/// The Words tab's state and writes (WordsViewModel.kt, without `speak`: Plan 4C). One for the app's
/// life; it follows its streams only while the screen shows (`follow`).
///
/// The displayed list is a search when the trimmed query is not empty (the filter is then ignored),
/// else the picked language's words, else every word; a change of what it is replaces its stream
/// (Kotlin `flatMapLatest`): the old iteration is cancelled first, and a list it still takes is
/// dropped. Differs from Android (the plan's "Differs from Android"): the query is trimmed with
/// `kotlinTrim` (6); the language pills come from every word, and a picked language with no words
/// left puts the filter back on All (5); the results are a `TransientNotice` (1); a failed write is
/// reported once and shows nothing (9).
@MainActor
@Observable
final class WordsViewModel {
    enum Filter: Hashable {
        case all
        case language(String)
    }

    static let writeFailedMessage = "Saved word write failed"
    static let deletedText = "Word deleted"
    static let noteSavedText = "Note saved"

    /// Every saved word (observeAll): the language pills and the selected word.
    private(set) var allWords: [SavedWord] = []
    /// The displayed list: by the filter, or by the search.
    private(set) var words: [SavedWord] = []
    var filter: Filter = .all {
        didSet { sourceChanged() }
    }
    var query = "" {
        didSet { sourceChanged() }
    }
    /// The word the detail shows. Cleared when that word leaves every word (observeAll) by any path,
    /// so the compact layout returns to the list; a search or a language filter that only hides it
    /// from the displayed list keeps it (`selected` reads every word).
    var selectedID: Int64?
    /// The word whose delete waits for the user's confirmation.
    var pendingDelete: SavedWord?
    let notice: TransientNotice

    /// What the displayed list follows.
    private enum Source: Equatable {
        case all
        case language(String)
        case search(String)
    }

    @ObservationIgnored private let repository: any SavedWordRepository
    @ObservationIgnored private let crashReporter: any CrashReporter
    @ObservationIgnored private let now: () -> Int64
    /// The calendar the date groups count days in (the device's current one, its time zone included).
    @ObservationIgnored private let calendar: () -> Calendar
    /// How long `follow` waits before it observes again a stream that ended by itself.
    nonisolated static let restartDelay: Duration = .seconds(2)
    /// Waits before a stream that ended by itself is observed again; returns early when the calling
    /// task is cancelled (the app's sleeps `restartDelay`; tests pass a gate).
    @ObservationIgnored private let restartPause: () async -> Void
    /// `follow` is running.
    @ObservationIgnored private var following = false
    /// The calls of `follow` waiting for the running one to end.
    @ObservationIgnored private var followWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// The source the displayed iteration follows, while `follow` runs.
    @ObservationIgnored private var followed: Source?
    /// The displayed iteration; replaced (cancelled) when the source changes.
    @ObservationIgnored private var displayed: Task<Void, Never>?
    /// Every displayed iteration that has not ended yet (a replaced one included), by generation.
    @ObservationIgnored private var iterations: [Int: Task<Void, Never>] = [:]
    /// Counts displayed iterations: a list from any but the latest is dropped.
    @ObservationIgnored private var generation = 0

    init(
        repository: any SavedWordRepository, crashReporter: any CrashReporter, notice: TransientNotice,
        now: @escaping () -> Int64, calendar: @escaping () -> Calendar = { .current },
        restartPause: @escaping () async -> Void = { try? await Task.sleep(for: WordsViewModel.restartDelay) }
    ) {
        self.repository = repository
        self.crashReporter = crashReporter
        self.notice = notice
        self.now = now
        self.calendar = calendar
        self.restartPause = restartPause
    }

    /// The word of `allWords` with `selectedID`: nil once it is deleted (until the next list clears
    /// `selectedID`), its latest note when changed.
    var selected: SavedWord? {
        guard let selectedID else { return nil }
        return allWords.first { $0.id == selectedID }
    }

    var languages: [String] { SavedWordList.languages(allWords) }
    var groups: [SavedWordList.Group] { SavedWordList.groups(words, now: now(), calendar: calendar()) }
    /// The rows, "No words match" (saved words all hidden by the search or the filter), or "No saved
    /// words yet".
    var content: SavedWordList.Content { SavedWordList.content(displayed: words.count, saved: allWords.count) }
    var countText: String { SavedWordList.countLine(displayed: words.count, saved: allWords.count) }

    /// Follows observeAll and the displayed stream until the calling task is cancelled; a change of
    /// `filter` or `query` replaces the displayed stream. When every word's stream ends by itself (a
    /// database read failure) the lists keep their last value, and after `restartPause` both streams
    /// are made anew (the user's answer of 2026-12-19: a delete then showed "Word deleted" while the
    /// word stayed): never at once, so a stream that ends at once is asked again once per pause, and a
    /// cancellation during the pause ends the call. Every stream it made has ended, and every
    /// iteration with it, when it returns. A second call while one runs (in its pause too) waits until
    /// that one ends (or its own task is cancelled), then follows: the screen's `.task`, cancelled
    /// when the tab is left and started anew when it is re-entered, can start the next call before
    /// the cancelled one has left its loop. The screen must be its one caller.
    func follow() async {
        while following {
            guard !Task.isCancelled else { return }
            await followEnded()
        }
        following = true
        repeat {
            let all = repository.observeAll()
            startDisplayed()
            for await list in all {
                allWords = list
                if let id = selectedID, !list.contains(where: { $0.id == id }) {
                    selectedID = nil
                }
                if case let .language(code) = filter, !list.contains(where: { $0.sourceLang == code }) {
                    filter = .all
                }
            }
            // Ended by itself unless cancelled: observed again after the pause (which a cancellation
            // ends early).
            guard !Task.isCancelled else { break }
            await restartPause()
        } while !Task.isCancelled
        // Off before the waits below: a change made while they run is only stored.
        following = false
        let running = Array(iterations.values)
        iterations = [:]
        displayed = nil
        followed = nil
        generation += 1
        for iteration in running { iteration.cancel() }
        // A call waiting for this one may follow now: the state above is reset, and the iterations
        // still ending are cancelled and of an old generation, so they change nothing.
        let waiting = followWaiters.values
        followWaiters = [:]
        for waiter in waiting { waiter.resume() }
        for iteration in running { await iteration.value }
    }

    /// Returns when the running `follow` ends, or at once when the calling task is (or gets) cancelled.
    private func followEnded() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { continuation.resume() } else { followWaiters[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.followWaiters.removeValue(forKey: id)?.resume() }
        }
    }

    func requestDelete(_ word: SavedWord) {
        pendingDelete = word
    }

    func cancelDelete() {
        pendingDelete = nil
    }

    /// Deletes `pendingDelete` by id and clears it; on success says "Word deleted" (the selection, when
    /// it was that word, is cleared by the list that follows: `selectedID`). Nil when nothing is pending.
    @discardableResult
    func confirmDelete() -> Task<Void, Never>? {
        guard let word = pendingDelete else { return nil }
        pendingDelete = nil
        let repository = repository
        return Task {
            do {
                try await repository.delete(id: word.id)
                notice.show(Self.deletedText)
            } catch {
                writeFailed(error)
            }
        }
    }

    /// Stores `note` as typed for `word`'s id (a word deleted meanwhile changes nothing) and says
    /// "Note saved".
    @discardableResult
    func saveNote(_ word: SavedWord, note: String) -> Task<Void, Never> {
        let repository = repository
        return Task {
            do {
                try await repository.updateNote(id: word.id, note: note)
                notice.show(Self.noteSavedText)
            } catch {
                writeFailed(error)
            }
        }
    }

    private func writeFailed(_ error: any Error) {
        crashReporter.recordNonFatal(error, message: Self.writeFailedMessage)
    }

    /// The displayed list's source for the current filter and query.
    private var source: Source {
        let trimmed = query.kotlinTrim()
        if !trimmed.isEmpty { return .search(trimmed) }
        switch filter {
        case .all: return .all
        case let .language(code): return .language(code)
        }
    }

    /// While `follow` runs, replaces the displayed stream when its source changed.
    private func sourceChanged() {
        guard following, source != followed else { return }
        startDisplayed()
    }

    /// Cancels the displayed iteration, then makes the current source's stream (now, so the
    /// repository sees the request at the change) and iterates it; a list taken after a newer one
    /// started is dropped.
    private func startDisplayed() {
        displayed?.cancel()
        generation += 1
        let current = generation
        let source = source
        followed = source
        let stream = switch source {
        case .all: repository.observeAll()
        case let .language(code): repository.observeByLang(code)
        case let .search(query): repository.search(query)
        }
        let iteration = Task { [weak self] in
            defer { self?.iterations[current] = nil }
            for await list in stream {
                guard let self, !Task.isCancelled, generation == current else { return }
                words = list
            }
        }
        displayed = iteration
        iterations[current] = iteration
    }
}
