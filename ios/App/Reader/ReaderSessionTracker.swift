import Foundation
import MirrolitCore
import Observation
import UIKit

/// The reader's reading-time sessions (ReaderViewModel.kt's session part + ReaderScreen.kt's lifecycle
/// observer, as its own unit). A session runs exactly while the book is shown and the app is not in the
/// background (Differs 3). Ending clears the start before the write, so every end after the first does
/// nothing; the write runs inside `background` and is never cancelled by the tracker.
///
/// The app leaving is heard as early as it can be: `UIApplication.didEnterBackgroundNotification`
/// (measured about 40 ms before SwiftUI's `.background` reaches the reader; both arriving end the
/// session once) and `willTerminateNotification` (the app switcher's swipe while the app still runs).
/// `willResignActive` / `.inactive` alone end nothing (Control Centre, a banner pulled down). The end
/// time is taken at the event and the repository write starts at once, off the main actor; background
/// work ("Reading session") holds the app up until it is done and cancels it on the system's expiry.
/// Background work begins its task on the main actor, which is busy for about 260 ms after
/// did-enter-background (measured in the simulator), so the write does not wait for that begin. On
/// termination the event waits for every write still in flight (did-enter-background's, which the
/// app-switcher swipe follows at once) and for its own, at most `terminationWait` in all, outside
/// background work: the process ends when the notification returns, and a background task would need
/// the main actor that is waiting.
///
/// Differs 5: a failed write is reported ("Reading session write failed"), never shown. Background
/// work's expiry (a `CancellationError`) is not reported; it cancels the write, which may still have
/// stored the row (the write started beside background work, not inside it). Sessions under 15 s are dropped by
/// `EndReadingSessionUseCase`, the only writer.
@MainActor
@Observable
final class ReaderSessionTracker {
    nonisolated static let writeFailedMessage = "Reading session write failed"
    static let backgroundTaskName = "Reading session"
    /// How long `willTerminateNotification` waits for the session's write (the system gives about 5 s).
    static let terminationWait = Duration.seconds(2)

    let uri: String
    /// The running session's start (epoch ms from `now`, less the head start); nil while none runs.
    private(set) var startedAt: Int64?

    @ObservationIgnored private let repository: any ReadingSessionRepository
    @ObservationIgnored private let now: @Sendable () -> Int64
    @ObservationIgnored private let headStart: Int64
    @ObservationIgnored private let background: any BackgroundWork
    @ObservationIgnored private let crashReporter: any CrashReporter
    @ObservationIgnored private let notifications: NotificationCenter
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// Every write still running: entered when a write starts, left when it ends; will-terminate waits on it.
    @ObservationIgnored private let writes = DispatchGroup()
    /// The shown book; nil while it is not on screen.
    @ObservationIgnored private var book: Book?
    @ObservationIgnored private var position: (() -> ReadingPosition)?
    @ObservationIgnored private var language: (() -> String)?
    /// The app is not in the background (as last reported).
    @ObservationIgnored private var appActive = false
    /// Where the running session started.
    @ObservationIgnored private var startPosition = ReadingPosition.START

    /// `now`: the wall clock in epoch ms (a session's start and end). `headStart` (ms): every session
    /// starts that much earlier (Debug: `-debugSessionHeadStart`). `notifications`: where UIKit's
    /// did-enter-background and will-terminate are heard (tests give their own center).
    init(
        uri: String, repository: any ReadingSessionRepository, now: @escaping @Sendable () -> Int64, headStart: Int64 = 0,
        background: any BackgroundWork, crashReporter: any CrashReporter,
        notifications: NotificationCenter = .default
    ) {
        self.uri = uri
        self.repository = repository
        self.now = now
        self.headStart = headStart
        self.background = background
        self.crashReporter = crashReporter
        self.notifications = notifications
        // Delivered synchronously on the posting thread: UIKit posts both on the main thread.
        observers = [
            notifications.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.appActiveChanged(false) }
            },
            notifications.addObserver(
                forName: UIApplication.willTerminateNotification, object: nil, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.appTerminating() }
            },
        ]
    }

    isolated deinit {
        observers.forEach { notifications.removeObserver($0) }
    }

    /// The book is on screen (`ReaderReady.onAppear`). `position` and `language` are read when a session
    /// starts (position) and ends (both). A session starts now when `appActive`. A second call while shown
    /// only replaces the closures.
    func bookShown(
        _ book: Book, appActive: Bool, position: @escaping () -> ReadingPosition,
        language: @escaping () -> String
    ) {
        self.position = position
        self.language = language
        guard self.book == nil else { return }
        self.book = book
        self.appActive = appActive
        startIfDue()
    }

    /// The book's screen has gone (`ReaderReady.onDisappear`): the running session ends; the book and the
    /// closures are dropped. Returns the write, nil when no session ended.
    @discardableResult
    func bookHidden() -> Task<Void, Never>? {
        let write = endSession()
        book = nil
        position = nil
        language = nil
        return write
    }

    /// `.background` or did-enter-background (false), `.active` (true); `.inactive` is never reported.
    /// Returns the write when a session ended, else nil.
    @discardableResult
    func appActiveChanged(_ active: Bool) -> Task<Void, Never>? {
        appActive = active
        if active {
            startIfDue()
            return nil
        }
        return endSession()
    }

    /// Will-terminate: the running session ends, and this waits for its write and for every write already
    /// in flight, at most `terminationWait`.
    private func appTerminating() {
        appActive = false
        if let ending = ending() {
            let (crashReporter, writes) = (crashReporter, writes)
            writes.enter()
            Task.detached {
                defer { writes.leave() }
                await Self.write(ending, crashReporter: crashReporter)
            }
        }
        _ = writes.wait(timeout: .now() + .milliseconds(Int(Self.terminationWait.components.seconds * 1000)))
    }

    /// Starts a session when the book is shown, the app is active and none runs.
    private func startIfDue() {
        guard startedAt == nil, appActive, book != nil, let position else { return }
        startPosition = position()
        startedAt = now() - headStart
    }

    /// A session ended now: what its write stores.
    private struct Ending: Sendable {
        let end: EndReadingSessionUseCase
        let startedAt: Int64
        let uri: String
        let title: String
        let sourceLang: String
        let paragraphsRead: Int
    }

    /// Ends the running session (the start cleared, the end time taken now); nil when none runs.
    private func ending() -> Ending? {
        guard let startedAt, let book, let position, let language else { return nil }
        self.startedAt = nil
        let endedAt = now()
        return Ending(
            end: EndReadingSessionUseCase(repository: repository, now: { endedAt }), startedAt: startedAt,
            uri: uri, title: book.title, sourceLang: language(),
            paragraphsRead: book.paragraphsAdvanced(from: startPosition, to: position()))
    }

    /// Ends the running session and starts its write at once, inside background work. The returned task
    /// ends when background work does.
    private func endSession() -> Task<Void, Never>? {
        guard let ending = ending() else { return nil }
        let (background, crashReporter) = (background, crashReporter)
        let writes = writes
        writes.enter()
        let write = Task.detached {
            defer { writes.leave() }
            try await Self.store(ending)
        }
        return Task {
            do {
                try await background.run(Self.backgroundTaskName) {
                    try await withTaskCancellationHandler { try await write.value } onCancel: { write.cancel() }
                }
            } catch is CancellationError {
                write.cancel()
            } catch {
                crashReporter.recordNonFatal(error, message: Self.writeFailedMessage)
            }
        }
    }

    private nonisolated static func store(_ ending: Ending) async throws {
        _ = try await ending.end(
            startedAt: ending.startedAt, bookUri: ending.uri, bookTitle: ending.title,
            sourceLang: ending.sourceLang, paragraphsRead: ending.paragraphsRead)
    }

    /// The write outside background work (termination); a failure is reported as any other.
    private nonisolated static func write(_ ending: Ending, crashReporter: any CrashReporter) async {
        do {
            try await store(ending)
        } catch is CancellationError {
        } catch {
            crashReporter.recordNonFatal(error, message: writeFailedMessage)
        }
    }
}
