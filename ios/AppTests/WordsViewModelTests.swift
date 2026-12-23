import Foundation
import MirrolitCore
import Testing
@testable import Mirrolit

/// `WordsViewModel` over `FakeSavedWordRepository`: WordsViewModel.kt's displayed list (filter, or
/// search with the filter ignored; a change replaces the stream, Kotlin `flatMapLatest`), its note and
/// delete writes, with the plan's "Differs from Android" 1, 5, 6 and 9 and Review Focus 3 and 5.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WordsViewModelTests {
    private static let day: Int64 = 86_400_000
    /// The injected "now": 2026-12-18 12:00 UTC.
    private static let now: Int64 = 1_797_595_200_000

    private static func word(
        _ id: Int64, _ text: String, _ lang: String, translation: String = "t", savedAt: Int64, note: String? = nil
    ) -> SavedWord {
        SavedWord(
            id: id, word: text, sourceLang: lang, targetLang: lang == "en" ? "de" : "en", translation: translation,
            bookUri: "book", bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "c", note: note,
            savedAt: savedAt)
    }

    /// Three words, stored oldest first: "run" (en, an hour ago), "rufen" (de, yesterday), "haus" (de,
    /// three days ago).
    private static let run = word(1, "run", "en", translation: "laufen", savedAt: now - day * 3)
    private static let rufen = word(2, "rufen", "de", translation: "call", savedAt: now - day - 1)
    private static let haus = word(3, "haus", "de", translation: "house", savedAt: now - 3_600_000)

    private static let seeded = [run, rufen, haus]
    /// `seeded` newest first.
    private static let newestFirst = [haus, rufen, run]

    @MainActor final class Announced { var texts: [String] = [] }

    private struct Harness {
        let viewModel: WordsViewModel
        let repository: FakeSavedWordRepository
        let crashReporter: FakeCrashReporter
        let announced: Announced
        let pauses: Pauses
        let speech: FakeSpeechSynthesizer
    }

    /// `follow`'s restart pause: records each pause's duration as it begins and holds it until
    /// `release()` (the pauses waiting now) or `open()` (every pause from now on), or until the waiting
    /// task is cancelled.
    @MainActor final class Pauses {
        private(set) var durations: [Duration] = []
        private var opened = false
        private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

        var begun: Int { durations.count }

        func pause(_ duration: Duration) async {
            durations.append(duration)
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if opened || Task.isCancelled { continuation.resume() } else { waiting[id] = continuation }
                }
            } onCancel: {
                Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume() }
            }
        }

        func release() {
            let held = waiting.values
            waiting = [:]
            held.forEach { $0.resume() }
        }

        func open() {
            opened = true
            release()
        }
    }

    private static func harness(_ words: [SavedWord] = seeded) -> Harness {
        let repository = FakeSavedWordRepository()
        repository.seed(words)
        let crashReporter = FakeCrashReporter()
        let announced = Announced()
        let pauses = Pauses()
        let notice = TransientNotice(clock: TestClock(), announce: { announced.texts.append($0) })
        let speech = FakeSpeechSynthesizer()
        let viewModel = WordsViewModel(
            repository: repository, crashReporter: crashReporter, notice: notice, synthesizer: speech, now: { now },
            calendar: { utcCalendar }, restartPause: { await pauses.pause($0) })
        return Harness(
            viewModel: viewModel, repository: repository, crashReporter: crashReporter, announced: announced,
            pauses: pauses, speech: speech)
    }

    /// Starts `follow` and waits for both lists.
    private static func following(_ h: Harness) async -> Task<Void, Never> {
        let viewModel = h.viewModel
        let task = Task { await viewModel.follow() }
        await eventually { !viewModel.allWords.isEmpty && !viewModel.words.isEmpty }
        return task
    }

    private static func stop(_ task: Task<Void, Never>) async {
        task.cancel()
        await task.value
    }

    // MARK: - The lists

    @Test("follow: words and allWords newest first, the count line, the groups' labels from the injected now")
    func followsNewestFirst() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }

        #expect(h.viewModel.words == Self.newestFirst)
        #expect(h.viewModel.allWords == Self.newestFirst)
        #expect(h.viewModel.countText == "3 saved words")
        #expect(h.viewModel.groups.map(\.label) == ["Today", "Yesterday", "3 days ago"])
        #expect(h.viewModel.groups.map { $0.words.map(\.id) } == [[3], [2], [1]])
        #expect(h.repository.calls == [.observeAll, .observeAll])
        await Self.stop(task)
    }

    @Test("a language filter lists that language's words; the pills still list every language")
    func languageFilter() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }

        h.viewModel.filter = .language("de")

        #expect(h.repository.calls.last == .observeByLang("de"))
        await eventually { h.viewModel.words == [Self.haus, Self.rufen] }
        #expect(h.viewModel.languages == ["de", "en"])
        #expect(h.viewModel.allWords == Self.newestFirst)
        #expect(h.viewModel.countText == "2 saved words")
        await Self.stop(task)
    }

    /// Review Focus 3 (Differs 6): the query is trimmed; a blank one lists by the filter; the filter
    /// is ignored while searching.
    @Test("a search ignores the filter, a blank query lists by the filter again, the query is trimmed")
    func search() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        h.viewModel.filter = .language("de")
        await eventually { h.viewModel.words == [Self.haus, Self.rufen] }

        h.viewModel.query = "ru"
        #expect(h.repository.calls.last == .search("ru"))
        await eventually { h.viewModel.words == [Self.rufen, Self.run] }
        #expect(h.viewModel.filter == .language("de"))

        h.viewModel.query = "  "
        #expect(h.repository.calls.last == .observeByLang("de"))
        await eventually { h.viewModel.words == [Self.haus, Self.rufen] }

        h.viewModel.query = "run "
        #expect(h.repository.calls.last == .search("run"))
        await eventually { h.viewModel.words == [Self.run] }

        // Kotlin whitespace Swift does not trim (U+001C) is trimmed too.
        h.viewModel.query = "\u{1C}hau"
        #expect(h.repository.calls.last == .search("hau"))
        await eventually { h.viewModel.words == [Self.haus] }
        await Self.stop(task)
    }

    /// The user's answer of 2026-12-19: a search that hides every saved word is "no match", and the
    /// count line reads every saved word.
    @Test("a search with no match: content noMatch, the count of every saved word; no words at all: noWords, 0")
    func noMatch() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        #expect(h.viewModel.content == .words)

        h.viewModel.query = "zz"
        await eventually { h.viewModel.words.isEmpty }
        #expect(h.viewModel.content == .noMatch)
        #expect(h.viewModel.countText == "3 saved words")
        await Self.stop(task)

        let none = Self.harness([])
        let again = Task { await none.viewModel.follow() }
        defer { again.cancel() }
        await eventually { none.viewModel.content == .noWords }
        #expect(none.viewModel.countText == "0 saved words")
        await Self.stop(again)
    }

    @Test("the groups count days in the injected calendar: 20:00 UTC yesterday is today in Tokyo")
    func groupsInInjectedCalendar() async throws {
        let repository = FakeSavedWordRepository()
        // 2026-12-17 20:00 UTC: the 18th, 05:00 in Tokyo; now is the 18th, 21:00 there.
        repository.seed([Self.word(1, "run", "en", savedAt: Self.now - 16 * 3_600_000)])
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let viewModel = WordsViewModel(
            repository: repository, crashReporter: FakeCrashReporter(),
            notice: TransientNotice(clock: TestClock(), announce: { _ in }), synthesizer: FakeSpeechSynthesizer(),
            now: { Self.now }, calendar: { tokyo })
        let task = Task { await viewModel.follow() }
        defer { task.cancel() }
        await eventually { !viewModel.words.isEmpty }

        #expect(viewModel.groups.map(\.label) == ["Today"])
        tokyo.timeZone = TimeZone(identifier: "UTC")!
        #expect(viewModel.groups.map(\.label) == ["Yesterday"])
        await Self.stop(task)
    }

    @Test("a change while follow is not running is only stored; follow then starts with it")
    func changeWhileNotFollowing() async throws {
        let h = Self.harness()
        h.viewModel.filter = .language("de")
        h.viewModel.query = " ru"
        #expect(h.repository.calls.isEmpty)

        let task = Task { await h.viewModel.follow() }
        defer { task.cancel() }
        await eventually { h.viewModel.words == [Self.rufen, Self.run] }
        #expect(h.repository.calls == [.observeAll, .search("ru")])
        await Self.stop(task)
    }

    /// Review Focus 5, a late list: "a"'s list is sent (and waits in its stream) before "b" replaces
    /// it, and "b" stays held, so nothing but "a"'s list could change `words`. `follow` returns only
    /// after every iteration it started has ended, so after it the late list has either been shown
    /// or dropped for good.
    @Test("a list a replaced search stream sends late is never shown; the next follow shows the current search")
    func lateListFromReplacedStream() async throws {
        let apple = Self.word(1, "apple", "en", savedAt: Self.now - 1)
        let banana = Self.word(2, "banana", "en", savedAt: Self.now - 2)
        let h = Self.harness([apple, banana])
        let task = await Self.following(h)
        defer { task.cancel() }
        try #require(h.viewModel.words == [apple, banana])

        h.repository.deferStreams = true
        h.viewModel.query = "a"
        try #require(h.repository.calls.last == .search("a"))
        // "a"'s list goes into its stream now, before its iteration has taken anything.
        h.repository.flush()
        h.viewModel.query = "b"
        try #require(h.repository.calls.last == .search("b"))
        await Self.stop(task)

        #expect(h.viewModel.words == [apple, banana])
        // Every word's stream, the first displayed list (every word), "a" and "b".
        #expect(h.repository.streamsTerminated == 4)

        h.repository.deferStreams = false
        let again = Task { await h.viewModel.follow() }
        defer { again.cancel() }
        await eventually { h.viewModel.words == [banana] }
        #expect(h.repository.calls.last == .search("b"))
        await Self.stop(again)
    }

    /// Review Focus 5: a replaced stream that has sent nothing is ended at the replacement, not left
    /// waiting until `follow` ends.
    @Test("a replaced stream that never sent anything ends while follow runs")
    func replacedQuietStreamEnds() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }

        h.repository.deferStreams = true
        h.viewModel.query = "ru"
        try #require(h.repository.calls.last == .search("ru"))
        h.repository.deferStreams = false
        h.viewModel.query = "hau"

        // Both replaced streams have ended (the first displayed list, every word, and the held "ru"
        // search) while follow still runs: every word's and the "hau" stream remain.
        await eventually { h.viewModel.words == [Self.haus] }
        await eventually { h.repository.streamsTerminated == 2 }
        await Self.stop(task)
    }

    /// Review Focus 5 (Differs 5).
    @Test("deleting the last word of the picked language puts the filter back on All")
    func lastWordOfLanguageDeleted() async throws {
        let h = Self.harness([Self.run, Self.rufen])
        let task = await Self.following(h)
        defer { task.cancel() }
        h.viewModel.filter = .language("de")
        await eventually { h.viewModel.words == [Self.rufen] }

        h.viewModel.requestDelete(Self.rufen)
        let delete = try #require(h.viewModel.confirmDelete())
        await delete.value

        await eventually { h.viewModel.filter == .all }
        await eventually { h.viewModel.words == [Self.run] }
        #expect(h.repository.calls.last == .observeAll)
        await Self.stop(task)
    }

    /// Review Focus 5.
    @Test("the selected word deleted by another path: nothing is selected")
    func selectedDeletedElsewhere() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        h.viewModel.selectedID = Self.rufen.id
        try #require(h.viewModel.selected == Self.rufen)

        h.repository.seed([Self.run, Self.haus])

        await eventually { h.viewModel.allWords == [Self.haus, Self.run] }
        #expect(h.viewModel.selected == nil)
        // Cleared, so the compact layout returns to the list (ruling T9-2).
        #expect(h.viewModel.selectedID == nil)
        await Self.stop(task)
    }

    /// Ruling T9-2's other side: only leaving every word clears the selection.
    @Test("a search or a filter that hides the selected word from the displayed list keeps it selected")
    func hiddenSelectedWordStaysSelected() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        h.viewModel.selectedID = Self.run.id

        h.viewModel.query = "haus"
        await eventually { h.viewModel.words == [Self.haus] }
        // A later write reaches observeAll after the search's list: the selection survives a new list.
        await h.viewModel.saveNote(Self.haus, note: "n").value
        await eventually { h.viewModel.allWords.first?.note == "n" }
        #expect(h.viewModel.selectedID == Self.run.id)

        h.viewModel.query = ""
        h.viewModel.filter = .language("de")
        await eventually { h.viewModel.words.map(\.id) == [Self.haus.id, Self.rufen.id] }
        #expect(h.viewModel.selectedID == Self.run.id)
        #expect(h.viewModel.selected == Self.run)
        await Self.stop(task)
    }

    @Test("the selected word is read from every word, not from the displayed list")
    func selectedOutsideTheFilter() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        h.viewModel.filter = .language("de")
        await eventually { h.viewModel.words == [Self.haus, Self.rufen] }

        h.viewModel.selectedID = Self.run.id

        #expect(h.viewModel.selected == Self.run)
        await Self.stop(task)
    }

    /// Review Focus 5 (open question 15): the update hits no row.
    @Test("a note saved for a word deleted meanwhile throws nothing and says Note saved")
    func noteForMissingWord() async throws {
        let h = Self.harness([Self.run])
        let task = await Self.following(h)
        defer { task.cancel() }

        await h.viewModel.saveNote(Self.rufen, note: "x").value

        #expect(h.repository.calls.last == .updateNote(Self.rufen.id, "x"))
        #expect(h.viewModel.notice.text == "Note saved")
        #expect(h.crashReporter.calls.isEmpty)
        await Self.stop(task)
    }

    // MARK: - Delete

    @Test("requestDelete and cancelDelete call nothing; confirmDelete deletes by id, says Word deleted and clears the selection")
    func deleteFlow() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        let before = h.repository.calls
        h.viewModel.selectedID = Self.rufen.id

        h.viewModel.requestDelete(Self.rufen)
        #expect(h.viewModel.pendingDelete == Self.rufen)
        h.viewModel.cancelDelete()
        #expect(h.viewModel.pendingDelete == nil)
        #expect(h.viewModel.confirmDelete() == nil)
        // A later write's call is recorded after any the two above could have started.
        await h.viewModel.saveNote(Self.haus, note: "n").value
        #expect(h.repository.calls == before + [.updateNote(Self.haus.id, "n")])

        h.viewModel.requestDelete(Self.rufen)
        let delete = try #require(h.viewModel.confirmDelete())
        #expect(h.viewModel.pendingDelete == nil)
        await delete.value

        #expect(h.repository.calls.last == .delete(Self.rufen.id))
        #expect(h.viewModel.notice.text == "Word deleted")
        #expect(h.announced.texts == ["Note saved", "Word deleted"])
        // Cleared by the list without the word (ruling T9-2), which follows the delete.
        await eventually { h.viewModel.allWords.map(\.id) == [Self.haus.id, Self.run.id] }
        #expect(h.viewModel.selectedID == nil)
        await Self.stop(task)
    }

    @Test("confirmDelete of a word that is not selected keeps the selection")
    func deleteKeepsOtherSelection() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        h.viewModel.selectedID = Self.haus.id

        h.viewModel.requestDelete(Self.rufen)
        await h.viewModel.confirmDelete()?.value

        #expect(h.repository.calls.last == .delete(Self.rufen.id))
        #expect(h.viewModel.selectedID == Self.haus.id)
        await Self.stop(task)
    }

    // MARK: - Pronounce (Plan 4C)

    @Test("pronounce speaks the word in its sourceLang, never its targetLang")
    func pronounceSpeaksSourceLang() {
        let h = Self.harness([])
        let brief = SavedWord(
            id: 9, word: "Brief", sourceLang: "de", targetLang: "en", translation: "letter", bookUri: "book",
            bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "c", note: nil, savedAt: Self.now)
        h.viewModel.pronounce(brief)
        #expect(h.speech.calls == [.speak(text: "Brief", code: "de")])
        #expect(h.viewModel.notice.text == nil)
    }

    @Test("a German word with no German voice: the notice names German and the way out")
    func pronounceNoVoiceNamed() {
        let h = Self.harness([])
        h.speech.noVoice = ["de"]
        h.viewModel.pronounce(Self.word(9, "Brief", "de", savedAt: Self.now))
        #expect(h.speech.calls == [.speak(text: "Brief", code: "de")])
        #expect(h.viewModel.notice.text
            == "No German voice on this device — add one in Settings › Accessibility › Spoken Content")
    }

    @Test("a word saved under la (no Language): spoken as la; with no voice for it, No voice for this language")
    func pronounceUnknownCode() {
        let h = Self.harness([])
        let word = Self.word(9, "lupus", "la", savedAt: Self.now)
        h.viewModel.pronounce(word)
        #expect(h.speech.calls == [.speak(text: "lupus", code: "la")])
        #expect(h.viewModel.notice.text == nil)

        h.speech.noVoice = ["la"]
        h.viewModel.pronounce(word)
        #expect(h.speech.calls == [.speak(text: "lupus", code: "la"), .speak(text: "lupus", code: "la")])
        #expect(h.viewModel.notice.text == "No voice for this language")
    }

    @Test("pronounce changes no selection, filter, query or pending delete, and calls no repository method")
    func pronounceChangesNothingElse() async {
        let h = Self.harness()
        let task = await Self.following(h)
        h.viewModel.filter = .language("de")
        h.viewModel.query = "ruf"
        h.viewModel.selectedID = Self.rufen.id
        h.viewModel.requestDelete(Self.haus)
        await eventually { h.viewModel.words == [Self.rufen] }
        let calls = h.repository.calls

        h.viewModel.pronounce(Self.rufen)

        #expect(h.speech.calls == [.speak(text: "rufen", code: "de")])
        #expect(h.viewModel.filter == .language("de"))
        #expect(h.viewModel.query == "ruf")
        #expect(h.viewModel.selectedID == Self.rufen.id)
        #expect(h.viewModel.pendingDelete == Self.haus)
        #expect(h.repository.calls == calls)
        await Self.stop(task)
    }

    // MARK: - The note

    @Test("saveNote stores the note as typed, says Note saved, and the selected word shows it; an empty note stores an empty text")
    func saveNote() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        h.viewModel.selectedID = Self.rufen.id

        await h.viewModel.saveNote(Self.rufen, note: "remember").value

        #expect(h.repository.calls.last == .updateNote(Self.rufen.id, "remember"))
        #expect(h.viewModel.notice.text == "Note saved")
        await eventually { h.viewModel.selected?.note == "remember" }

        await h.viewModel.saveNote(Self.rufen, note: "").value
        #expect(h.repository.calls.last == .updateNote(Self.rufen.id, ""))
        await eventually { h.viewModel.selected?.note == "" }
        await Self.stop(task)
    }

    @Test("the texts and the failure message are Android's verbatim")
    func texts() {
        #expect(WordsViewModel.deletedText == "Word deleted")
        #expect(WordsViewModel.noteSavedText == "Note saved")
        #expect(WordsViewModel.writeFailedMessage == "Saved word write failed")
    }

    // MARK: - Failures and the end

    /// Differs 9.
    @Test("a failed delete or note write is reported once each and shows no notice")
    func failedWrites() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        h.viewModel.selectedID = Self.rufen.id
        h.repository.writeFailure = FakeFailure("disk I/O error")

        h.viewModel.requestDelete(Self.rufen)
        await h.viewModel.confirmDelete()?.value
        await h.viewModel.saveNote(Self.rufen, note: "x").value

        #expect(h.crashReporter.calls.map(\.message) == [WordsViewModel.writeFailedMessage, WordsViewModel.writeFailedMessage])
        #expect(h.crashReporter.calls.allSatisfy { $0.error as? FakeFailure == FakeFailure("disk I/O error") })
        #expect(h.viewModel.notice.text == nil)
        #expect(h.announced.texts.isEmpty)
        #expect(h.viewModel.selectedID == Self.rufen.id)
        #expect(h.viewModel.pendingDelete == nil)
        await Self.stop(task)
    }

    /// The screen's `.task` is cancelled when the tab is left and started anew when it is re-entered:
    /// the new `follow` can start before the cancelled one has left its loop. `Task.immediate` runs
    /// the second call up to its first suspension before the first call resumes, which is that case.
    @Test("follow again right after the previous follow's task was cancelled: a new list still reaches groups")
    func followAgainAfterCancel() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        let viewModel = h.viewModel

        task.cancel()
        let again = Task.immediate { await viewModel.follow() }
        defer { again.cancel() }
        await task.value
        let walk = Self.word(4, "walk", "en", savedAt: Self.now - 60_000)
        h.repository.seed(Self.seeded + [walk])

        await eventually { viewModel.groups.first?.words.first == walk }
        #expect(viewModel.allWords.first == walk)
        await Self.stop(again)
    }

    @Test("a second follow waiting for a running one returns when its own task is cancelled; the first follows on")
    func waitingFollowCancelled() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        let viewModel = h.viewModel
        let ended = Announced()

        // Runs up to its wait now: the first call still follows.
        let second = Task.immediate { await viewModel.follow(); ended.texts.append("ended") }
        second.cancel()

        await eventually { ended.texts == ["ended"] }
        let walk = Self.word(4, "walk", "en", savedAt: Self.now - 60_000)
        h.repository.seed(Self.seeded + [walk])
        await eventually { viewModel.words.first == walk }
        await Self.stop(task)
    }

    @Test("cancelling follow's task ends both streams")
    func cancellingEndsStreams() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        try #require(h.repository.streamsTerminated == 0)

        await Self.stop(task)

        #expect(h.repository.streamsTerminated == 2)
        // After follow has ended, a change is only stored.
        let calls = h.repository.calls
        h.viewModel.query = "ru"
        #expect(h.repository.calls == calls)
    }

    // MARK: - A stream that ends by itself (the user's answer of 2026-12-19)

    @Test("every word's stream ends by itself: nothing until the pause ends, then a new observation's list reaches groups and a delete leaves the list")
    func streamEndedIsObservedAgain() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        let viewModel = h.viewModel
        try #require(h.repository.calls == [.observeAll, .observeAll])

        h.repository.endStreams()
        await eventually { h.pauses.begun == 1 }
        // The lists keep their last value; nothing is observed again during the pause.
        #expect(viewModel.words == Self.newestFirst)
        #expect(h.repository.calls == [.observeAll, .observeAll])
        let walk = Self.word(4, "walk", "en", savedAt: Self.now - 60_000)
        h.repository.seed(Self.seeded + [walk])

        h.pauses.open()

        await eventually { viewModel.groups.first?.words.first == walk }
        #expect(viewModel.allWords.first == walk)
        #expect(h.repository.calls == [.observeAll, .observeAll, .observeAll, .observeAll])
        // The bug the answer names: "Word deleted" while the word stayed.
        viewModel.requestDelete(walk)
        await viewModel.confirmDelete()?.value
        await eventually { viewModel.words == Self.newestFirst }
        #expect(!viewModel.groups.contains { $0.words.contains(walk) })
        await Self.stop(task)
    }

    @Test("a stream that ends at once is asked again once per pause, never in a loop")
    func streamEndingAtOnceWaitsForThePause() async throws {
        let h = Self.harness()
        h.repository.endsAtOnceWhen = { _ in true }
        let viewModel = h.viewModel
        let task = Task { await viewModel.follow() }
        defer { task.cancel() }

        await eventually { h.pauses.begun == 1 }
        #expect(h.repository.calls == [.observeAll, .observeAll])

        h.repository.endsAtOnceWhen = { _ in false }
        h.pauses.open()
        await eventually { viewModel.words == Self.newestFirst }
        #expect(h.repository.calls == [.observeAll, .observeAll, .observeAll, .observeAll])
        await Self.stop(task)
    }

    @Test("a cancellation during the pause ends follow without observing again")
    func cancelledDuringThePause() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        h.repository.endStreams()
        await eventually { h.pauses.begun == 1 }

        task.cancel()
        await task.value

        #expect(h.repository.calls == [.observeAll, .observeAll])
        // After follow has ended, a change is only stored.
        h.viewModel.query = "ru"
        #expect(h.repository.calls == [.observeAll, .observeAll])
    }

    @Test("a second follow during the pause waits for the first, which then follows on")
    func secondFollowDuringThePauseWaits() async throws {
        let h = Self.harness()
        let viewModel = h.viewModel
        let ended = Announced()
        let task = Task { await viewModel.follow(); ended.texts.append("first ended") }
        defer { task.cancel() }
        await eventually { !viewModel.allWords.isEmpty && !viewModel.words.isEmpty }
        h.repository.endStreams()
        await eventually { h.pauses.begun == 1 }

        let second = Task.immediate { await viewModel.follow(); ended.texts.append("second ended") }
        defer { second.cancel() }

        #expect(h.repository.calls == [.observeAll, .observeAll])
        #expect(ended.texts.isEmpty)
        h.pauses.open()
        await eventually { h.repository.calls.count == 4 }
        #expect(h.repository.calls == [.observeAll, .observeAll, .observeAll, .observeAll])
        // The first call observes again and still runs; the second still waits.
        #expect(ended.texts.isEmpty)
        second.cancel()
        await second.value
        #expect(ended.texts == ["second ended"])
        #expect(h.repository.calls.count == 4)
        await Self.stop(task)
        #expect(ended.texts == ["second ended", "first ended"])
    }

    /// Fix round 1, item 2: the displayed stream is a stream of its own and can end alone.
    @Test("the search's stream ends alone: after the pause only it is observed again, and a new list reaches groups")
    func displayedStreamEndsAlone() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        let viewModel = h.viewModel
        viewModel.query = "ru"
        await eventually { viewModel.words == [Self.rufen, Self.run] }
        let before = h.repository.calls

        h.repository.endStreams { call, _ in call == .search("ru") }
        await eventually { h.pauses.begun == 1 }
        #expect(h.repository.calls == before)
        let rug = Self.word(4, "rug", "en", savedAt: Self.now - 60_000)
        h.repository.seed(Self.seeded + [rug])
        await eventually { viewModel.allWords.first == rug }
        // Every word's stream still runs; the search's list is the old one until it is asked again.
        #expect(viewModel.words == [Self.rufen, Self.run])

        h.pauses.release()

        await eventually { viewModel.groups.first?.words.first == rug }
        #expect(viewModel.groups.first?.words.map(\.word) == ["rug"])
        #expect(h.repository.calls == before + [.search("ru")])
        await Self.stop(task)
    }

    /// Fix round 1, item 3.
    @Test("a stream that keeps ending at once pauses 2, 4, 8, 16, 32, 60, 60 s; a list delivered puts it back to 2 s")
    func restartPauseGrows() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        let viewModel = h.viewModel
        h.repository.endsAtOnceWhen = { if case .search = $0 { true } else { false } }
        viewModel.query = "ru"

        for round in 1...7 {
            await eventually { h.pauses.begun == round }
            if round < 7 { h.pauses.release() }
        }
        #expect(h.pauses.durations == [2, 4, 8, 16, 32, 60, 60].map { Duration.seconds($0) })

        h.repository.endsAtOnceWhen = { _ in false }
        h.pauses.release()
        await eventually { viewModel.words == [Self.rufen, Self.run] }
        h.repository.endStreams { call, _ in call == .search("ru") }
        await eventually { h.pauses.begun == 8 }
        #expect(h.pauses.durations.last == .seconds(2))
        await Self.stop(task)
    }

    /// Fix round 2, item 2.
    @Test("a search showing no match keeps it while its stream is observed again, before the new list arrives")
    func noMatchKeptAcrossRestart() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        let viewModel = h.viewModel
        viewModel.query = "zz"
        await eventually { viewModel.content == .noMatch }

        h.repository.endStreams { call, _ in call == .search("zz") }
        await eventually { h.pauses.begun == 1 }
        // The restarted search's stream (the next call) yields nothing until flushed.
        let restart = h.repository.calls.count
        h.repository.hold(callAt: restart)
        h.pauses.release()
        await eventually { h.repository.calls.count == restart + 1 }

        #expect(viewModel.content == .noMatch)
        h.repository.flush()
        await Self.stop(task)
    }

    @Test("the restart delay: 2 s doubled per restart that delivered nothing, at most 60 s")
    func restartDelays() {
        #expect((0...7).map { WordsViewModel.restartDelay(after: $0) } == [2, 4, 8, 16, 32, 60, 60, 60].map { Duration.seconds($0) })
    }

    // MARK: - No flash of "No words match" (fix round 1, item 4)

    @Test("first entry, every word's list before the displayed one: nothing shown, never no match")
    func firstEntryAllWordsFirst() async throws {
        let h = Self.harness()
        let viewModel = h.viewModel
        h.repository.hold(callAt: 1)
        let task = Task { await viewModel.follow() }
        defer { task.cancel() }
        await eventually { viewModel.allWords == Self.newestFirst }

        #expect(viewModel.content == .pending)
        #expect(viewModel.countText == "3 saved words")

        h.repository.flush()
        await eventually { viewModel.words == Self.newestFirst }
        #expect(viewModel.content == .words)
        await Self.stop(task)
    }

    @Test("first entry with a search, every word's list first: nothing until the search's list, then no match")
    func firstEntrySearchAllWordsFirst() async throws {
        let h = Self.harness()
        let viewModel = h.viewModel
        viewModel.query = "zz"
        h.repository.hold(callAt: 1)
        let task = Task { await viewModel.follow() }
        defer { task.cancel() }
        await eventually { viewModel.allWords == Self.newestFirst }

        #expect(viewModel.content == .pending)

        h.repository.flush()
        await eventually { viewModel.content == .noMatch }
        #expect(viewModel.countText == "3 saved words")
        await Self.stop(task)
    }

    @Test("the last word deleted, the displayed list first: no saved words and 0, never no match with 1")
    func lastWordDeletedDisplayedFirst() async throws {
        let h = Self.harness([Self.run])
        let task = await Self.following(h)
        defer { task.cancel() }
        let viewModel = h.viewModel
        h.repository.hold(callAt: 0)

        viewModel.requestDelete(Self.run)
        await viewModel.confirmDelete()?.value
        await eventually { viewModel.words.isEmpty }

        // Every word's list still holds the deleted word here: the fake holds its stream.
        #expect(viewModel.content == .noWords)
        #expect(viewModel.countText == "0 saved words")
        h.repository.flush()
        await eventually { viewModel.allWords.isEmpty }
        #expect(viewModel.content == .noWords)
        await Self.stop(task)
    }

    @Test("the last word deleted, every word's list first: the row stays until its own list, then no saved words")
    func lastWordDeletedAllWordsFirst() async throws {
        let h = Self.harness([Self.run])
        let task = await Self.following(h)
        defer { task.cancel() }
        let viewModel = h.viewModel
        h.repository.hold(callAt: 1)

        viewModel.requestDelete(Self.run)
        await viewModel.confirmDelete()?.value
        await eventually { viewModel.allWords.isEmpty }

        #expect(viewModel.content == .words)
        #expect(viewModel.countText == "1 saved word")
        h.repository.flush()
        await eventually { viewModel.words.isEmpty }
        #expect(viewModel.content == .noWords)
        #expect(viewModel.countText == "0 saved words")
        await Self.stop(task)
    }
}
