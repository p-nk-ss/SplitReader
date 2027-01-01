import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Synchronization
import Testing
@testable import MirrolitData

/// The one owner of what iOS says about System's pairs, on a manual clock (D7, D8, D12 of
/// `2026-12-31-system-pair-owner-design.md`).
@Suite struct SystemLanguagesTests {
    private static let enDe = LanguagePair(.english, .german)
    private static let deRu = LanguagePair(.german, .russian)

    /// The system's side: an answer per pair (`missing` unless set); a held pair's questions wait for `release`.
    private final class Backend: SystemTranslationBackend {
        private struct State {
            var answers: [LanguagePair: PairReadiness] = [:]
            var asked: [LanguagePair] = []
            var held: Set<LanguagePair> = []
            var waiting: [(pair: LanguagePair, reply: CheckedContinuation<PairReadiness, Never>)] = []
        }

        private let state = Mutex(State())

        func set(_ answer: PairReadiness, _ pair: LanguagePair = enDe) { state.withLock { $0.answers[pair] = answer } }
        func hold(_ pair: LanguagePair = enDe) { state.withLock { _ = $0.held.insert(pair) } }
        /// How often `pair` was asked about.
        func asked(_ pair: LanguagePair = enDe) -> Int { state.withLock { $0.asked.count { $0 == pair } } }
        /// Questions held now.
        var heldCount: Int { state.withLock { $0.waiting.count } }

        /// Answers the oldest held question; later ones are still held.
        func release(_ answer: PairReadiness) {
            state.withLock { $0.waiting.removeFirst() }.reply.resume(returning: answer)
        }

        func supportedLanguages() async -> Set<Language> { [] }
        func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String { text }

        func status(_ source: Language, _ target: Language) async -> PairReadiness {
            let pair = LanguagePair(source, target)
            return await withCheckedContinuation { reply in
                let answer = state.withLock { state -> PairReadiness? in
                    state.asked.append(pair)
                    if state.held.contains(pair) {
                        state.waiting.append((pair, reply))
                        return nil
                    }
                    return state.answers[pair] ?? .missing
                }
                if let answer { reply.resume(returning: answer) }
            }
        }
    }

    /// An owner over a scripted system and a manual clock; what it logged.
    private final class Rig: Sendable {
        let backend = Backend()
        let clock = TestClock()
        let owner: SystemLanguages
        private let lines: LogLines

        final class LogLines: Sendable {
            let all = Mutex<[String]>([])
        }

        init() {
            let lines = LogLines()
            self.lines = lines
            owner = SystemLanguages(backend: backend, clock: clock) { answer, pair, asked in
                lines.all.withLock { $0.append(SystemTranslationLog.statusLine(answer, pair.source, pair.target, asked: asked)) }
            }
        }

        var logged: [String] { lines.all.withLock { $0 } }

        func listen() -> StreamCollector<SystemLanguagesUpdate> { StreamCollector(owner.updates()) }

        /// The schedule sleeps again: its turn, answers included, is over.
        func sleeping(_ location: SourceLocation = #_sourceLocation) async {
            await waitUntil("the schedule does not sleep", sourceLocation: location) { clock.sleeperCount == 1 }
        }

        /// `duration` passes; then nothing was asked until it was full, and one question at its end.
        func asksAfter(_ duration: Duration, _ location: SourceLocation = #_sourceLocation) async {
            await sleeping(location)
            let before = backend.asked()
            clock.advance(by: duration - .milliseconds(1))
            #expect(clock.sleeperCount == 1, "asked before \(duration)", sourceLocation: location)
            clock.advance(by: .milliseconds(1))
            await waitUntil("not asked after \(duration)", sourceLocation: location) { backend.asked() == before + 1 }
            await sleeping(location)
        }

        /// The sheet for en→de opened and closed.
        @discardableResult
        func sheet(_ pair: LanguagePair = enDe) async -> PairReadiness {
            owner.sheetOpened()
            return await owner.sheetClosed(pair)
        }
    }

    private static func update(_ waiting: Set<LanguagePair>, _ answer: PairReadiness? = nil, _ pair: LanguagePair = enDe)
        -> SystemLanguagesUpdate {
        SystemLanguagesUpdate(waiting: waiting, answer: answer.map { .init(pair, $0) })
    }

    // MARK: - D7: who is waited for

    @Test("the sheet closed: a pair not installed is waited for, silence included; installed or unsupported is not",
          arguments: [(PairReadiness.missing, true), (.noAnswer, true), (.installed, false), (.unsupported, false)])
    func sheetClosed(answer: PairReadiness, waits: Bool) async {
        let rig = Rig()
        let heard = rig.listen()
        await heard.waitFor(count: 1)
        #expect(heard.values == [Self.update([])], "the first value comes at once")
        rig.backend.set(answer)
        #expect(!rig.owner.isWaiting(Self.enDe))
        #expect(await rig.sheet() == answer)
        #expect(rig.owner.isWaiting(Self.enDe) == waits)
        #expect(!rig.owner.isWaiting(LanguagePair(.german, .english)))
        await heard.waitFor(count: 2)
        #expect(heard.values.last == Self.update(waits ? [Self.enDe] : [], answer))
    }

    @Test("a wait outlives its listener: the next one hears of it first and the system is asked at once, with one schedule; nobody asks in between")
    func waitOutlivesItsListener() async {
        let rig = Rig()
        let old = rig.listen()
        await rig.sheet()
        await rig.sleeping()
        old.stop()
        await old.waitForEnd()
        let asked = rig.backend.asked()
        rig.clock.advance(by: .seconds(300))
        await waitUntil("the schedule goes on with nobody listening") { !rig.owner.isScheduled }
        #expect(rig.backend.asked() == asked, "asked with nobody listening")
        let new = rig.listen()
        await new.waitFor(count: 1)
        #expect(new.values.first == Self.update([Self.enDe]))
        await rig.sleeping()
        #expect(rig.backend.asked() == asked + 1, "not asked at once")

        rig.backend.set(.installed)
        rig.clock.advance(by: .seconds(5))
        await new.waitFor(count: 2)
        #expect(new.values.last == Self.update([], .installed))
        #expect(!rig.owner.isScheduled, "the schedule outlived the wait")
    }

    @Test("the old listener's end after the new one's begin stops nothing and asks nothing twice")
    func oldListenerEndsLate() async {
        let rig = Rig()
        let old = rig.listen()
        await rig.sheet()
        await rig.sleeping()
        let new = rig.listen()
        await new.waitFor(count: 1)
        await waitUntil { rig.backend.asked() == 2 }
        await rig.sleeping()
        old.stop()
        await old.waitForEnd()
        #expect(rig.clock.sleeperCount == 1, "the old listener's end stopped the schedule")
        await rig.asksAfter(.seconds(5))
        #expect(rig.backend.asked() == 3)
    }

    @Test("a wait ends only with installed or unsupported; a request's answer ends it too, and everybody hears",
          arguments: [PairReadiness.installed, .unsupported], [true, false])
    func waitEnds(answer: PairReadiness, byRequest: Bool) async {
        let rig = Rig()
        let heard = rig.listen()
        await rig.sheet()
        await rig.asksAfter(.seconds(5))
        #expect(rig.owner.isWaiting(Self.enDe), "missing again ended the wait")
        rig.backend.set(answer)
        if byRequest {
            #expect(await rig.owner.readiness(Self.enDe) == answer)
        } else {
            rig.clock.advance(by: .seconds(5))
        }
        await heard.waitFor(count: 3)
        #expect(heard.values == [Self.update([]), Self.update([Self.enDe], .missing), Self.update([], answer)],
                "an answer that is no news was told")
        #expect(!rig.owner.isWaiting(Self.enDe))
        #expect(!rig.owner.isScheduled)
    }

    // MARK: - Silence

    @Test("a request's answer is the system's own; only silence is followed up, and only its answer is told",
          arguments: [PairReadiness.installed, .missing, .unsupported])
    func lateAnswer(answer: PairReadiness) async {
        let rig = Rig()
        let heard = rig.listen()
        rig.backend.set(answer)
        #expect(await rig.owner.readiness(Self.enDe) == answer)
        #expect(!rig.owner.isScheduled, "a pair with an answer is followed")

        rig.backend.set(.noAnswer)
        #expect(await rig.owner.readiness(Self.enDe) == .noAnswer)
        #expect(!rig.owner.isWaiting(Self.enDe), "a pair without a sheet is waited for")
        await rig.asksAfter(.seconds(5))
        rig.backend.set(answer)
        rig.clock.advance(by: .seconds(5))
        await heard.waitFor(count: 2)
        #expect(heard.values == [Self.update([]), Self.update([], answer)])

        // The engine, asked again, hears the same: the pair is over, and nothing is told a second time.
        #expect(await rig.owner.readiness(Self.enDe) == answer)
        #expect(!rig.owner.isScheduled, "followed after the engine's answer")
        #expect(!rig.owner.isWaiting(Self.enDe))
        // The marker: a sheet's answer comes through the same stream after it.
        await rig.sheet(Self.deRu)
        await heard.waitFor(count: 3)
        #expect(heard.values.last == Self.update([Self.deRu], .missing, Self.deRu))
        #expect(heard.values.count == 3, "told twice: \(heard.values)")
    }

    /// The engine's silence is still on its way to the reader when the return's question is answered:
    /// that answer finds no reader that stands still, and has to be told again.
    @Test("an answer that overtakes the engine's own silence is told again at the next turn; with nobody asking it ends after three")
    func overtakingAnswer() async {
        let rig = Rig()
        let heard = rig.listen()
        rig.backend.set(.noAnswer)
        _ = await rig.owner.readiness(Self.enDe)
        rig.backend.set(.missing)
        rig.owner.setActive(false)
        rig.owner.setActive(true)
        for told in 1...3 {
            await heard.waitFor(count: told + 1)
            #expect(heard.values.last == Self.update([], .missing))
            #expect(rig.owner.isScheduled == (told < 3), "after answer \(told)")
            if told < 3 {
                await rig.sleeping()
                rig.clock.advance(by: .seconds(5))
            }
        }
        #expect(rig.logged == ["status=missing pair=en-de asked while waiting"], "a line per answer")
    }

    @Test("the answer to another request is told when the one before it was silent: whoever heard the silence hears the end of it")
    func answerAfterASecondSilence() async {
        let rig = Rig()
        let heard = rig.listen()
        rig.backend.set(.noAnswer)
        _ = await rig.owner.readiness(Self.enDe)
        await rig.sleeping()
        rig.backend.set(.installed)
        rig.clock.advance(by: .seconds(5))
        await heard.waitFor(count: 2)
        rig.backend.set(.noAnswer)
        _ = await rig.owner.readiness(Self.enDe)
        rig.backend.set(.installed)
        _ = await rig.owner.readiness(Self.enDe)
        await heard.waitFor(count: 3)
        #expect(heard.values == [Self.update([]), Self.update([], .installed), Self.update([], .installed)])
        #expect(!rig.owner.isScheduled)
        let line = "status=installed pair=en-de asked while waiting"
        #expect(rig.logged == [line])

        // A request was answered: the next silence is a story of its own, with its own line.
        rig.backend.set(.noAnswer)
        _ = await rig.owner.readiness(Self.enDe)
        await rig.sleeping()
        rig.backend.set(.installed)
        rig.clock.advance(by: .seconds(5))
        await waitUntil { rig.logged.count == 2 }
        #expect(rig.logged == [line, line])
    }

    @Test("nobody listening: a silent pair is not followed, and not remembered for the next listener")
    func silenceEndsWithTheListener() async {
        let rig = Rig()
        rig.backend.set(.noAnswer)
        _ = await rig.owner.readiness(Self.enDe)
        #expect(!rig.owner.isScheduled)

        let heard = rig.listen()
        #expect(await rig.owner.readiness(Self.enDe) == .noAnswer)
        await rig.sleeping()
        heard.stop()
        await heard.waitForEnd()
        let asked = rig.backend.asked()
        let next = rig.listen()
        await next.waitFor(count: 1)
        #expect(!rig.owner.isScheduled)
        #expect(rig.backend.asked() == asked)
    }

    /// M2: no 10 s of "Translating…" at every scroll while the waited pair's system is silent.
    @Test("silence about a pair waited for is missing, and while it lasts a request is answered without asking")
    func waitedPairIsNeverSilent() async {
        let rig = Rig()
        let heard = rig.listen()
        await rig.sheet()
        await rig.sleeping()
        rig.backend.set(.noAnswer)
        #expect(await rig.owner.readiness(Self.enDe) == .missing)
        let asked = rig.backend.asked()
        #expect(await rig.owner.readiness(Self.enDe) == .missing)
        #expect(rig.backend.asked() == asked, "the silent system was asked for a request")
        #expect(rig.owner.isWaiting(Self.enDe))

        // The schedule still asks; once it has an answer, requests ask again.
        rig.backend.set(.missing)
        await rig.asksAfter(.seconds(5))
        _ = await rig.owner.readiness(Self.enDe)
        #expect(rig.backend.asked() == asked + 2)
        #expect(heard.values.count <= 4)
    }

    /// The system says "installed" to the owner and nothing to the engine, which asks again at each such answer.
    @Test("a system that answers only the owner has the engine asked a bounded number of times; a new listener or a return starts afresh",
          arguments: [true, false])
    func contradictionIsBounded(byListener: Bool) async {
        let rig = Rig()
        let heard = rig.listen()
        await heard.waitFor(count: 1)
        /// The engine's request (silent), then the owner's question (installed), until the pair is let go.
        func rounds() async -> Int {
            var told = 0
            while told < 10 {
                let values = heard.values.count
                rig.backend.set(.noAnswer)
                _ = await rig.owner.readiness(Self.enDe)
                guard rig.owner.isScheduled else { return told }
                await rig.sleeping()
                rig.backend.set(.installed)
                rig.clock.advance(by: .seconds(5))
                await heard.waitFor(count: values + 1)
                told += 1
            }
            return told
        }
        #expect(await rounds() == SystemLanguages.lateAnswerLimit)

        if byListener {
            _ = rig.listen()
        } else {
            rig.owner.setActive(false)
            rig.owner.setActive(true)
        }
        #expect(await rounds() == SystemLanguages.lateAnswerLimit)

        // A request the system answers clears the count.
        rig.backend.set(.installed)
        _ = await rig.owner.readiness(Self.enDe)
        #expect(await rounds() == SystemLanguages.lateAnswerLimit)
    }

    // MARK: - D8: when it asks

    @Test("every 5 s in the first minute, then every 30 s; the next sheet, silent request, listener and return begin the minute again",
          arguments: ["sheet", "silence", "listener", "return"])
    func schedule(again: String) async {
        let rig = Rig()
        let first = rig.listen()
        await rig.sheet()
        for _ in 0..<12 { await rig.asksAfter(.seconds(5)) }
        await rig.asksAfter(.seconds(30))
        await rig.asksAfter(.seconds(30))

        switch again {
        case "sheet": await rig.sheet()
        case "silence":
            rig.backend.set(.noAnswer, Self.deRu)
            _ = await rig.owner.readiness(Self.deRu)
        case "listener": _ = rig.listen()
        default:
            rig.owner.setActive(false)
            rig.owner.setActive(true)
        }
        for _ in 0..<2 { await rig.asksAfter(.seconds(5)) }
        first.stop()
    }

    @Test("not active, or under a sheet: nothing is asked; the return asks at once, the closed sheet by itself")
    func holds() async {
        let rig = Rig()
        let heard = rig.listen()
        await rig.sheet()
        await rig.sleeping()
        let asked = rig.backend.asked()

        rig.owner.setActive(false)
        #expect(!rig.owner.isScheduled, "the schedule goes on while not active")
        rig.clock.advance(by: .seconds(60))
        #expect(rig.backend.asked() == asked)
        rig.owner.setActive(true)
        await rig.sleeping()
        #expect(rig.backend.asked() == asked + 1)
        rig.owner.setActive(true)  // no return
        #expect(rig.clock.sleeperCount == 1)
        #expect(rig.backend.asked() == asked + 1)

        rig.owner.sheetOpened()
        #expect(!rig.owner.isScheduled, "the schedule goes on under the sheet")
        rig.owner.setActive(false)
        rig.owner.setActive(true)  // iOS's sheet takes the app's activity and gives it back
        let under = rig.listen()
        #expect(!rig.owner.isScheduled, "asked under the sheet")
        #expect(rig.backend.asked() == asked + 1)
        #expect(await rig.owner.sheetClosed(Self.enDe) == .missing)
        await rig.asksAfter(.seconds(5))
        heard.stop()
        under.stop()
    }

    @Test("a sheet that closes while the app is not active is answered, and its wait begins at the return")
    func sheetClosesAway() async {
        let rig = Rig()
        let heard = rig.listen()
        rig.owner.setActive(false)
        await rig.sheet()
        #expect(rig.owner.isWaiting(Self.enDe))
        #expect(!rig.owner.isScheduled)
        rig.owner.setActive(true)
        await waitUntil { rig.backend.asked() == 2 }
        await rig.sleeping()
        heard.stop()
    }

    // MARK: - One question at a time

    @Test("a request and the owner's own question at the same time are one question to the system")
    func oneQuestionForBoth() async {
        let rig = Rig()
        let heard = rig.listen()
        await rig.sheet()
        await rig.sheet(Self.deRu)
        await rig.sleeping()
        let asked = rig.backend.asked(), others = rig.backend.asked(Self.deRu)
        rig.backend.hold()
        let request = Task { await rig.owner.readiness(Self.enDe) }
        await waitUntil { rig.backend.heldCount == 1 }

        rig.clock.advance(by: .seconds(5))
        // Both pairs are asked about in one turn.
        await waitUntil { rig.backend.asked(Self.deRu) == others + 1 }
        rig.backend.release(.missing)
        #expect(await request.value == .missing)
        // The turn is over only when each of its questions is answered: one of its own would still be held.
        await rig.sleeping()
        #expect(rig.backend.asked() == asked + 1, "asked once more for the schedule")
        heard.stop()
    }

    @Test("the sheet's close asks anew: the answer to a question from before it changes nothing")
    func sheetAsksAnew() async {
        let rig = Rig()
        let heard = rig.listen()
        rig.backend.hold()
        let before = Task { await rig.owner.readiness(Self.enDe) }
        await waitUntil { rig.backend.heldCount == 1 }
        rig.owner.sheetOpened()
        #expect(rig.owner.openSheets == 1)
        let closed = Task { await rig.owner.sheetClosed(Self.enDe) }
        await waitUntil { rig.backend.heldCount == 2 }
        rig.backend.release(.installed)
        _ = await before.value
        #expect(heard.values.allSatisfy { $0.answer == nil }, "an old answer was told")
        rig.backend.release(.missing)
        #expect(await closed.value == .missing)
        #expect(rig.owner.openSheets == 0)
        #expect(rig.owner.isWaiting(Self.enDe))
        heard.stop()
    }

    // MARK: - D12 and the stream's end

    @Test("one line after the sheet, then one per new answer, not one per question")
    func logLines() async {
        let rig = Rig()
        let heard = rig.listen()
        await rig.sheet()
        for _ in 0..<3 { await rig.asksAfter(.seconds(5)) }
        rig.backend.set(.noAnswer)
        for _ in 0..<2 { await rig.asksAfter(.seconds(5)) }
        rig.backend.set(.installed)
        rig.clock.advance(by: .seconds(5))
        await waitUntil { rig.logged.count >= 3 }
        #expect(rig.logged == [
            "status=missing pair=en-de asked after the download sheet",
            "status=noAnswer pair=en-de asked while waiting",
            "status=installed pair=en-de asked while waiting",
        ])
        heard.stop()
    }

    @Test("the owner released: its streams end and its schedule stops")
    func released() async {
        let clock = TestClock()
        var owner: SystemLanguages? = SystemLanguages(backend: Backend(), clock: clock) { _, _, _ in }
        let heard = StreamCollector(owner!.updates())
        await owner!.sheetClosed(Self.enDe)
        await waitUntil { clock.sleeperCount == 1 }
        owner = nil
        await heard.waitForEnd()
        #expect(clock.sleeperCount == 0)
    }

    /// A clock whose sleep fails, which is no cancellation.
    private struct BrokenClock: Clock {
        struct Failure: Error {}
        let inner = TestClock()
        var now: TestClock.Instant { inner.now }
        var minimumResolution: Duration { .zero }
        func sleep(until deadline: TestClock.Instant, tolerance: Duration?) async throws { throw Failure() }
    }

    @Test("a sleep that fails ends the schedule for real: the next listener starts another")
    func sleepFails() async {
        let backend = Backend()
        let owner = SystemLanguages(backend: backend, clock: BrokenClock()) { _, _, _ in }
        let heard = StreamCollector(owner.updates())
        await owner.sheetClosed(Self.enDe)
        await waitUntil("a dead schedule stays set") { !owner.isScheduled }
        let asked = backend.asked()
        let next = StreamCollector(owner.updates())
        await waitUntil { backend.asked() == asked + 1 }
        heard.stop()
        next.stop()
    }

    /// As the other `*StreamEndTests`: a listener cancelled while an update is yielded to it must not wait
    /// for the lock the yield is made under (`StreamEndFlag`).
    @Test("a listener cancelled while an update is told to it ends, and the updates end")
    func cancelWhileTold() async {
        let finished = Counter()
        Task.detached {
            for round in 0..<3_000 {
                let backend = Backend()
                let owner = SystemLanguages(backend: backend, clock: TestClock()) { _, _, _ in }
                let listener = Task.detached { for await _ in owner.updates() {} }
                let writer = Task.detached { for _ in 0..<10 { await owner.sheetClosed(Self.enDe) } }
                for _ in 0..<(round % 7) { await Task.yield() }
                listener.cancel()
                await writer.value
                await listener.value
            }
            finished.add()
        }
        let ended = await pollUntil(within: .seconds(30), every: .milliseconds(20)) { finished.value == 1 }
        #expect(ended, "the rounds never ended: a stream's end and an update wait for each other")
    }
}
