import Foundation
import MirrolitCore
import Observation

/// The reader's reading-time sessions (ReaderViewModel.kt's session part + ReaderScreen.kt's lifecycle
/// observer, as its own unit). A session runs exactly while the book is shown and the app is not in the
/// background (Differs 3). Ending clears the start before the write, so every end after the first does
/// nothing; the write runs inside `background` and is never cancelled by the tracker.
///
/// Differs 5: a failed write is reported ("Reading session write failed"), never shown; a write cut by
/// the background expiry (a `CancellationError`) is not reported. Sessions under 15 s are dropped by
/// `EndReadingSessionUseCase`, the only writer.
@MainActor
@Observable
final class ReaderSessionTracker {
    static let writeFailedMessage = "Reading session write failed"
    static let backgroundTaskName = "Reading session"

    let uri: String
    /// The running session's start (epoch ms from `now`); nil while none runs.
    private(set) var startedAt: Int64?

    @ObservationIgnored private let end: EndReadingSessionUseCase
    @ObservationIgnored private let now: () -> Int64
    @ObservationIgnored private let background: any BackgroundWork
    @ObservationIgnored private let crashReporter: any CrashReporter
    /// The shown book; nil while it is not on screen.
    @ObservationIgnored private var book: Book?
    @ObservationIgnored private var position: (() -> ReadingPosition)?
    @ObservationIgnored private var language: (() -> String)?
    /// The app is not in the background (as last reported).
    @ObservationIgnored private var appActive = false
    /// Where the running session started.
    @ObservationIgnored private var startPosition = ReadingPosition.START

    init(
        uri: String, end: EndReadingSessionUseCase, now: @escaping () -> Int64,
        background: any BackgroundWork, crashReporter: any CrashReporter
    ) {
        self.uri = uri
        self.end = end
        self.now = now
        self.background = background
        self.crashReporter = crashReporter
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

    /// `.background` (false) or `.active` (true); `.inactive` is never reported. Returns the write when a
    /// session ended, else nil.
    @discardableResult
    func appActiveChanged(_ active: Bool) -> Task<Void, Never>? {
        appActive = active
        if active {
            startIfDue()
            return nil
        }
        return endSession()
    }

    /// Starts a session when the book is shown, the app is active and none runs.
    private func startIfDue() {
        guard startedAt == nil, appActive, book != nil, let position else { return }
        startPosition = position()
        startedAt = now()
    }

    /// Ends the running session: the start is cleared first, then the write runs inside background work.
    private func endSession() -> Task<Void, Never>? {
        guard let startedAt, let book, let position, let language else { return nil }
        self.startedAt = nil
        let paragraphsRead = book.paragraphsAdvanced(from: startPosition, to: position())
        let sourceLang = language()
        let (end, background, crashReporter, uri, title) = (end, background, crashReporter, uri, book.title)
        return Task {
            do {
                try await background.run(Self.backgroundTaskName) {
                    _ = try await end(
                        startedAt: startedAt, bookUri: uri, bookTitle: title, sourceLang: sourceLang,
                        paragraphsRead: paragraphsRead)
                }
            } catch is CancellationError {
            } catch {
                crashReporter.recordNonFatal(error, message: Self.writeFailedMessage)
            }
        }
    }
}
