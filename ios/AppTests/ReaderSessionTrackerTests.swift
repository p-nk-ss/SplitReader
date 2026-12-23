import Foundation
import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// `ReaderSessionTracker` over the real `EndReadingSessionUseCase`, `FakeReadingSessionRepository` and
/// one `ManualMillis` for both clocks: the plan's Differs 3 and 5 and Review Focus 1.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReaderSessionTrackerTests {
    private static let t0: Int64 = 1_700_000_000_000

    private static let book = Book(
        title: "T", author: "A",
        chapters: (0..<3).map { c in Chapter(index: c, title: "C\(c)", paragraphs: (0..<4).map { "c\(c)p\($0)" }) },
        filePath: "k")

    /// The tracker, its repository, its clock, the background log and the crash reporter.
    @MainActor
    final class Rig {
        let repository = FakeReadingSessionRepository()
        let clock = ManualMillis(ReaderSessionTrackerTests.t0)
        let log = EventLog()
        let crashes = FakeCrashReporter()
        /// Where the test posts UIKit's did-enter-background and will-terminate.
        let notifications = NotificationCenter()
        var position = ReadingPosition(chapter: 0, paragraph: 2)
        var language = "en"
        let tracker: ReaderSessionTracker

        init(background: (any BackgroundWork)? = nil) {
            let clock = clock
            tracker = ReaderSessionTracker(
                uri: "k", repository: repository, now: { clock.now },
                background: background ?? RecordingBackgroundWork(log: log), crashReporter: crashes,
                notifications: notifications)
        }

        func show(active: Bool = true) {
            tracker.bookShown(
                ReaderSessionTrackerTests.book, appActive: active, position: { [unowned self] in position },
                language: { [unowned self] in language })
        }

        func at(_ seconds: Int64, plusMillis: Int64 = 0) {
            clock.now = ReaderSessionTrackerTests.t0 + seconds * 1000 + plusMillis
        }

        /// (startedAt, durationSeconds) of every stored session.
        var spans: [[Int64]] { repository.recorded.map { [$0.startedAt, Int64($0.durationSeconds)] } }
    }

    @Test("shown while active, then hidden after 60 s: one session with the book, the end's language and the paragraphs advanced, written in background work")
    func oneSession() async throws {
        let rig = Rig()
        rig.show()
        #expect(rig.tracker.uri == "k")
        #expect(rig.tracker.startedAt == Self.t0)
        rig.position = ReadingPosition(chapter: 1, paragraph: 1)
        rig.at(60)

        await rig.tracker.bookHidden()?.value

        let session = try #require(rig.repository.recorded.first)
        #expect(rig.repository.recorded.count == 1)
        #expect(session.startedAt == Self.t0)
        #expect(session.endedAt == Self.t0 + 60_000)
        #expect(session.durationSeconds == 60)
        #expect(session.bookUri == "k")
        #expect(session.bookTitle == "T")
        #expect(session.sourceLang == "en")
        // Ordinal (1, 1) = 5, ordinal (0, 2) = 2.
        #expect(session.paragraphsRead == 3)
        #expect(rig.log.all == ["begin Reading session", "end Reading session"])
        #expect(rig.tracker.startedAt == nil)
    }

    @Test("a session under 15 s is not stored")
    func shortSessionDropped() async {
        let rig = Rig()
        rig.show()
        rig.at(14, plusMillis: 999)
        await rig.tracker.bookHidden()?.value
        #expect(rig.repository.recorded.isEmpty)
    }

    @Test("background, active, hidden: two sessions, none covering the time away")
    func backgroundAndBack() async {
        let rig = Rig()
        rig.show()
        rig.at(30)
        await rig.tracker.appActiveChanged(false)?.value
        rig.at(100)
        #expect(rig.tracker.appActiveChanged(true) == nil)
        #expect(rig.tracker.startedAt == Self.t0 + 100_000)
        rig.at(160)
        await rig.tracker.bookHidden()?.value
        #expect(rig.spans == [[Self.t0, 30], [Self.t0 + 100_000, 60]])
    }

    @Test("two backgrounds in a row: one session; the second returns nil")
    func twoBackgrounds() async {
        let rig = Rig()
        rig.show()
        rig.at(30)
        await rig.tracker.appActiveChanged(false)?.value
        rig.at(40)
        #expect(rig.tracker.appActiveChanged(false) == nil)
        #expect(rig.spans == [[Self.t0, 30]])
    }

    @Test("active while a session runs changes nothing")
    func activeWhileRunning() async {
        let rig = Rig()
        rig.show()
        rig.at(20)
        let write = rig.tracker.appActiveChanged(true)
        #expect(write == nil)
        await write?.value
        #expect(rig.tracker.startedAt == Self.t0)
        #expect(rig.repository.calls.isEmpty)
    }

    @Test("a book shown while the app is in the background starts no session until active")
    func shownInBackground() {
        let rig = Rig()
        rig.show(active: false)
        #expect(rig.tracker.startedAt == nil)
        rig.at(10)
        rig.tracker.appActiveChanged(true)
        #expect(rig.tracker.startedAt == Self.t0 + 10_000)
    }

    @Test("hidden while in the background: the session ended at the background; bookHidden returns nil")
    func hiddenInBackground() async {
        let rig = Rig()
        rig.show()
        rig.at(30)
        await rig.tracker.appActiveChanged(false)?.value
        rig.at(50)
        #expect(rig.tracker.bookHidden() == nil)
        #expect(rig.spans == [[Self.t0, 30]])
    }

    @Test("hidden twice: one session; after hidden, active starts nothing")
    func hiddenTwice() async {
        let rig = Rig()
        rig.show()
        rig.at(30)
        await rig.tracker.bookHidden()?.value
        #expect(rig.tracker.bookHidden() == nil)
        rig.tracker.appActiveChanged(false)
        rig.tracker.appActiveChanged(true)
        #expect(rig.tracker.startedAt == nil)
        rig.at(90)
        #expect(rig.tracker.bookHidden() == nil)
        #expect(rig.spans == [[Self.t0, 30]])
    }

    @Test("a second bookShown while shown only replaces the closures: the session runs on and reads the new ones")
    func secondShownReplacesClosures() async {
        let rig = Rig()
        rig.show()
        rig.at(10)
        rig.tracker.bookShown(Self.book, appActive: false, position: { ReadingPosition(chapter: 2, paragraph: 0) }, language: { "fr" })
        #expect(rig.tracker.startedAt == Self.t0)
        rig.at(40)
        await rig.tracker.bookHidden()?.value
        #expect(rig.repository.recorded.map(\.sourceLang) == ["fr"])
        #expect(rig.repository.recorded.map(\.paragraphsRead) == [6])
        #expect(rig.spans == [[Self.t0, 40]])
    }

    @Test("the language is read when the session ends")
    func languageAtTheEnd() async {
        let rig = Rig()
        rig.show()
        rig.language = "de"
        rig.at(20)
        await rig.tracker.bookHidden()?.value
        #expect(rig.repository.recorded.map(\.sourceLang) == ["de"])
    }

    @Test("going back in the book reads 0 paragraphs")
    func goingBack() async {
        let rig = Rig()
        rig.position = ReadingPosition(chapter: 1, paragraph: 1)
        rig.show()
        rig.position = .START
        rig.at(20)
        await rig.tracker.bookHidden()?.value
        #expect(rig.repository.recorded.map(\.paragraphsRead) == [0])
    }

    @Test("a failed write is reported once and the next session records")
    func writeFailure() async throws {
        let rig = Rig()
        rig.repository.recordFailure = FakeFailure("disk full")
        rig.show()
        rig.at(20)
        await rig.tracker.bookHidden()?.value
        #expect(rig.crashes.calls.map(\.message) == [ReaderSessionTracker.writeFailedMessage])
        #expect(ReaderSessionTracker.writeFailedMessage == "Reading session write failed")
        try #require(rig.repository.recorded.isEmpty, "precondition: the failed write stored nothing")

        rig.repository.recordFailure = nil
        rig.at(100)
        rig.show()
        rig.at(130)
        await rig.tracker.bookHidden()?.value
        #expect(rig.spans == [[Self.t0 + 100_000, 30]])
        #expect(rig.crashes.calls.count == 1)
    }

    /// The write started beside background work may still store the row; only the report is pinned.
    @Test("background work's expiry is not reported")
    func backgroundExpiryNotReported() async throws {
        let rig = Rig(background: ExpiringBackgroundWork())
        rig.show()
        rig.at(20)
        let write = rig.tracker.bookHidden()
        #expect(write != nil)
        await write?.value
        #expect(rig.crashes.calls.isEmpty)
    }

    @Test("a write held by the database does not stop the next session's write")
    func heldWrite() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.repository.recordGate = gate
        rig.show()
        rig.at(30)
        let first = rig.tracker.appActiveChanged(false)
        await eventually { gate.reached }
        rig.at(40)
        rig.tracker.appActiveChanged(true)
        rig.at(70)
        let second = rig.tracker.appActiveChanged(false)
        await eventually { rig.repository.calls.count == 2 }
        try #require(rig.repository.recorded.isEmpty, "precondition: both writes wait at the gate")

        gate.open()
        await first?.value
        await second?.value
        #expect(rig.spans.sorted { $0[0] < $1[0] } == [[Self.t0, 30], [Self.t0 + 40_000, 30]])
        #expect(ReaderSessionTracker.backgroundTaskName == "Reading session")
    }

    // MARK: - The app leaving (fix round 1)

    private func post(_ name: Notification.Name, _ rig: Rig) {
        rig.notifications.post(name: name, object: nil)
    }

    @Test("did-enter-background ends the session and writes it once; the background phase after it writes nothing more")
    func didEnterBackgroundThenPhase() async {
        let rig = Rig()
        rig.show()
        rig.at(30)
        post(UIApplication.didEnterBackgroundNotification, rig)
        #expect(rig.tracker.startedAt == nil)
        rig.at(31)
        #expect(rig.tracker.appActiveChanged(false) == nil)
        await eventually { !rig.repository.recorded.isEmpty }
        #expect(rig.spans == [[Self.t0, 30]])
        #expect(rig.repository.calls.count == 1)
        // Background work ends after the write (its task runs on the main actor after the post).
        await eventually { rig.log.all == ["begin Reading session", "end Reading session"] }
    }

    @Test("did-enter-background alone ends and writes the session; active starts the next as before")
    func didEnterBackgroundAlone() async {
        let rig = Rig()
        rig.show()
        rig.at(30)
        post(UIApplication.didEnterBackgroundNotification, rig)
        await eventually { !rig.repository.recorded.isEmpty }
        #expect(rig.spans == [[Self.t0, 30]])
        rig.at(100)
        rig.tracker.appActiveChanged(true)
        #expect(rig.tracker.startedAt == Self.t0 + 100_000)
        rig.at(130)
        await rig.tracker.bookHidden()?.value
        #expect(rig.spans == [[Self.t0, 30], [Self.t0 + 100_000, 30]])
    }

    @Test("will-terminate ends the session and has written it when the notification returns")
    func willTerminateWrites() {
        let rig = Rig()
        rig.show()
        rig.at(45)
        post(UIApplication.willTerminateNotification, rig)
        #expect(rig.spans == [[Self.t0, 45]])
        #expect(rig.tracker.startedAt == nil)
    }

    @Test("will-terminate right after did-enter-background waits for that write, still held by the database")
    func willTerminateWaitsForAWriteInFlight() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.repository.recordGate = gate
        rig.show()
        rig.at(30)
        post(UIApplication.didEnterBackgroundNotification, rig)
        await eventually { gate.reached }
        try #require(rig.repository.recorded.isEmpty, "precondition: the write waits at the gate")
        // Let the write through 300 ms from now, from another thread: will-terminate is waiting by then
        // (its bound is 2 s), and returns only after the row is stored.
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(300)) { gate.open() }
        post(UIApplication.willTerminateNotification, rig)
        #expect(rig.spans == [[Self.t0, 30]], "will-terminate returned before the write in flight was stored")
    }

    @Test("will-resign-active alone ends nothing")
    func willResignActiveEndsNothing() async {
        let rig = Rig()
        rig.show()
        rig.at(30)
        post(UIApplication.willResignActiveNotification, rig)
        await settle()
        #expect(rig.tracker.startedAt == Self.t0)
        #expect(rig.repository.calls.isEmpty)
    }

    @Test("the session's end is the moment the app left, not the moment its write ran")
    func endTimeIsTheEvent() async {
        let rig = Rig()
        rig.show()
        rig.at(30)
        // From here every read of the clock is 20 s later than the one before: a time read by the write
        // rather than at the event would be t0 + 50 s.
        rig.clock.stepPerRead = 20_000
        post(UIApplication.didEnterBackgroundNotification, rig)
        await eventually { !rig.repository.recorded.isEmpty }
        #expect(rig.repository.recorded.map(\.endedAt) == [Self.t0 + 30_000])
        #expect(rig.spans == [[Self.t0, 30]])
    }

    @Test("the write does not wait for background work to begin, and background work ends after it")
    func writeDoesNotWaitForBackgroundWork() async {
        let gate = Gate()
        let log = EventLog()
        let rig = Rig(background: GatedBackgroundWork(gate: gate, log: log))
        rig.show()
        rig.at(30)
        post(UIApplication.didEnterBackgroundNotification, rig)
        await eventually { !rig.repository.recorded.isEmpty }
        #expect(rig.spans == [[Self.t0, 30]])
        await eventually { log.all == ["begin Reading session"] }
        let write = rig.tracker.bookHidden()
        #expect(write == nil)
        gate.open()
        await eventually { log.all.count == 2 }
        #expect(log.all == ["begin Reading session", "end Reading session"])
    }

    @Test("a head start makes the session start that much earlier and end at the wall clock")
    func headStart() async {
        let repository = FakeReadingSessionRepository()
        let clock = ManualMillis(Self.t0)
        let tracker = ReaderSessionTracker(
            uri: "k", repository: repository, now: { clock.now }, headStart: 300_000,
            background: RecordingBackgroundWork(log: EventLog()), crashReporter: .none,
            notifications: NotificationCenter())
        tracker.bookShown(Self.book, appActive: true, position: { .START }, language: { "en" })
        clock.now = Self.t0 + 1_000
        await tracker.bookHidden()?.value
        #expect(repository.recorded.map { [$0.startedAt, $0.endedAt, Int64($0.durationSeconds)] }
            == [[Self.t0 - 300_000, Self.t0 + 1_000, 301]])
    }

    /// Lets queued work run (a write a notification might have started); no clock involved.
    private func settle() async {
        for _ in 0..<100 { await Task.yield() }
    }
}
