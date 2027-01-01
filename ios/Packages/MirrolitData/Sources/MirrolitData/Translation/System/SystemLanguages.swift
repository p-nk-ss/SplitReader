import Foundation
import MirrolitCore
import Synchronization

/// What a listener of `SystemLanguages` hears: the pairs waited for now and, when one came, the system's
/// new answer about a pair.
public struct SystemLanguagesUpdate: Equatable, Sendable {
    public struct Answer: Equatable, Sendable {
        public let pair: LanguagePair
        public let readiness: PairReadiness

        public init(_ pair: LanguagePair, _ readiness: PairReadiness) {
            self.pair = pair
            self.readiness = readiness
        }
    }

    public let waiting: Set<LanguagePair>
    public let answer: Answer?

    public init(waiting: Set<LanguagePair> = [], answer: Answer? = nil) {
        self.waiting = waiting
        self.answer = answer
    }
}

/// The one owner of what iOS says about System (Apple)'s language pairs; one per app. Only it asks the
/// backend's status: for the provider (`readiness`), when iOS's download sheet has closed, and again by
/// itself about two kinds of pair:
///
/// - **waited for**: iOS's sheet for it closed and it was not installed (the download may go on; iOS
///   does not say). The wait belongs to the pair, not to a reader, a language or a translator: it ends
///   only when the system says `installed` or `unsupported`. Silence does not change it: the system had
///   said `missing` before the sheet. So a request for such a pair is never answered with silence but
///   with `missing`, and at once while the last answer was silence (no 10 s limit at every scroll).
/// - **silent**: a request for it got no answer. It ends when a request is answered, or when nobody
///   listens. An answer to the owner's own question is told and does not end it: the reader it is for may
///   not have heard of the silence yet, and then hears the answer again at the next turn.
///
/// It asks by itself only while the app is active, no sheet is open and somebody listens (a live
/// `updates()` stream): at once for a new listener and at a return to active, then every `interval`
/// during `eagerPhase` after the last sheet, silent request, listener or return, then every
/// `slowInterval`. It never downloads anything.
///
/// - One question about a pair runs at a time: a request and the owner's own share it. Only the sheet's
///   close asks anew; the answer to a question from before it is then recorded nowhere.
/// - A system that answers the owner but is silent to the next request would have the engine ask again
///   for ever: after `lateAnswerLimit` answers to the owner's own questions the pair is no longer followed
///   (the reader has the failure's Retry), until a request is answered, somebody new listens or the app
///   returns. A pair no request asks about any more ends there too.
/// - Values are yielded under the lock, in order. A stream's end takes only its `StreamEndFlag`; ended
///   listeners are dropped at the next use.
public final class SystemLanguages: Sendable {
    static let interval = Duration.seconds(5)
    static let slowInterval = Duration.seconds(30)
    static let eagerPhase = Duration.seconds(60)
    static let lateAnswerLimit = 3

    private struct Listener {
        let continuation: AsyncStream<SystemLanguagesUpdate>.Continuation
        let end: StreamEndFlag
    }

    private struct Question {
        let number: Int
        let task: Task<PairReadiness, Never>
        /// Somebody asked (`readiness`), not only the owner itself.
        var requested: Bool
        let afterSheet: Bool
    }

    private struct State {
        var active = true
        var openSheets = 0
        /// The pairs waited for, each with its last answer (`missing` or `noAnswer`).
        var waiting: [LanguagePair: PairReadiness] = [:]
        /// The silent pairs, each with the answer told since its last silent request (`noAnswer`: none).
        var silent: [LanguagePair: PairReadiness] = [:]
        /// How many answers to the owner's own questions a silent pair had since a request for it was
        /// last answered, and the last one written to the log.
        var lateAnswers: [LanguagePair: Int] = [:]
        var logged: [LanguagePair: PairReadiness] = [:]
        var listeners: [Listener] = []
        var questions: [LanguagePair: Question] = [:]
        var lastQuestion = 0
        /// The running schedule and its number: an older one stops by itself.
        var schedule: (number: Int, task: Task<Void, Never>)?
        var lastSchedule = 0
        var eagerSince: Duration

        mutating func isHeard() -> Bool {
            listeners.removeAll { $0.end.ended }
            if listeners.isEmpty { silent = [:] }
            return !listeners.isEmpty
        }

        mutating func mayAsk() -> Bool {
            let heard = isHeard()
            return heard && active && openSheets == 0 && !(waiting.isEmpty && silent.isEmpty)
        }

        mutating func publish(_ answer: SystemLanguagesUpdate.Answer?) {
            guard isHeard() else { return }
            let update = SystemLanguagesUpdate(waiting: Set(waiting.keys), answer: answer)
            for listener in listeners { listener.continuation.yield(update) }
        }
    }

    private let backend: any SystemTranslationBackend
    private let sleep: @Sendable (Duration) async throws -> Void
    /// The time since the owner was made.
    private let now: @Sendable () -> Duration
    private let log: @Sendable (PairReadiness, LanguagePair, _ asked: String) -> Void
    private let state: Mutex<State>

    /// `clock`: the schedule's only clock.
    public convenience init(backend: any SystemTranslationBackend, clock: some Clock<Duration> = ContinuousClock()) {
        self.init(backend: backend, clock: clock) { SystemTranslationLog.status($0, $1.source, $1.target, asked: $2) }
    }

    init(
        backend: any SystemTranslationBackend, clock: some Clock<Duration>,
        log: @escaping @Sendable (PairReadiness, LanguagePair, _ asked: String) -> Void
    ) {
        self.backend = backend
        self.log = log
        let began = clock.now
        sleep = { try await clock.sleep(for: $0) }
        now = { began.duration(to: clock.now) }
        state = Mutex(State(eagerSince: .zero))
    }

    deinit {
        // Cancelled outside the lock, as in `reschedule`.
        let schedule = state.withLock { state in
            state.listeners.forEach { $0.continuation.finish() }
            return state.schedule?.task
        }
        schedule?.cancel()
    }

    // MARK: - What the app says and asks

    /// What the system says about `pair` now. Silence about a pair waited for is `missing` (see the type).
    public func readiness(_ pair: LanguagePair) async -> PairReadiness {
        let question = state.withLock { state -> Task<PairReadiness, Never>? in
            if state.waiting[pair] == .noAnswer, state.isHeard() { return nil }
            return ask(pair, requested: true, &state)
        }
        guard let question else { return .missing }
        let answer = await question.value
        return answer == .noAnswer && isWaiting(pair) ? .missing : answer
    }

    /// iOS's download sheet was asked for: nothing is asked while it is open, whatever its pair. Each
    /// opening is followed by one `sheetClosed`.
    public func sheetOpened() {
        reschedule { state in
            state.openSheets += 1
            return .zero
        }
    }

    /// The sheet for `pair` closed, which says nothing about the download: the system is asked, and a
    /// pair it does not call installed or unsupported is waited for from now on.
    @discardableResult
    public func sheetClosed(_ pair: LanguagePair) async -> PairReadiness {
        var question: Task<PairReadiness, Never>?
        reschedule { state in
            state.openSheets = max(state.openSheets - 1, 0)
            state.eagerSince = now()
            question = ask(pair, requested: false, afterSheet: true, &state)
            return Self.interval
        }
        return await question?.value ?? .noAnswer
    }

    /// Whether the app is active (in front and taking touches).
    public func setActive(_ active: Bool) {
        reschedule { state in
            guard state.active != active else { return nil }
            state.active = active
            if active { begin(&state) }
            return .zero
        }
    }

    /// For tests: the sheets open now (one left open would silence the owner for the app's life).
    public var openSheets: Int { state.withLock { $0.openSheets } }

    public func isWaiting(_ pair: LanguagePair) -> Bool {
        state.withLock { $0.waiting[pair] != nil }
    }

    /// The pairs waited for now, then every change of them and every new answer about a pair waited for
    /// or silent. Somebody listens while the stream lives.
    public func updates() -> AsyncStream<SystemLanguagesUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: SystemLanguagesUpdate.self)
        let end = StreamEndFlag()
        continuation.onTermination = { _ in end.end() }
        reschedule { state in
            _ = state.isHeard()  // with nobody left, the silent pairs of those before are forgotten
            state.listeners.append(Listener(continuation: continuation, end: end))
            continuation.yield(SystemLanguagesUpdate(waiting: Set(state.waiting.keys)))
            begin(&state)
            return .zero
        }
        return stream
    }

    /// A new listener or a return: the eager phase begins, and every pair may be followed again.
    private func begin(_ state: inout State) {
        state.eagerSince = now()
        state.lateAnswers = [:]
    }

    // MARK: - Questions

    /// The question about `pair` that runs, or a new one. After a sheet always a new one.
    private func ask(
        _ pair: LanguagePair, requested: Bool, afterSheet: Bool = false, _ state: inout State
    ) -> Task<PairReadiness, Never> {
        if !afterSheet, let running = state.questions[pair] {
            if requested { state.questions[pair]?.requested = true }
            return running.task
        }
        state.lastQuestion += 1
        let number = state.lastQuestion
        let task = Task { [weak self, backend] in
            let answer = await backend.status(pair.source, pair.target)
            self?.answered(pair, number, answer)
            return answer
        }
        state.questions[pair] = Question(number: number, task: task, requested: requested, afterSheet: afterSheet)
        return task
    }

    private func answered(_ pair: LanguagePair, _ number: Int, _ answer: PairReadiness) {
        var logged: String?
        reschedule { state in
            guard let question = state.questions[pair], question.number == number else { return nil }
            state.questions[pair] = nil
            let isOver = answer == .installed || answer == .unsupported
            let before = state.waiting[pair]
            if question.afterSheet || before != nil {
                state.waiting[pair] = isOver ? nil : answer
                state.silent[pair] = nil
                if question.afterSheet || before != answer {
                    logged = question.afterSheet ? "after the download sheet" : "while waiting"
                    state.publish(.init(pair, answer))
                }
            } else if let told = state.silent[pair], answer != .noAnswer {
                if question.requested {
                    state.silent[pair] = nil
                } else {
                    state.lateAnswers[pair, default: 0] += 1
                    state.silent[pair] = state.lateAnswers[pair, default: 0] < Self.lateAnswerLimit ? answer : nil
                }
                if !question.requested || told != answer {
                    if state.logged[pair] != answer { logged = "while waiting" }
                    state.logged[pair] = answer
                    state.publish(.init(pair, answer))
                }
            } else if answer == .noAnswer, question.requested, state.isHeard(),
                      state.lateAnswers[pair, default: 0] < Self.lateAnswerLimit {
                state.silent[pair] = .noAnswer
            }
            if question.requested, answer != .noAnswer {
                state.lateAnswers[pair] = nil
                state.logged[pair] = nil
            }
            if question.afterSheet || (question.requested && answer == .noAnswer) {
                state.eagerSince = now()
                return Self.interval
            }
            // Nothing left to ask about: the schedule ends here, not at its next turn.
            return state.waiting.isEmpty && state.silent.isEmpty ? .zero : nil
        }
        if let logged { log(answer, pair, logged) }
    }

    // MARK: - The schedule

    /// For tests: it will ask again by itself.
    var isScheduled: Bool { state.withLock { $0.schedule != nil } }

    /// Applies `change`. With a delay from it the schedule starts again after that long, or stops when
    /// nothing may be asked; with nil it goes on as it was.
    private func reschedule(_ change: (inout State) -> Duration?) {
        // Cancelled outside the lock: a cancellation runs the sleeper's own code.
        let old = state.withLock { state -> Task<Void, Never>? in
            guard let delay = change(&state) else { return nil }
            let old = state.schedule?.task
            state.schedule = nil
            guard state.mayAsk() else { return old }
            state.lastSchedule += 1
            let number = state.lastSchedule
            state.schedule = (number, Task { [weak self, sleep] in
                var delay: Duration? = delay
                while let wait = delay {
                    if wait > .zero { do { try await sleep(wait) } catch { self?.sleepEnded(number); return } }
                    guard let questions = self?.turn(number) else { return }
                    for question in questions { _ = await question.value }
                    delay = self?.nextDelay(number)
                }
            })
            return old
        }
        old?.cancel()
    }

    /// The schedule's turn: a question about every pair followed. Nil: the schedule is over.
    private func turn(_ number: Int) -> [Task<PairReadiness, Never>]? {
        state.withLock { state in
            guard state.schedule?.number == number else { return nil }
            guard state.mayAsk() else {
                state.schedule = nil
                return nil
            }
            return Set(state.silent.keys).union(state.waiting.keys).map { ask($0, requested: false, &state) }
        }
    }

    /// A sleep that threw: a cancelled schedule has been replaced or stopped already; any other failure
    /// ends the schedule, so that none stays set that never asks.
    private func sleepEnded(_ number: Int) {
        state.withLock { if $0.schedule?.number == number { $0.schedule = nil } }
    }

    private func nextDelay(_ number: Int) -> Duration? {
        state.withLock { state in
            guard state.schedule?.number == number else { return nil }
            return now() - state.eagerSince < Self.eagerPhase ? Self.interval : Self.slowInterval
        }
    }
}
