import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// Requests the test holds open. A held text's translate waits until the test answers it or its task
/// is cancelled (Kotlin's `gates`, which a cancel interrupts); `finished` lists the held texts that
/// got past the hold without being cancelled (Kotlin's `finished`).
private final class HeldRequests: @unchecked Sendable {
    private struct Hold {
        let arrived = Gate()
        let answer = Gate()
        let left = Gate()
    }

    private let lock = NSLock()
    private var holds: [String: Hold] = [:]
    private var _finished: [String] = []

    var finished: [String] { lock.withLock { _finished } }

    func hold(_ text: String) { lock.withLock { holds[text] = Hold() } }

    /// The repository's `onTranslate`.
    func onTranslate(_ text: String) async {
        guard let hold = lock.withLock({ holds[text] }) else { return }
        hold.arrived.open()
        await withTaskCancellationHandler { await hold.answer.wait() } onCancel: { hold.answer.open() }
        if !Task.isCancelled { lock.withLock { _finished.append(text) } }
        hold.left.open()
    }

    /// Waits until `text`'s request is held.
    func arrived(_ text: String) async { await waitUnlessTimedOut(gate(text).arrived) }
    func answer(_ text: String) { gate(text).answer.open() }
    /// Waits until `text`'s request has left the hold (answered or cancelled).
    func left(_ text: String) async { await waitUnlessTimedOut(gate(text).left) }

    private func gate(_ text: String) -> Hold { lock.withLock { holds[text]! } }
}

/// The gate, or the test's time limit (which cancels the wait instead of hanging the run).
private func waitUnlessTimedOut(_ gate: Gate) async {
    await withTaskCancellationHandler { await gate.wait() } onCancel: { gate.open() }
}

/// Every state the translator publishes through `onChange`, in order; `until` waits for a condition
/// on them without a clock.
@MainActor private final class Watch {
    private(set) var history: [WordSelection?] = []
    private var waiters: [(check: (Watch) -> Bool, gate: Gate)] = []

    init(_ translator: SelectionTranslator) {
        translator.onChange = { [unowned self] state in
            history.append(state)
            let ready = waiters.filter { $0.check(self) }
            waiters.removeAll { w in ready.contains { $0.gate === w.gate } }
            ready.forEach { $0.gate.open() }
        }
    }

    func until(_ check: @escaping (Watch) -> Bool) async {
        if check(self) { return }
        let gate = Gate()
        waiters.append((check, gate))
        await waitUnlessTimedOut(gate)
    }

    var translations: [SelectionTranslation?] { history.map { $0?.translation } }
}

/// Kotlin's `SEL_PAID`: Quick Translate, a network engine.
private let SEL_PAID = TranslationProvider.quickTranslate
/// Kotlin's ML Kit in the download tests: the engine with model packs here.
private let ON_DEVICE = TranslationProvider.bergamot

private func translating(_ progress: Float? = nil) -> SelectionTranslation { .translating(downloadProgress: progress) }
private func ready(_ text: String, _ notice: FallbackNote? = nil) -> SelectionTranslation { .ready(text: text, notice: notice) }

/// Calls everything Russian (the target): paragraph detection would keep the text as it is.
private struct RussianDetector: LanguageDetector {
    func identify(_ text: String) async -> String? { "ru" }
    func identifyConfident(_ text: String) async -> String? { "ru" }
}

/// `SelectionTranslatorTest.kt`, its 14 tests under their Kotlin names (the fake repository answers
/// "t:<text>" where Kotlin's answers "<target code>:<text>"), plus the iOS cases of Plan 2D Task 1.
/// No clock: a test waits for the translator's own task, for a held request, or for a published state.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SelectionTranslatorTests {
    private let held = HeldRequests()

    private func repo(
        failOn: Set<String> = [],
        error: @escaping @Sendable (String) -> any Error = { _ in URLError(.notConnectedToInternet) },
        prepareProgress: [Float] = [],
        resolution: @escaping @Sendable (TranslationProvider, Language) -> Resolution = { p, _ in .ready(p) },
        ready: @escaping @Sendable (Language) -> Bool = { _ in true },
        readiness: (@Sendable (Language) -> PairReadiness)? = nil
    ) -> ScriptedTranslationRepository {
        let held = held
        return ScriptedTranslationRepository(
            failOn: failOn, error: error, prepareProgress: prepareProgress, resolution: resolution, ready: ready,
            readiness: readiness, onTranslate: { await held.onTranslate($0) }
        )
    }

    private func translator(_ repo: ScriptedTranslationRepository, detector: any LanguageDetector = NoDetector()) -> SelectionTranslator {
        SelectionTranslator(translateText: TranslateTextUseCase(
            repository: repo, paragraphLanguage: ParagraphLanguage(detector: detector), sleep: RecordingSleep().sleep
        ))
    }

    /// Waits for the current request's task (its stream ended or it was cancelled).
    private func settle(_ t: SelectionTranslator) async {
        if let task = t.requestTask { await waitFor(task) }
    }

    private func waitFor(_ task: Task<Void, Never>) async {
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func pick(
        _ t: SelectionTranslator, _ word: String, chapter: Int = 0, paragraph: Int = 1, start: Int = 0,
        end: Int? = nil, provider: TranslationProvider = SEL_PAID
    ) {
        t.select(
            word: word, chapter: chapter, paragraph: paragraph, start: start, end: end ?? word.utf16.count,
            source: .english, target: .russian, provider: provider, type: .word
        )
    }

    // MARK: - SelectionTranslatorTest.kt

    @Test("a book in a language that can't be translated says so and asks no translator")
    func untranslatableBook() async {
        let repo = repo()
        let t = translator(repo)

        t.select(word: "kissa", chapter: 0, paragraph: 1, start: 0, end: 5, source: nil, target: .russian, provider: SEL_PAID, type: .word)
        await settle(t)
        t.dragTo(text: "kissa istuu", start: 0, end: 11, type: .sentence)
        t.dragEnd()
        await settle(t)

        #expect(repo.calls.isEmpty)
        #expect(t.state?.translation == .unavailable("This book's language can't be translated yet — choose it in the language menu"))
    }

    @Test("a selection that can't be looked up says the caller's reason, after a drag too")
    func callersReason() async {
        let repo = repo()
        let t = translator(repo)

        t.select(
            word: "Brief", chapter: 0, paragraph: 1, start: 0, end: 5, source: nil, target: .russian, provider: SEL_PAID,
            type: .word, untranslatable: "German paragraph"
        )
        await settle(t)
        #expect(t.state?.translation == .unavailable("German paragraph"))
        t.dragTo(text: "Brief aus", start: 0, end: 9, type: .sentence)
        t.dragEnd()
        await settle(t)
        #expect(t.state?.translation == .unavailable("German paragraph"))
    }

    @Test("select translates once and becomes Ready")
    func selectTranslatesOnce() async {
        let repo = repo()
        let t = translator(repo)

        pick(t, "run")
        await settle(t)

        #expect(repo.calls == ["run"])
        #expect(t.state?.translation == ready("t:run"))
    }

    @Test("a long selection is translated, never passed off as its own translation by paragraph detection")
    func longSelectionNotDetected() async {
        let repo = repo()
        let t = translator(repo, detector: RussianDetector())
        let sentence = "A whole sentence dragged out of the paragraph, well over sixty characters long."

        pick(t, sentence)
        await settle(t)

        #expect(repo.calls == [sentence])
        #expect(t.state?.translation == ready("t:\(sentence)"))
    }

    @Test("dragging requests nothing until release, then exactly once")
    func dragRequestsOnRelease() async {
        let repo = repo()
        let t = translator(repo)
        pick(t, "run", start: 0, end: 3)
        await settle(t)

        t.dragTo(text: "run f", start: 0, end: 5, type: .sentence)
        await settle(t)
        t.dragTo(text: "run fa", start: 0, end: 6, type: .sentence)
        await settle(t)
        t.dragTo(text: "run fast", start: 0, end: 8, type: .sentence)
        await settle(t)

        #expect(repo.calls == ["run"], "no request while dragging")
        #expect(t.state?.translation == .pending)

        t.dragEnd()
        await settle(t)

        #expect(repo.calls == ["run", "run fast"])
        #expect(t.state?.translation == ready("t:run fast"))
    }

    @Test("releasing without a change after Ready requests nothing")
    func releaseWithoutChange() async {
        let repo = repo()
        let t = translator(repo)
        pick(t, "run")
        await settle(t)

        t.dragEnd()
        await settle(t)

        #expect(repo.calls == ["run"])
        #expect(t.state?.translation == ready("t:run"))
    }

    /// Three guards drop the stale result: cancelling the previous request, the request number, and
    /// the chapter/paragraph/offset match. Any one of them is enough here, so removing a single guard
    /// stays green; the test fails only with all three removed (as on Android).
    @Test("a late result from a previous selection is dropped")
    func lateResultDropped() async {
        held.hold("a")
        let repo = repo()
        let t = translator(repo)
        let watch = Watch(t)

        pick(t, "a", chapter: 0, paragraph: 1, start: 0, end: 1)
        await held.arrived("a")
        let first = t.requestTask!
        pick(t, "b", chapter: 0, paragraph: 2, start: 0, end: 1)
        held.answer("a")
        await held.left("a")
        await waitFor(first)
        await settle(t)

        #expect(t.state?.word == "b")
        #expect(t.state?.translation == ready("t:b"))
        #expect(!watch.translations.contains(ready("t:a")), "the stale translation was published: \(watch.history)")
    }

    /// iOS (ruling T6-c): a lookup never prepares a pack, so the download it shows is the reader's,
    /// mirrored through `readerDownload`.
    @Test("model download shows progress")
    func downloadShowsProgress() async {
        let installed = Flag(false)
        let repo = repo(ready: { _ in installed.value })
        let t = translator(repo)
        let (reader, feed) = AsyncStream.makeStream(of: Float?.self)
        t.readerDownload = { _, _ in reader }
        let watch = Watch(t)

        pick(t, "run", provider: ON_DEVICE)
        feed.yield(0.5)
        await watch.until { $0.translations.contains(translating(0.5)) }

        #expect(t.state?.translation == translating(0.5))

        installed.value = true
        feed.finish()
        await settle(t)

        #expect(t.state?.translation == ready("t:run"))
    }

    @Test("a finished download shows translating, not 100 percent")
    func finishedDownloadShowsTranslating() async {
        let installed = Flag(false)
        let repo = repo(ready: { _ in installed.value })
        let t = translator(repo)
        let (reader, feed) = AsyncStream.makeStream(of: Float?.self)
        t.readerDownload = { _, _ in reader }
        let watch = Watch(t)

        pick(t, "run", provider: ON_DEVICE)
        feed.yield(0.5)
        await watch.until { $0.translations.contains(translating(0.5)) }
        feed.yield(1)
        // 0.5 → what the finished download shows.
        await watch.until { $0.history.count >= 3 && $0.translations.last == translating(nil) }

        #expect(t.state?.translation == translating(nil))

        installed.value = true
        feed.finish()
        await settle(t)

        #expect(t.state?.translation == ready("t:run"))
    }

    @Test("a fallback note travels with the translation")
    func fallbackNoteTravels() async {
        let repo = repo(resolution: { p, _ in .fallback(requested: p, servedBy: ON_DEVICE, reason: .unsupportedPair) })
        let t = translator(repo)

        pick(t, "run")
        await settle(t)

        #expect(t.state?.translation == ready(
            "t:run", FallbackNote(requested: SEL_PAID, servedBy: ON_DEVICE, reason: .unsupportedPair)
        ), "the fallback notice was lost")
    }

    @Test("an error becomes Failed with the short text")
    func errorBecomesShortFailure() async {
        let repo = repo(resolution: { p, _ in .notConfigured(p) })
        let t = translator(repo)

        pick(t, "run", provider: .deepl)
        await settle(t)

        #expect(t.state?.translation == .failed("\(TranslationProvider.deepl.displayName) API key isn't set"))
    }

    /// A dismissed request must stop, not keep running (and billing a paid provider) in the
    /// background: `finished` proves the held call never got past its hold uncancelled.
    @Test("clear cancels and empties")
    func clearCancelsAndEmpties() async {
        held.hold("run")
        let repo = repo()
        let t = translator(repo)
        let watch = Watch(t)

        pick(t, "run")
        await held.arrived("run")
        let request = t.requestTask!
        t.clear()
        held.answer("run")
        await held.left("run")
        await waitFor(request)

        #expect(t.state == nil)
        #expect(held.finished.isEmpty, "the dismissed request kept running")
        #expect(!watch.translations.contains { if case .ready = $0 { true } else { false } }, "a Ready was published: \(watch.history)")
    }

    /// A long press's request is cancelled by the drag that follows it, not left running (and billing
    /// a paid provider) until release.
    @Test("dragging cancels the tap's in-flight request")
    func dragCancelsInFlight() async {
        held.hold("run")
        let repo = repo()
        let t = translator(repo)

        pick(t, "run", start: 0, end: 3)
        await held.arrived("run")
        t.dragTo(text: "run fast", start: 0, end: 8, type: .sentence)
        held.answer("run")
        await held.left("run")

        #expect(!held.finished.contains("run"), "the tap's request kept running after the drag: \(held.finished)")
    }

    /// A cancellation that isn't ours (the engine ending the request on its own) must not end the
    /// request silently at Translating forever. On iOS the use case's stream then ends with neither a
    /// partial nor an error.
    @Test("a foreign cancellation becomes Failed, not Translating forever")
    func foreignCancellation() async {
        let repo = repo(failOn: ["run"], error: { _ in CancellationError() })
        let t = translator(repo)

        pick(t, "run")
        await settle(t)

        #expect(t.state?.translation == .failed("Translation was interrupted — tap Retry"))
    }

    // MARK: - iOS (Plan 2D Task 1)

    @Test("a lookup joined to the reader's download shows its progress, then translates once the pack is here, never preparing")
    func fetchingShowsProgress() async {
        let installed = Flag(false)
        let repo = repo(prepareProgress: [0.25], ready: { _ in installed.value })
        let t = translator(repo)
        let (reader, feed) = AsyncStream.makeStream(of: Float?.self)
        t.readerDownload = { _, _ in reader }
        let watch = Watch(t)

        pick(t, "run", provider: ON_DEVICE)
        feed.yield(0.25)
        await watch.until { $0.translations.contains(translating(0.25)) }
        #expect(t.state?.translation == translating(0.25))
        installed.value = true
        feed.finish()
        await settle(t)

        #expect(t.state?.translation == ready("t:run"))
        #expect(repo.prepared.isEmpty, "the lookup prepared the pack itself")
    }

    @Test("the reader's download ending without the pack fails the joined lookup with the pack text; the lookup never prepares")
    func joinedReaderDownloadFails() async {
        let repo = repo(prepareProgress: [0.5], ready: { _ in false })
        let t = translator(repo)
        let (reader, feed) = AsyncStream.makeStream(of: Float?.self)
        t.readerDownload = { _, _ in reader }
        let watch = Watch(t)

        pick(t, "run", provider: ON_DEVICE)
        feed.yield(0.5)
        await watch.until { $0.translations.contains(translating(0.5)) }
        feed.finish()
        await settle(t)

        #expect(t.state?.translation == .failed("Offline HQ's English → Russian language pack isn't downloaded yet — download it from the banner above"))
        #expect(repo.prepared.isEmpty, "the lookup fetched the pack after the reader's attempt failed")
        #expect(repo.calls.isEmpty)
    }

    @Test("a lookup waiting for the reader's download lets go of it when cleared")
    func clearWhileWaitingForTheReader() async {
        let repo = repo(ready: { _ in false })
        let t = translator(repo)
        let released = Flag(false)
        let (reader, feed) = AsyncStream.makeStream(of: Float?.self)
        feed.onTermination = { _ in released.value = true }
        t.readerDownload = { _, _ in reader }
        let watch = Watch(t)

        pick(t, "run", provider: ON_DEVICE)
        feed.yield(0.5)
        await watch.until { $0.translations.contains(translating(0.5)) }
        t.clear()
        // Bounded: a follower a clear does not stop must fail this test, not hang the run.
        await eventually("the reader's progress is still followed") { released.value }
    }

    // MARK: - No download by a lookup (Plan 2D ruling T6-a)

    @Test("a missing pack fails the lookup with the pack's text, and nothing is downloaded")
    func missingPackFails() async {
        let repo = repo(prepareProgress: [0.5], ready: { _ in false })
        let t = translator(repo)

        pick(t, "run", provider: ON_DEVICE)
        await settle(t)

        #expect(t.state?.translation == .failed("Offline HQ's English → Russian language pack isn't downloaded yet — download it from the banner above"))
        #expect(repo.prepared.isEmpty, "a download was started: \(repo.prepared)")
    }

    @Test("when the reader can show no banner for the pair, the pack text names none; it is asked with the lookup's pair")
    func missingPackWithoutABanner() async {
        let repo = repo(ready: { _ in false })
        let t = translator(repo)
        var asked: [String] = []
        var shows = false
        t.readerShowsBanner = { s, tgt in
            asked.append("\(s.code)>\(tgt.code)")
            return shows
        }

        pick(t, "run", provider: ON_DEVICE)
        await settle(t)
        #expect(t.state?.translation == .failed("Offline HQ's English → Russian language pack isn't downloaded yet"))
        shows = true
        t.retry()
        await settle(t)
        #expect(t.state?.translation == .failed("Offline HQ's English → Russian language pack isn't downloaded yet — download it from the banner above"))
        #expect(asked == ["en>ru", "en>ru"])
        #expect(repo.prepared.isEmpty)
    }

    @Test("the pack text names the engine that would have answered, not the one chosen")
    func missingPackAfterFallback() async {
        let repo = repo(
            resolution: { p, _ in .fallback(requested: p, servedBy: ON_DEVICE, reason: .unsupportedPair) },
            ready: { _ in false })
        let t = translator(repo)

        pick(t, "run", provider: .deepl)
        await settle(t)

        #expect(t.state?.translation == .failed("Offline HQ's English → Russian language pack isn't downloaded yet — download it from the banner above"))
        #expect(repo.prepared.isEmpty)
    }

    @Test("the reader's download is asked at each request: a release joins one that started after the press")
    func releaseJoinsALaterReaderDownload() async {
        let installed = Flag(false)
        let repo = repo(prepareProgress: [0.5], ready: { _ in installed.value })
        let t = translator(repo)
        let (reader, feed) = AsyncStream.makeStream(of: Float?.self)
        var asked: [String] = []
        t.readerDownload = { s, tgt in
            asked.append("\(s.code)>\(tgt.code)")
            return asked.count == 1 ? nil : reader
        }

        pick(t, "run", provider: ON_DEVICE)
        await settle(t)
        #expect(t.state?.translation == .failed("Offline HQ's English → Russian language pack isn't downloaded yet — download it from the banner above"))

        t.dragTo(text: "run fast", start: 0, end: 8, type: .sentence)
        t.dragEnd()
        installed.value = true
        feed.finish()
        await settle(t)

        #expect(asked == ["en>ru", "en>ru"])
        #expect(t.state?.translation == ready("t:run fast"))
        #expect(repo.prepared.isEmpty, "a lookup prepared a pack")
    }

    @Test("a lookup refused for its pack translates on the release once the pack is here")
    func releaseAfterThePackArrived() async {
        let installed = Flag(false)
        let repo = repo(ready: { _ in installed.value })
        let t = translator(repo)

        pick(t, "run", provider: ON_DEVICE)
        await settle(t)
        #expect(t.state?.translation == .failed("Offline HQ's English → Russian language pack isn't downloaded yet — download it from the banner above"))
        installed.value = true

        t.dragTo(text: "run fast", start: 0, end: 8, type: .sentence)
        t.dragEnd()
        await settle(t)

        #expect(t.state?.translation == ready("t:run fast"))
    }

    @Test("a System pair that is not ready fails the lookup with what the system said, and nothing is downloaded",
          arguments: [
              (PairReadiness.missing, "System (Apple) needs the English and Russian languages — download them from the reader's banner"),
              (.unsupported, "System (Apple) doesn't support EN→RU"), (.noAnswer, "System translation took too long"),
          ])
    func systemNotReadyFails(_ answer: PairReadiness, _ text: String) async {
        let repo = repo(readiness: { _ in answer })
        let t = translator(repo)

        pick(t, "run", provider: .system)
        await settle(t)

        #expect(t.state?.translation == .failed(text))
        #expect(repo.prepared.isEmpty, "a download was started: \(repo.prepared)")
    }

    @Test("an answer for the long press is dropped once a handle moved")
    func answerDroppedAfterDrag() async {
        held.hold("run")
        let repo = repo()
        let t = translator(repo)
        let watch = Watch(t)

        pick(t, "run", start: 0, end: 3)
        await held.arrived("run")
        let request = t.requestTask!
        t.dragTo(text: "run fast", start: 0, end: 8, type: .sentence)
        held.answer("run")
        await held.left("run")
        await waitFor(request)

        #expect(t.state == WordSelection(word: "run fast", chapter: 0, paragraph: 1, start: 0, end: 8, type: .sentence, translation: .pending))
        #expect(!watch.translations.contains(ready("t:run")), "\(watch.history)")
    }

    @Test("clear during a request leaves no selection, and the late answer changes nothing")
    func clearThenLateAnswer() async {
        held.hold("run")
        let repo = repo()
        let t = translator(repo)
        let watch = Watch(t)

        pick(t, "run")
        await held.arrived("run")
        let request = t.requestTask!
        t.clear()
        let afterClear = watch.history
        held.answer("run")
        await held.left("run")
        await waitFor(request)

        #expect(t.state == nil)
        #expect(watch.history == afterClear, "\(watch.history)")
    }

    @Test("onChange fires once per change of the state")
    func onChangeOncePerChange() async {
        let repo = repo()
        let t = translator(repo)
        let watch = Watch(t)

        pick(t, "run")
        await settle(t)
        t.dragEnd()          // no drag since the answer: no change
        t.clear()
        t.clear()            // already empty: no change

        let selection = WordSelection(word: "run", chapter: 0, paragraph: 1, start: 0, end: 3, type: .word, translation: translating())
        var answered = selection
        answered.translation = ready("t:run")
        #expect(watch.history == [selection, answered, nil])
    }

    // MARK: - Retry and the reader's recovery (batch 2, A3 and A4)

    @Test("Retry asks a failed lookup again once, the same way, and shows Translating while it runs")
    func retryAsksAgain() async {
        let repo = ScriptedTranslationRepository(transientFailures: ["run": 1], onTranslate: { [held] in await held.onTranslate($0) })
        let t = translator(repo)
        pick(t, "run")
        await settle(t)
        guard case .failed = t.state?.translation else {
            Issue.record("not failed: \(String(describing: t.state))")
            return
        }
        held.hold("run")

        t.retry()
        #expect(t.state?.translation == translating(), "the bubble's loading state at once")
        await held.arrived("run")
        t.retry()
        held.answer("run")
        await settle(t)

        #expect(t.state?.translation == ready("t:run"))
        #expect(repo.calls == ["run", "run"], "one request per Retry, none while loading")
        #expect(repo.served == [SEL_PAID, SEL_PAID])
        #expect(repo.prepared.isEmpty)
    }

    @Test("no Retry for a translation or a selection that is not looked up")
    func retryOnlyWhenFailed() async {
        let repo = repo()
        let t = translator(repo)
        pick(t, "run")
        await settle(t)
        t.retry()
        await settle(t)
        #expect(repo.calls == ["run"])
        #expect(t.state?.translation == ready("t:run"))

        t.select(
            word: "Brief", chapter: 0, paragraph: 1, start: 0, end: 5, source: nil, target: .russian, provider: SEL_PAID,
            type: .word, untranslatable: "German paragraph")
        await settle(t)
        let watch = Watch(t)
        t.retry()
        t.readerRecovered(source: .english, target: .russian)
        await settle(t)
        #expect(repo.calls == ["run"])
        #expect(watch.history.isEmpty, "an unavailable selection was asked again: \(watch.history)")
        #expect(t.state?.translation == .unavailable("German paragraph"))
    }

    @Test("Retry after a missing pack never prepares it; with the pack there it translates")
    func retryMissingPack() async {
        let installed = Flag(false)
        let repo = repo(prepareProgress: [0.5], ready: { _ in installed.value })
        let t = translator(repo)
        let packMissing = SelectionTranslation.failed(
            "Offline HQ's English → Russian language pack isn't downloaded yet — download it from the banner above")
        pick(t, "run", provider: ON_DEVICE)
        await settle(t)
        #expect(t.state?.translation == packMissing)

        t.retry()
        await settle(t)
        #expect(t.state?.translation == packMissing)
        installed.value = true
        t.retry()
        await settle(t)

        #expect(t.state?.translation == ready("t:run"))
        #expect(repo.prepared.isEmpty, "a Retry prepared the pack")
    }

    @Test("the reader's recovery of the same pair asks a failed lookup again once; another pair asks nothing")
    func recoveryAsksAgain() async {
        let repo = ScriptedTranslationRepository(transientFailures: ["run": 1])
        let t = translator(repo)
        pick(t, "run")
        await settle(t)
        #expect(repo.calls == ["run"])

        t.readerRecovered(source: .german, target: .russian)
        t.readerRecovered(source: .english, target: .german)
        await settle(t)
        #expect(repo.calls == ["run"], "another pair's recovery asked again")
        guard case .failed = t.state?.translation else {
            Issue.record("not failed: \(String(describing: t.state))")
            return
        }

        t.readerRecovered(source: .english, target: .russian)
        #expect(t.state?.translation == translating())
        await settle(t)
        #expect(t.state?.translation == ready("t:run"))
        t.readerRecovered(source: .english, target: .russian)
        await settle(t)
        #expect(repo.calls == ["run", "run"], "a recovery asked again for a translated selection")
    }

    @Test("a lookup that fails again after a recovery waits for the next one: no loop")
    func secondFailureWaits() async {
        let repo = ScriptedTranslationRepository(transientFailures: ["run": 2])
        let t = translator(repo)
        pick(t, "run")
        await settle(t)

        t.readerRecovered(source: .english, target: .russian)
        await settle(t)
        // Bounded: a loop would ask again on its own here.
        for _ in 0..<20 { await Task.yield() }
        await settle(t)
        #expect(repo.calls == ["run", "run"])
        guard case .failed = t.state?.translation else {
            Issue.record("not failed: \(String(describing: t.state))")
            return
        }

        t.readerRecovered(source: .english, target: .russian)
        await settle(t)
        #expect(repo.calls == ["run", "run", "run"])
        #expect(t.state?.translation == ready("t:run"))
    }

    // MARK: - A request cancelled before its task runs (fix round 1)

    /// The source language of every segment the use case started: its work resolves the provider
    /// first, synchronously, so a stream that was created shows up here even when its work is
    /// cancelled before it reaches `translate`.
    private func resolvingRepo(_ resolved: WriteLog) -> ScriptedTranslationRepository {
        repo(resolution: { p, source in
            resolved.append(source.code)
            return .ready(p)
        })
    }

    /// A German lookup cancelled in the same turn, then an English one run to its end: the English
    /// request is the barrier after which a started German segment would have resolved.
    private func select(_ t: SelectionTranslator, _ word: String, _ source: Language) {
        t.select(word: word, chapter: 0, paragraph: 1, start: 0, end: word.utf16.count, source: source, target: .russian, provider: SEL_PAID)
    }

    @Test("a selection replaced in the same turn never reaches the translator")
    func replacedInSameTurn() async {
        let resolved = WriteLog()
        let repo = resolvingRepo(resolved)
        let t = translator(repo)

        select(t, "a", .german)
        let first = t.requestTask!
        select(t, "b", .english)
        await waitFor(first)
        await settle(t)

        // Without the guard the replaced request's work only sometimes gets as far as `translate`
        // before it sees the cancel; it always resolves first, so `resolved` is the dependable witness.
        #expect(repo.calls == ["b"])
        #expect(resolved.entries == ["en"], "the replaced request started its segment: \(resolved.entries)")
    }

    @Test("a selection cleared in the same turn never reaches the translator")
    func clearedInSameTurn() async {
        let resolved = WriteLog()
        let repo = resolvingRepo(resolved)
        let t = translator(repo)

        select(t, "a", .german)
        let first = t.requestTask!
        t.clear()
        await waitFor(first)
        select(t, "b", .english)
        await settle(t)

        #expect(resolved.entries == ["en"], "the cleared request started its segment: \(resolved.entries)")
    }

    @Test("a selection dragged in the same turn never reaches the translator")
    func draggedInSameTurn() async {
        let resolved = WriteLog()
        let repo = resolvingRepo(resolved)
        let t = translator(repo)

        select(t, "a", .german)
        let first = t.requestTask!
        t.dragTo(text: "a b", start: 0, end: 3, type: .sentence)
        await waitFor(first)
        select(t, "b", .english)
        await settle(t)

        #expect(resolved.entries == ["en"], "the dragged request started its segment: \(resolved.entries)")
    }
}

/// A Bool the test flips while the translator reads it from another task.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool
    init(_ value: Bool) { _value = value }
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
