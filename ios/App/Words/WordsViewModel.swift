import Foundation
import MirrolitCore
import Observation

/// The Words tab's state and writes (WordsViewModel.kt, `speak` as `pronounce`). One for the app's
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

        var kind: SavedWordList.Source {
            switch self {
            case .all: .all
            case .language: .language
            case .search: .search
            }
        }
    }

    @ObservationIgnored private let repository: any SavedWordRepository
    @ObservationIgnored private let crashReporter: any CrashReporter
    /// Pronounce's speech, on `notice` (no voice → "No voice for this language").
    @ObservationIgnored private let speaker: WordSpeaker
    @ObservationIgnored private let now: () -> Int64
    /// The calendar the date groups count days in (the device's current one, its time zone included).
    @ObservationIgnored private let calendar: () -> Calendar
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
    /// The displayed iteration for the current source has delivered a list (`content` decides
    /// "No words match" only then). Cleared when a displayed stream is made (a new source, or the
    /// start of `follow`).
    private var settled = false
    /// Every word's iteration, and its generation (a list from an older one is dropped).
    @ObservationIgnored private var allIteration: Task<Void, Never>?
    @ObservationIgnored private var allGeneration = 0
    /// `follow`'s wait for its task's cancellation, with the id of the wait it belongs to: a cancel
    /// handler resumes only its own wait, never a later call's.
    @ObservationIgnored private var cancelWaiter: (id: UUID, continuation: CheckedContinuation<Void, Never>)?

    init(
        repository: any SavedWordRepository, crashReporter: any CrashReporter, notice: TransientNotice,
        synthesizer: any SpeechSynthesizer, now: @escaping () -> Int64, calendar: @escaping () -> Calendar = { .current }
    ) {
        self.repository = repository
        self.crashReporter = crashReporter
        self.notice = notice
        speaker = WordSpeaker(synthesizer: synthesizer, notice: notice)
        self.now = now
        self.calendar = calendar
    }

    /// The word of `allWords` with `selectedID`: nil once it is deleted (until the next list clears
    /// `selectedID`), its latest note when changed.
    var selected: SavedWord? {
        guard let selectedID else { return nil }
        return allWords.first { $0.id == selectedID }
    }

    var languages: [String] { SavedWordList.languages(allWords) }
    var groups: [SavedWordList.Group] { SavedWordList.groups(words, now: now(), calendar: calendar()) }
    /// The rows, "No words match" (a search hides every saved word), "No saved words yet", or nothing
    /// while the two lists disagree (`SavedWordList.content`).
    var content: SavedWordList.Content {
        SavedWordList.content(displayed: words.count, saved: allWords.count, source: source.kind, settled: settled)
    }
    var countText: String {
        SavedWordList.countLine(displayed: words.count, saved: allWords.count, source: source.kind, settled: settled)
    }

    /// Follows observeAll and the displayed stream until the calling task is cancelled; a change of
    /// `filter` or `query` replaces the displayed stream. The streams never end by themselves: a failed
    /// read is observed again in Data (2 s doubling to 60 s), and the lists keep their last value
    /// meanwhile. Every stream it made has ended, and every iteration with it, when it returns. A second
    /// call while one runs waits until that one ends (or its own task is cancelled), then follows: the
    /// screen's `.task`, cancelled when the tab is left and started anew when it is re-entered, can
    /// start the next call before the cancelled one has left. The screen must be its one caller.
    func follow() async {
        while following {
            guard !Task.isCancelled else { return }
            await followEnded()
        }
        // Cancelled while it waited (or before it ran): it follows nothing.
        guard !Task.isCancelled else { return }
        following = true
        startAll()
        startDisplayed()
        await untilCancelled()
        // Off before the waits below: a change made while they run is only stored.
        following = false
        let running = Array(iterations.values) + [allIteration].compactMap { $0 }
        iterations = [:]
        displayed = nil
        allIteration = nil
        followed = nil
        generation += 1
        allGeneration += 1
        for iteration in running { iteration.cancel() }
        // A call waiting for this one may follow now: the state above is reset, and the iterations
        // still ending are cancelled and of an old generation, so they change nothing.
        let waiting = followWaiters.values
        followWaiters = [:]
        for waiter in waiting { waiter.resume() }
        for iteration in running { await iteration.value }
    }

    /// Returns when the calling task is (or gets) cancelled.
    private func untilCancelled() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { continuation.resume() } else { cancelWaiter = (id, continuation) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let waiter = cancelWaiter, waiter.id == id else { return }
                cancelWaiter = nil
                waiter.continuation.resume()
            }
        }
    }

    /// Makes every word's stream (now, so the repository sees the request) and iterates it.
    private func startAll() {
        allIteration?.cancel()
        allGeneration += 1
        let current = allGeneration
        let stream = repository.observeAll()
        allIteration = Task { [weak self] in
            for await list in stream {
                guard let self, !Task.isCancelled, allGeneration == current else { return }
                allWords = list
                if let id = selectedID, !list.contains(where: { $0.id == id }) {
                    selectedID = nil
                }
                if case let .language(code) = filter, !list.contains(where: { $0.sourceLang == code }) {
                    filter = .all
                }
            }
        }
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

    /// Speaks `word.word` in the language it was saved under (`sourceLang`, WordsDetailPane.kt's
    /// `onSpeak(word.word, word.sourceLang)`), never its `targetLang`; a code no `Language` has is passed
    /// as it is. With no voice for it nothing is spoken and `notice` says so. Changes nothing else.
    func pronounce(_ word: SavedWord) {
        speaker.speak(SpeechRequest(text: word.word, languageCode: word.sourceLang))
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
    /// started is dropped. Called only for a new source (at `follow`'s start `followed` is nil), so
    /// the new stream has no list yet.
    private func startDisplayed() {
        displayed?.cancel()
        let source = source
        settled = false
        generation += 1
        let current = generation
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
                settled = true
            }
        }
        displayed = iteration
        iterations[current] = iteration
    }
}
