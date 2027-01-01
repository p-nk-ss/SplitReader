import Foundation
import Synchronization
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// A call the test holds inside the repository: `arrived` opens when it starts, it returns once
/// `release` is opened (Kotlin: `CompletableDeferred` gates).
private final class Hold: Sendable {
    let arrived = Gate()
    let release = Gate()
}

/// A count shared with a `@Sendable` closure.
private final class CallCounter: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    /// Counts one more and returns the new count.
    func next() -> Int { value.withLock { $0 += 1; return $0 } }
    func reset() { value.withLock { $0 = 0 } }
}

/// `ReaderTranslationEngineTest.kt`'s `FakeRepo`: translates to "<target code>:<text>", can fail,
/// throw a stray `CancellationError`, or hold chosen calls; records every call, how many run at once,
/// and whether a call returned into a cancelled task. `prepare` yields `prepareProgress`, the first
/// value of a `prepare` started while `ready` says false held by `holdFetch`; a text in `repairOnce`
/// throws `OfflinePackRepairNeededError` at its first call, and the next `prepare` (the repair)
/// yields `repairProgress` instead, held after its first value by `holdRepairPrepare`.
private final class EngineRepo: TranslationRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var _resolution: @Sendable (TranslationProvider) -> Resolution = { .ready($0) }
    private var _resolveCalls = 0
    private var _calls: [(text: String, target: Language)] = []
    private var _failOn: Set<String> = []
    private var _cancelOn: Set<String> = []
    private var holds: [String: [Hold]] = [:]
    private var inFlight = 0
    private var _maxInFlight = 0
    private var _returnedCancelled: [String: Bool] = [:]
    private var returnGates: [String: Gate] = [:]
    private var _ready: @Sendable (Language) -> Bool = { _ in true }
    private var _prepareProgress: [Float] = []
    private var _repairProgress: [Float] = []
    private var _repairOnce: Set<String> = []
    private var repairPending = false
    private var repairHold: Hold?
    private var fetchHold: Hold?
    private var readyHolds: [Language: Hold] = [:]

    /// Far above any test's legitimate call count: past it the engine re-plans forever.
    private static let RUNAWAY_LIMIT = 3_000

    var resolution: @Sendable (TranslationProvider) -> Resolution {
        get { lock.withLock { _resolution } }
        set { lock.withLock { _resolution = newValue } }
    }
    var failOn: Set<String> {
        get { lock.withLock { _failOn } }
        set { lock.withLock { _failOn = newValue } }
    }
    var cancelOn: Set<String> {
        get { lock.withLock { _cancelOn } }
        set { lock.withLock { _cancelOn = newValue } }
    }
    var ready: @Sendable (Language) -> Bool {
        get { lock.withLock { _ready } }
        set { lock.withLock { _ready = newValue } }
    }
    var prepareProgress: [Float] {
        get { lock.withLock { _prepareProgress } }
        set { lock.withLock { _prepareProgress = newValue } }
    }
    var repairProgress: [Float] {
        get { lock.withLock { _repairProgress } }
        set { lock.withLock { _repairProgress = newValue } }
    }
    var repairOnce: Set<String> {
        get { lock.withLock { _repairOnce } }
        set { lock.withLock { _repairOnce = newValue } }
    }
    var resolveCalls: Int { lock.withLock { _resolveCalls } }

    /// Holds the next `prepare` of a language `ready` says is missing, after its first value.
    func holdFetch() -> Hold {
        let h = Hold()
        lock.withLock { fetchHold = h }
        return h
    }

    /// Holds the next `readiness` of `language` after its answer was read, before it returns.
    func holdReady(_ language: Language) -> Hold {
        let h = Hold()
        lock.withLock { readyHolds[language] = h }
        return h
    }

    /// Holds the repair's `prepare` after its first value.
    func holdRepairPrepare() -> Hold {
        let h = Hold()
        lock.withLock { repairHold = h }
        return h
    }
    var texts: [String] { lock.withLock { _calls.map(\.text) } }
    var maxInFlight: Int { lock.withLock { _maxInFlight } }
    var counts: [String: Int] { texts.reduce(into: [:]) { $0[$1, default: 0] += 1 } }

    /// Holds the next call of `text` not held yet (one hold per call, in order).
    func hold(_ text: String) -> Hold {
        let h = Hold()
        lock.withLock { holds[text, default: []].append(h) }
        return h
    }

    /// Waits until a call of `text` into `target` has returned; true when it returned into a
    /// cancelled task.
    func returned(_ text: String, into target: Language = .russian) async -> Bool {
        let key = "\(target.rawValue):\(text)"
        await waitUnlessTimedOut(returnGate(key))
        return lock.withLock { _returnedCancelled[key] ?? false }
    }

    private func returnGate(_ text: String) -> Gate {
        lock.withLock {
            if let gate = returnGates[text] { return gate }
            let gate = Gate()
            returnGates[text] = gate
            return gate
        }
    }

    func resolve(_ p: TranslationProvider, _ s: Language, _ t: Language) -> Resolution {
        let resolution = lock.withLock { () -> @Sendable (TranslationProvider) -> Resolution in
            _resolveCalls += 1
            return _resolution
        }
        return resolution(p)
    }

    func translate(_ text: String, _ s: Language, _ t: Language, _ p: TranslationProvider) async throws -> String {
        let (held, fails, strayCancel, repair, count) = lock.withLock { () -> (Hold?, Bool, Bool, Bool, Int) in
            _calls.append((text, t))
            inFlight += 1
            _maxInFlight = max(_maxInFlight, inFlight)
            let held = holds[text]?.isEmpty == false ? holds[text]!.removeFirst() : nil
            let repair = _repairOnce.remove(text) != nil
            if repair { repairPending = true }
            return (held, _failOn.contains(text), _cancelOn.contains(text), repair, _calls.count)
        }
        if count > Self.RUNAWAY_LIMIT {
            if count == Self.RUNAWAY_LIMIT + 1 { Issue.record("runaway engine: >\(Self.RUNAWAY_LIMIT) calls, last=\(text)") }
            await waitUnlessTimedOut(Gate()) // parks until cancelled
        }
        if let held {
            held.arrived.open()
            await held.release.wait()
        }
        let cancelled = Task.isCancelled
        let key = "\(t.rawValue):\(text)"
        lock.withLock {
            inFlight -= 1
            _returnedCancelled[key] = cancelled
        }
        returnGate(key).open()
        if fails { throw URLError(.notConnectedToInternet) }
        if repair { throw OfflinePackRepairNeededError(pair: ModelPair(source: s, target: t)!) }
        // What a provider's own timeout or a cancelled inner task throws while the caller is active.
        if strayCancel { throw CancellationError() }
        return "\(t.rawValue):\(text)"
    }

    func prepare(_ s: Language, _ t: Language, _ p: TranslationProvider) -> AsyncThrowingStream<Float, any Error> {
        let missing = !ready(s)
        let (values, held) = lock.withLock { () -> ([Float], Hold?) in
            guard repairPending else {
                guard missing, let held = fetchHold else { return (_prepareProgress, nil) }
                fetchHold = nil
                return (_prepareProgress, held)
            }
            repairPending = false
            defer { repairHold = nil }
            return (_repairProgress, repairHold)
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                for (i, value) in values.enumerated() {
                    continuation.yield(value)
                    if i == 0, let held {
                        held.arrived.open()
                        await waitUnlessTimedOut(held.release)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func readiness(_ s: Language, _ t: Language, _ p: TranslationProvider) async -> PairReadiness {
        let answer: PairReadiness = ready(s) ? .installed : .missing
        if let held = lock.withLock({ readyHolds.removeValue(forKey: s) }) {
            held.arrived.open()
            await waitUnlessTimedOut(held.release)
        }
        return answer
    }

    func cachedCount() -> AsyncStream<Int> { AsyncStream { $0.yield(0) } }

    func clearCache() async {}
}

/// Waits for `gate`; the test's time limit (which cancels the test) ends the wait too.
private func waitUnlessTimedOut(_ gate: Gate) async {
    await withTaskCancellationHandler { await gate.wait() } onCancel: { gate.open() }
}

/// `task`'s value; the test's time limit cancels the task (else a task that never ends hangs the run).
private func valueUnlessTimedOut<T: Sendable>(_ task: Task<T, Never>) async -> T {
    await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
}

/// Chapter c has `sizes[c]` paragraphs named "<prefix><c>p<i>".
private func book(_ sizes: Int..., prefix: String = "c") -> Book {
    Book(
        title: "T", author: "A",
        chapters: sizes.enumerated().map { c, n in
            Chapter(index: c, title: "C\(c)", paragraphs: (0..<n).map { "\(prefix)\(c)p\($0)" })
        },
        filePath: "b"
    )
}

private func p(_ chapter: Int, _ paragraph: Int) -> ReadingPosition { ReadingPosition(chapter: chapter, paragraph: paragraph) }

/// Kotlin's `PAID` is Quick Translate: a network engine (gated while the pane is hidden).
private let NETWORK = TranslationProvider.quickTranslate
/// The on-device engine (Kotlin's `FREE`, ML Kit there).
private let ON_DEVICE = TranslationProvider.bergamot

private func engine(_ repo: EngineRepo, detector: any LanguageDetector = NoDetector()) -> ReaderTranslationEngine {
    ReaderTranslationEngine(translateText: TranslateTextUseCase(
        repository: repo, paragraphLanguage: ParagraphLanguage(detector: detector), sleep: RecordingSleep().sleep
    ))
}

/// The engine's current snapshot (the first value of a new `updates()` stream).
private func current(_ e: ReaderTranslationEngine) async -> TranslationUpdate {
    for await update in e.updates() { return update }
    Issue.record("updates() ended without a value")
    return TranslationUpdate()
}

private func text(_ e: ReaderTranslationEngine, _ chapter: Int, _ paragraph: Int) async -> String? {
    let chapterTexts = await current(e).translations[chapter]
    return chapterTexts.flatMap { $0.indices.contains(paragraph) ? $0[paragraph] : nil }
}

private func isError(_ state: TranslationState) -> Bool { state.isError }

/// `ReaderTranslationEngineTest.kt`, E1–E16 under their Kotlin names (`settle()` is `whenIdle()`:
/// it returns once no segment runs), then the cases of the plan's Review Focus 2.
@Suite(.timeLimit(.minutes(1))) struct ReaderTranslationEngineTests {

    @Test("E1 a target change retranslates the whole remembered viewport, not one anchor paragraph")
    func e1() async {
        let repo = EngineRepo()
        let e = engine(repo)
        await e.open(book: book(20), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 9))
        await e.whenIdle()

        await e.settingsChanged(target: .german, provider: NETWORK, paneVisible: true)
        await e.whenIdle()

        for i in 0...9 { #expect(await text(e, 0, i) == "de:c0p\(i)", "paragraph \(i)") }
    }

    /// Cancellation alone keeps the old result out here; the epoch check is defence-in-depth for a
    /// result already handed over before the cancel and is not demonstrated (as on Android).
    @Test("E2 no old-language text survives a target change made while a segment is in flight")
    func e2() async {
        let repo = EngineRepo()
        let held = repo.hold("c0p0")
        let e = engine(repo)
        await e.open(book: book(5), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 0))
        await waitUnlessTimedOut(held.arrived) // c0p0 (ru) is now held inside the repository

        await e.settingsChanged(target: .german, provider: NETWORK, paneVisible: true)
        held.release.open()
        #expect(await repo.returned("c0p0"), "the old segment was not cancelled")
        await e.whenIdle()

        let all = await current(e).translations.values.flatMap { $0 }.filter { !$0.isEmpty }
        #expect(!all.contains { $0.hasPrefix("ru:") }, "old-language text leaked: \(all)")
        #expect(await text(e, 0, 0) == "de:c0p0")
    }

    @Test("E3 fillChapter sends every paragraph to the repository exactly once")
    func e3() async {
        let repo = EngineRepo()
        let e = engine(repo)
        await e.open(book: book(30), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await e.whenIdle()
        await e.fillChapter(0)
        await e.whenIdle()

        let counts = repo.counts
        for i in 0..<30 { #expect(counts["c0p\(i)"] == 1, "c0p\(i)") }
    }

    @Test("E4 a fillChapter failure is shown in the banner")
    func e4() async {
        let repo = EngineRepo()
        repo.failOn = ["c0p20"]
        let e = engine(repo)
        await e.open(book: book(30), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await e.whenIdle()
        await e.fillChapter(0)
        await e.whenIdle()

        let state = await current(e).state
        #expect(isError(state), "banner: \(state)")
    }

    @Test("E5 a new viewport during a chapter fill is translated before the rest of the chapter")
    func e5() async {
        let repo = EngineRepo()
        let e = engine(repo)
        await e.open(book: book(40), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await e.whenIdle() // 0..12 done (visible + lookahead)

        let held = repo.hold("c0p13")
        await e.fillChapter(0)
        await waitUnlessTimedOut(held.arrived) // the first fill chunk (13..20) is held at c0p13
        await e.viewport(start: p(0, 30), end: p(0, 34))
        held.release.open()
        await e.whenIdle()

        let order = repo.texts
        let visible = order.firstIndex(of: "c0p30")
        let fill = order.firstIndex(of: "c0p21")
        #expect(visible != nil && fill != nil && visible! < fill!, "visible c0p30 must come before fill c0p21: \(order)")
    }

    @Test("E6 retry after a visible-window failure translates everything and clears the error")
    func e6() async {
        let repo = EngineRepo()
        repo.failOn = ["c0p3"]
        let e = engine(repo)
        await e.open(book: book(10), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 5))
        await e.whenIdle()
        #expect(isError(await current(e).state))

        repo.failOn = []
        await e.retry()
        await e.whenIdle()

        #expect(await current(e).state == .idle)
        for i in 0...5 { #expect(await text(e, 0, i) == "ru:c0p\(i)") }
    }

    @Test("E7 a background failure stays silent, pauses background work, and the next viewport resumes it")
    func e7() async {
        let repo = EngineRepo()
        repo.failOn = ["c0p16"] // inside the lookahead of window 10..14
        let e = engine(repo)
        await e.open(book: book(30), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 10), end: p(0, 14))
        await e.whenIdle()

        let state = await current(e).state
        #expect(!isError(state), "banner must stay quiet: \(state)")
        #expect(!repo.texts.contains("c0p6"), "lookbehind must wait after a background failure")
        #expect(repo.counts["c0p16"] == 1, "the failed background paragraph must not be retried before the next event")

        repo.failOn = []
        await e.viewport(start: p(0, 10), end: p(0, 14))
        await e.whenIdle()
        #expect(await text(e, 0, 6) == "ru:c0p6")
        #expect(await text(e, 0, 16) == "ru:c0p16")
    }

    @Test("E8 a network engine is silent while the pane is hidden, keeps its work, and an on-device engine is not gated")
    func e8() async {
        let repo = EngineRepo()
        let e = engine(repo)
        await e.open(book: book(20), source: .english, target: .russian, provider: NETWORK, paneVisible: false)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await e.whenIdle()
        #expect(repo.texts.isEmpty, "no network calls while hidden: \(repo.texts)")

        await e.settingsChanged(target: .russian, provider: NETWORK, paneVisible: true)
        await e.whenIdle()
        #expect(await text(e, 0, 0) == "ru:c0p0")

        let before = repo.texts.count
        await e.settingsChanged(target: .russian, provider: NETWORK, paneVisible: false)
        await e.viewport(start: p(0, 15), end: p(0, 19))
        await e.whenIdle()
        #expect(repo.texts.count == before, "nothing translated while hidden")
        #expect(await text(e, 0, 0) == "ru:c0p0", "hiding keeps finished work")

        await e.settingsChanged(target: .russian, provider: NETWORK, paneVisible: true)
        await e.whenIdle()
        #expect(await text(e, 0, 15) == "ru:c0p15")
        #expect(repo.counts.values.allSatisfy { $0 == 1 }, "nothing translated twice: \(repo.counts)")

        let onDeviceRepo = EngineRepo()
        let onDevice = engine(onDeviceRepo)
        await onDevice.open(book: book(5), source: .english, target: .russian, provider: ON_DEVICE, paneVisible: false)
        await onDevice.viewport(start: p(0, 0), end: p(0, 1))
        await onDevice.whenIdle()
        #expect(await text(onDevice, 0, 0) == "ru:c0p0")
    }

    @Test("E9 concurrent calls from other threads leave a coherent state")
    func e9() async {
        let repo = EngineRepo()
        let e = engine(repo)
        await e.open(book: book(60), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await withTaskGroup(of: Void.self) { group in
            // Viewports start at 10 so none coincides with open's default START window (0..8).
            for i in 0..<50 {
                group.addTask { await e.viewport(start: p(0, i + 10), end: p(0, i + 10)) }
            }
        }
        await e.whenIdle()

        let counts = repo.counts
        #expect(counts.values.allSatisfy { $0 == 1 }, "no paragraph translated twice: \(counts)")
        let snapshot = await current(e).translations[0] ?? []
        for name in counts.keys {
            let i = Int(name.dropFirst(3))!
            #expect(snapshot.indices.contains(i) && snapshot[i] == "ru:\(name)")
        }
        // Whichever viewport the engine saw last, its whole window (look-behind 4, look-ahead 8) is done.
        let windowDone = (10...59).contains { v in
            ((v - 4)...min(v + 8, 59)).allSatisfy { snapshot.indices.contains($0) && snapshot[$0] == "ru:c0p\($0)" }
        }
        #expect(windowDone, "no viewport's window was translated: \(counts)")
    }

    /// The "before open" half cannot be made to fail: `step` returns without a book, so even an
    /// engine that applied those events would ask nothing. Only "a new open starts clean" is
    /// demonstrated (by skipping `discardTranslations` in `open`).
    @Test("E10 calls before open are harmless and a new open starts clean")
    func e10() async {
        let repo = EngineRepo()
        let e = engine(repo)
        await e.viewport(start: p(0, 0), end: p(0, 3))
        await e.fillChapter(0)
        await e.retry()
        await e.whenIdle()
        #expect(repo.texts.isEmpty)

        await e.open(book: book(5), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 1))
        await e.whenIdle()
        #expect(await text(e, 0, 0) == "ru:c0p0")

        await e.open(book: book(3), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.whenIdle()
        // The new open resets the viewport to START, so the new book's 3 paragraphs (window +
        // lookahead) are translated, and nothing of the old 5-paragraph chapter may remain.
        #expect(await current(e).translations == [0: ["ru:c0p0", "ru:c0p1", "ru:c0p2"]])
    }

    @Test("E11 hiding the pane with a network provider cancels the running segment")
    func e11() async {
        let repo = EngineRepo()
        let held = repo.hold("c0p1")
        let e = engine(repo)
        await e.open(book: book(20), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await waitUnlessTimedOut(held.arrived) // the visible segment 1..4 is held at c0p1

        await e.settingsChanged(target: .russian, provider: NETWORK, paneVisible: false)
        held.release.open()
        // A call returning into a cancelled task is the use case's last: it asks nothing more.
        #expect(await repo.returned("c0p1"), "the running segment was not cancelled")
        await e.whenIdle()

        let texts = repo.texts
        for i in 2...4 { #expect(!texts.contains("c0p\(i)"), "c0p\(i) requested after the pane was hidden: \(texts)") }
        #expect(await text(e, 0, 0) == "ru:c0p0", "finished work is kept")
    }

    /// A `CancellationError` from below while the segment's own task is still active (a provider's
    /// timeout, a cancelled inner task) ends the use case's stream silently: the segment stopped
    /// short, which must be a failure, not a wedged engine or the same paragraph asked forever.
    @Test("E12 a stray cancellation from the provider is an error, not a wedged engine")
    func e12() async {
        let repo = EngineRepo()
        repo.cancelOn = ["c0p2"]
        let e = engine(repo)
        await e.open(book: book(10), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await e.whenIdle()
        let state = await current(e).state
        #expect(state == .transientError("Translation failed"), "banner: \(state)")

        repo.cancelOn = []
        await e.retry()
        await e.whenIdle()
        for i in 0...4 { #expect(await text(e, 0, i) == "ru:c0p\(i)") }
        #expect(await current(e).state == .idle)
    }

    @Test("E13 invalidate discards translations and retranslates the remembered viewport")
    func e13() async {
        let repo = EngineRepo()
        let e = engine(repo)
        await e.open(book: book(20), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await e.whenIdle()
        for i in 0...4 { #expect(await text(e, 0, i) == "ru:c0p\(i)", "precondition") }

        await e.invalidate()
        await e.whenIdle()

        let counts = repo.counts
        for i in 0...4 { #expect(counts["c0p\(i)"] == 2, "c0p\(i) requested again after invalidate: \(counts)") }
        for i in 0...4 { #expect(await text(e, 0, i) == "ru:c0p\(i)") }
    }

    @Test("E14 open seeds the restored position — the first request is the restored paragraph, not the book start")
    func e14() async {
        let repo = EngineRepo()
        let e = engine(repo)
        await e.open(book: book(40), source: .english, target: .russian, provider: NETWORK, paneVisible: true, start: p(0, 30))
        await e.whenIdle()

        let texts = repo.texts
        #expect(texts.first == "c0p30", "first request: \(texts)")
        #expect(!texts.contains("c0p0"), "the book start was requested: \(texts)")
    }

    @Test("E16 a persistent error survives a new viewport, a transient one is retried")
    func e16() async {
        // Not configured fails before any translate call, so counting resolve() (one per segment
        // launched) is the witness that nothing was asked again.
        let repo = EngineRepo()
        repo.resolution = { .notConfigured($0) }
        let e = engine(repo)
        await e.open(book: book(30), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await e.whenIdle()
        // The published error keeps `persistent` and `short` (Android drops them).
        let name = NETWORK.displayName
        #expect(await current(e).state == .error(
            message: "\(name) API key isn't set — tap Switch translator to add it",
            persistent: true,
            short: "\(name) API key isn't set"
        ))
        let afterFirst = repo.resolveCalls

        await e.viewport(start: p(0, 10), end: p(0, 14))
        await e.whenIdle()
        #expect(isError(await current(e).state), "persistent error must stay")
        #expect(repo.resolveCalls == afterFirst, "a persistent error must not trigger a new attempt")
        #expect(repo.texts.isEmpty)

        let net = EngineRepo()
        net.failOn = ["c0p1"] // transient (no internet)
        let t = engine(net)
        await t.open(book: book(30), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await t.viewport(start: p(0, 0), end: p(0, 4))
        await t.whenIdle()
        #expect(isError(await current(t).state))

        net.failOn = []
        await t.viewport(start: p(0, 1), end: p(0, 5))
        await t.whenIdle()
        #expect(await text(t, 0, 1) == "ru:c0p1")
    }

    @Test("E15 a fallback notice is published and cleared by a target change")
    func e15() async {
        let repo = EngineRepo()
        repo.resolution = { .fallback(requested: $0, servedBy: .bergamot, reason: .unsupportedPair) }
        let e = engine(repo)
        await e.open(book: book(5), source: .english, target: .hindi, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 1))
        await e.whenIdle()
        #expect(await current(e).notice == .fallbackNotice(requested: NETWORK, servedBy: .bergamot, reason: .unsupportedPair))

        repo.resolution = { .ready($0) }
        await e.settingsChanged(target: .german, provider: NETWORK, paneVisible: true)
        await e.whenIdle()
        #expect(await current(e).notice == nil)
    }

    // MARK: - Review Focus 2: the language changes under running work

    @Test("shutdown mid-segment leaves no running task and publishes nothing more")
    func shutdownMidSegment() async {
        let repo = EngineRepo()
        let held = repo.hold("c0p1")
        let e = engine(repo)
        await e.open(book: book(20), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await waitUnlessTimedOut(held.arrived)
        let stream = e.updates()
        let consumer = Task {
            var seen: [TranslationUpdate] = []
            for await update in stream { seen.append(update) }
            return seen
        }
        let atShutdown = await current(e)

        await e.shutdown()
        #expect(await !e.isRunning)
        held.release.open()
        #expect(await repo.returned("c0p1"), "the running segment was not cancelled")
        let seen = await valueUnlessTimedOut(consumer) // ends only if shutdown finished the stream
        #expect(!Task.isCancelled, "shutdown did not end the updates stream: the time limit did")

        #expect(seen.last == atShutdown, "\(seen)")
        #expect(!seen.contains { ($0.translations[0] ?? []).contains("ru:c0p1") })
        let calls = repo.texts
        await e.open(book: book(3, prefix: "x"), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 2))
        await e.retry()
        #expect(await !e.isRunning)
        #expect(repo.texts == calls, "a call after shutdown started work")
        var later: [TranslationUpdate] = []
        for await update in e.updates() { later.append(update) }
        #expect(later == [atShutdown], "a stream opened after shutdown gives the last value and ends")
    }

    @Test("open of another book mid-segment shows nothing of the first")
    func openAnotherBookMidSegment() async {
        let repo = EngineRepo()
        let held = repo.hold("a0p1")
        let e = engine(repo)
        await e.open(book: book(10, prefix: "a"), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await waitUnlessTimedOut(held.arrived)
        #expect(await text(e, 0, 0) == "ru:a0p0", "precondition: the first book's text was shown")

        await e.open(book: book(3, prefix: "b"), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        held.release.open()
        #expect(await repo.returned("a0p1"), "the first book's segment was not cancelled")
        await e.whenIdle()

        let now = await current(e)
        #expect(now.translations == [0: ["ru:b0p0", "ru:b0p1", "ru:b0p2"]])
        #expect(now.notes.isEmpty)
        #expect(repo.texts.filter { $0.hasPrefix("a") } == ["a0p0", "a0p1"])
    }

    @Test("1,000 viewport calls in a row start at most one segment at a time")
    func thousandViewports() async {
        let repo = EngineRepo()
        let held = repo.hold("c0p0")
        let e = engine(repo)
        await e.open(book: book(1_100), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await waitUnlessTimedOut(held.arrived)
        for i in 0..<1_000 { await e.viewport(start: p(0, i + 50), end: p(0, i + 50)) }
        held.release.open()
        await e.whenIdle()

        #expect(repo.maxInFlight == 1, "segments ran at once")
        #expect(repo.counts.values.allSatisfy { $0 == 1 }, "a paragraph was asked twice")
        #expect(await text(e, 0, 1_049) == "ru:c0p1049", "the last viewport was not translated")
    }

    /// The cancelled segment's done reaches the engine while its successor is held. The yields only
    /// give it the chance to arrive first; the correct engine passes whatever the order.
    @Test("a cancelled segment's done does not end its successor")
    func staleDoneIgnored() async {
        let repo = EngineRepo()
        let old = repo.hold("c0p0")
        let successor = repo.hold("c0p0")
        let e = engine(repo)
        await e.open(book: book(1), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await waitUnlessTimedOut(old.arrived)
        await e.settingsChanged(target: .german, provider: NETWORK, paneVisible: true)
        await waitUnlessTimedOut(successor.arrived)
        for _ in 0..<1_000 { await Task.yield() }
        successor.release.open()
        old.release.open()
        _ = await repo.returned("c0p0")
        await e.whenIdle()

        #expect(repo.counts["c0p0"] == 2, "the successor was started twice: \(repo.texts)")
        #expect(await text(e, 0, 0) == "de:c0p0")
    }

    /// In Swift a segment task suspended at its `await send(.partial…)` delivers after the reset that
    /// cancelled it; cancellation cannot stop it, only the epoch. The partial is handed over directly:
    /// the race that produces it cannot be ordered from a test.
    @Test("a partial of an old epoch arriving after a reset never reaches the published state")
    func staleEpochPartialDropped() async {
        let repo = EngineRepo()
        let e = engine(repo)
        await e.open(book: book(3), source: .english, target: .russian, provider: NETWORK, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 0))
        await e.whenIdle()
        #expect(await text(e, 0, 0) == "ru:c0p0", "precondition")
        let old = await e.epoch
        let successor = repo.hold("c0p0")

        await e.settingsChanged(target: .german, provider: NETWORK, paneVisible: true)
        await waitUnlessTimedOut(successor.arrived) // the German segment runs; nothing translated yet
        await e.send(.partial(epoch: old, seq: 0, chapter: 0, index: 0, text: "ru:c0p0", note: nil))

        let now = await current(e)
        #expect(now.translations.values.flatMap { $0 }.allSatisfy { $0.isEmpty }, "old-language text published: \(now.translations)")
        successor.release.open()
        await e.whenIdle()
        #expect(await text(e, 0, 0) == "de:c0p0")
    }

    @Test("languageReady translates the paragraphs that waited for that language's pack")
    func languageReadyRetranslates() async {
        let german = "de: " + String(repeating: "Wort ", count: 20)
        let repo = EngineRepo()
        repo.ready = { $0 != .german }
        let e = engine(repo, detector: ByPrefixDetector())
        let book = Book(title: "T", author: "A", chapters: [Chapter(index: 0, title: "C0", paragraphs: ["c0p0", german, "c0p2"])], filePath: "b")
        await e.open(book: book, source: .english, target: .russian, provider: ON_DEVICE, paneVisible: true)
        await e.whenIdle()
        #expect(await current(e).notes == [0: [1: .needsModel(.german, ON_DEVICE)]], "precondition")

        repo.ready = { _ in true }
        await e.languageReady(.german)
        await e.whenIdle()

        let now = await current(e)
        #expect(now.translations[0]?[1] == "ru:\(german)")
        #expect(now.notes == [0: [1: .translatedFrom(.german)]])
    }

    /// 2B: the pack arrives while a segment that has just found it missing is still running. That
    /// segment's "needs model" is stale: dropped, the paragraph is planned again and translated.
    @Test("a needs-model answer from a segment launched before languageReady is dropped and the paragraph translated")
    func languageReadyDuringTheSegment() async {
        let german = "de: " + String(repeating: "Wort ", count: 20)
        let repo = EngineRepo()
        repo.ready = { $0 != .german }
        let checked = repo.holdReady(.german)
        let e = engine(repo, detector: ByPrefixDetector())
        let book = Book(title: "T", author: "A", chapters: [Chapter(index: 0, title: "C0", paragraphs: ["c0p0", german, "c0p2"])], filePath: "b")
        await e.open(book: book, source: .english, target: .russian, provider: ON_DEVICE, paneVisible: true)
        await waitUnlessTimedOut(checked.arrived)  // the segment found German missing

        repo.ready = { _ in true }
        await e.languageReady(.german)
        checked.release.open()  // its "needs model" reaches the engine after the pack
        await e.whenIdle()

        let now = await current(e)
        #expect(now.translations[0]?[1] == "ru:\(german)")
        #expect(now.notes == [0: [1: .translatedFrom(.german)]])
    }

    /// Final review I1: a language that was ready and is no longer (System's language removed in iOS
    /// Settings while the reader is open; an Offline HQ pack deleted after a failed repair). A
    /// segment launched after `languageReady` that finds the model missing again has its answer: the
    /// paragraph's note (and its download button) comes back, and the planner moves on.
    @Test("a language that stops being ready after languageReady gives its paragraphs their note back, no re-plan loop")
    func languageNoLongerReady() async {
        let german = { (n: Int) in "de: \(n) " + String(repeating: "Wort ", count: 20) }
        var paragraphs = (0..<40).map { "c0p\($0)" }
        paragraphs[1] = german(1)
        paragraphs[30] = german(30)
        let checks = CallCounter()
        let germanReady = CallCounter()  // 0: missing, 1: installed
        let repo = EngineRepo()
        repo.ready = { language in
            guard language == .german else { return true }
            // Far above the bounded count below: past it the engine re-plans for ever, and the
            // model is "found" so the test ends (with its expectations failing) instead of hanging.
            if checks.next() > 50 { return true }
            return germanReady.count > 0
        }
        let e = engine(repo, detector: ByPrefixDetector())
        let book = Book(title: "T", author: "A", chapters: [Chapter(index: 0, title: "C0", paragraphs: paragraphs)], filePath: "b")
        await e.open(book: book, source: .english, target: .russian, provider: ON_DEVICE, paneVisible: true)
        await e.whenIdle()
        #expect(await current(e).notes == [0: [1: .needsModel(.german, ON_DEVICE)]], "precondition")

        _ = germanReady.next()  // downloaded at the reader's request
        await e.languageReady(.german)
        await e.whenIdle()
        #expect(await current(e).notes[0]?[1] == .translatedFrom(.german), "precondition")

        germanReady.reset()  // removed again
        let before = checks.count
        await e.viewport(start: p(0, 30), end: p(0, 30))
        await e.whenIdle()

        let now = await current(e)
        #expect(now.notes[0]?[30] == .needsModel(.german, ON_DEVICE), "the paragraph's note is back: \(now.notes)")
        #expect(now.translations[0]?[30] == german(30), "shown as it is")
        #expect(checks.count - before == 1, "asked once, not re-planned: \(checks.count - before) checks")
    }

    @Test("System's languages not downloaded stop the work until languageReady, then it resumes")
    func needsDownloadStopsUntilLanguageReady() async {
        let repo = EngineRepo()
        repo.ready = { _ in false }
        let e = engine(repo)
        await e.open(book: book(30), source: .english, target: .russian, provider: .system, paneVisible: true)
        await e.viewport(start: p(0, 0), end: p(0, 4))
        await e.whenIdle()
        #expect(await current(e).state == .needsDownload(source: .english, target: .russian, provider: .system))
        let afterFirst = repo.resolveCalls

        await e.viewport(start: p(0, 10), end: p(0, 14))
        await e.whenIdle()
        #expect(await current(e).state == .needsDownload(source: .english, target: .russian, provider: .system),
                "kept like a persistent error")
        #expect(repo.resolveCalls == afterFirst, "no segment launched while it waits")
        #expect(repo.texts.isEmpty)

        repo.ready = { _ in true }
        await e.languageReady(.english)
        await e.whenIdle()
        let now = await current(e)
        #expect(now.translations[0]?[10] == "ru:c0p10")
        #expect(now.state == .idle)
    }

    @Test("a look-ahead's check of an installed pack shows nothing; a repair it finds shows its progress")
    func lookAheadRepairShowsProgress() async {
        let repo = EngineRepo()
        repo.prepareProgress = [0.4, 1]
        repo.repairProgress = [0.7, 1]
        repo.repairOnce = ["c0p15"]  // the look-ahead of window 10..14 is 15..22, one segment
        let first = repo.hold("c0p15")
        let repair = repo.holdRepairPrepare()
        let next = repo.hold("c0p16")
        let e = engine(repo)
        await e.open(book: book(30), source: .english, target: .russian, provider: ON_DEVICE, paneVisible: true)
        await e.viewport(start: p(0, 10), end: p(0, 14))

        await waitUnlessTimedOut(first.arrived)  // the look-ahead ran its own prepare (0.4, 1): installed
        var seen: [TranslationState] = []
        // No signal: the check's states reach the engine from the segment's own task, and the
        // engine's updates keep only the newest value, so nothing tells when they have landed (the
        // next state through that path is the held paragraph's; seam: the engine's banner history or a
        // count of the segment states it received). Give them time, looking meanwhile.
        for _ in 0..<100 {
            seen.append(await current(e).state)
            await settle(.milliseconds(1))
        }
        #expect(seen.allSatisfy { $0 == .idle }, "an installed pack's check in a look-ahead is silent: \(Set(seen.map { "\($0)" }))")

        first.release.open()
        await waitUnlessTimedOut(repair.arrived)
        await eventually("the repair's progress is the banner") { await current(e).state == .downloadingModel(0.7) }

        repair.release.open()
        await waitUnlessTimedOut(next.arrived)  // c0p15 translated after its repair
        await eventually("the banner goes when the repaired paragraph arrives") { await current(e).state == .idle }
        next.release.open()
        await e.whenIdle()
        #expect(await text(e, 0, 15) == "ru:c0p15")
    }

    @Test("a look-ahead whose pack is missing shows its download")
    func lookAheadFetchShowsProgress() async {
        let repo = EngineRepo()
        repo.prepareProgress = [0.4, 1]
        let e = engine(repo)
        await e.open(book: book(30), source: .english, target: .russian, provider: ON_DEVICE, paneVisible: true)
        await e.viewport(start: p(0, 10), end: p(0, 14))
        await e.whenIdle()  // the window and its look-ahead, with the pack installed
        #expect(await current(e).state == .idle)

        // The pack is deleted while the reader is open; the next window's visible paragraphs were
        // translated already, so only a look-ahead (23..30) asks for it.
        repo.ready = { _ in false }
        let fetch = repo.holdFetch()
        await e.viewport(start: p(0, 15), end: p(0, 22))
        await waitUnlessTimedOut(fetch.arrived)
        await eventually("the look-ahead's download is shown") { await current(e).state == .downloadingModel(0.4) }
        repo.ready = { _ in true }
        fetch.release.open()
        await e.whenIdle()
        #expect(await current(e).state == .idle)
        #expect(await text(e, 0, 23) == "ru:c0p23")
    }

    // MARK: - updates()

    @Test("updates gives the current value first, then only the newest to a slow consumer")
    func updatesNewestOnly() async {
        let out = TranslationUpdates(TranslationUpdate())
        var slow = out.subscribe().makeAsyncIterator()
        out.send(TranslationUpdate(state: .translating(10)))
        out.send(TranslationUpdate(state: .translating(20)))
        out.send(TranslationUpdate(state: .translating(30)))
        #expect(await slow.next()?.state == .translating(30))

        var fresh = out.subscribe().makeAsyncIterator()
        #expect(await fresh.next()?.state == .translating(30), "a new consumer starts from the current value")
    }

    @Test("updates serves several consumers and drops one that stopped")
    func updatesConsumers() async {
        let out = TranslationUpdates(TranslationUpdate())
        var first = out.subscribe().makeAsyncIterator()
        let second = Task {
            for await update in out.subscribe() where update.state == .translating(50) { return true }
            return false
        }
        #expect(await first.next()?.state == .idle)
        while out.consumerCount < 2 && !Task.isCancelled { await Task.yield() }
        out.send(TranslationUpdate(state: .translating(50)))
        #expect(await first.next()?.state == .translating(50))
        #expect(await valueUnlessTimedOut(second))
        #expect(out.consumerCount == 1, "the consumer that stopped was kept")
        out.finish()
        #expect(await first.next() == nil)
    }

    /// A consumer's cancel runs the stream's termination (which takes the lock) under the task's own
    /// status lock; a send that yielded under the lock needed that status lock to resume the same
    /// consumer: the two threads waited for each other and the app hung (Task 7 review, Important 1).
    @Test("consumers cancelled while values are sent never hang the sender or the canceller")
    func cancelWhileSending() async {
        let out = TranslationUpdates(TranslationUpdate())
        let running = Mutex(true)
        let sender = Task.detached {
            var i = 0
            while running.withLock({ $0 }) {
                i += 1
                out.send(TranslationUpdate(state: .translating(i)))
            }
        }
        for _ in 0..<2_000 {
            let consumer = Task.detached { for await _ in out.subscribe() {} }
            await Task.yield()
            consumer.cancel()
            await valueUnlessTimedOut(consumer)
            if Task.isCancelled { break }
        }
        running.withLock { $0 = false }
        await valueUnlessTimedOut(sender)
        #expect(!Task.isCancelled, "the test ran out of time: a cancel and a send waited for each other")
        #expect(out.consumerCount == 0)
    }
}
