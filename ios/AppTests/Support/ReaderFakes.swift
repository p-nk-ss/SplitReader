import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
@testable import Mirrolit

/// Parses every `.epub` into the next of `results` (the last one repeats), counting the calls.
final class ScriptedBookParser: BookParser, @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: [Result<Book, FakeFailure>]
    private var count = 0
    /// With a gate, a parse waits for it, then stops if its task was cancelled meanwhile.
    let gate: Gate?

    init(_ results: [Result<Book, FakeFailure>], gate: Gate? = nil) {
        remaining = results
        self.gate = gate
    }

    var calls: Int { lock.withLock { count } }

    var supportedExtensions: [String] { ["epub"] }
    var priority: Int { 0 }

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        let result = lock.withLock { () -> Result<Book, FakeFailure> in
            count += 1
            return remaining.count > 1 ? remaining.removeFirst() : remaining[0]
        }
        if let gate {
            await gate.wait()
            try Task.checkCancellation()
        }
        return try result.get()
    }
}

/// A `ReaderViewModel` for the book `test-book` over the fakes: the book file exists (unless
/// `fileExists` is off) and parses into `results` in turn. Pictures and files live in `files`'
/// per-test folder (removed by `close`). The bars run on `clock` (a `ManualClock` unless given),
/// VoiceOver is off unless `voiceOverRunning` says otherwise, and announcements go to `announce`
/// (dropped unless given): no test makes a sound. The app's activity is `activity` (active unless
/// given), driven by the test.
@MainActor
final class ReaderHarness {
    static let uri = "test-book"

    let files: ReaderTestFiles
    let bookFiles: FakeBookFiles
    let preferences: FakeReadingPreferences
    let parser: ScriptedBookParser
    let live: LiveAppearance
    let activity: FakeAppActivity
    let viewModel: ReaderViewModel

    init(
        files: ReaderTestFiles, results: [Result<Book, FakeFailure>], fileExists: Bool = true, parseGate: Gate? = nil,
        preferences: FakeReadingPreferences = FakeReadingPreferences(),
        live: LiveAppearance? = nil, makeTranslation: ((String, any AppActivity) -> ReaderTranslationModel)? = nil,
        makeBookmarks: ((String) -> ReaderBookmarks)? = nil,
        makeWordSaver: ((String) -> ReaderWordSaver)? = nil,
        makeSpeech: (() -> ReaderSpeech)? = nil,
        makeSessions: ((String) -> ReaderSessionTracker)? = nil,
        activity: FakeAppActivity = FakeAppActivity(),
        clock: any ReaderListClock = ManualClock(),
        voiceOverRunning: @escaping @MainActor () -> Bool = { false },
        announce: @escaping @MainActor (String) -> Void = { _ in }
    ) throws {
        self.files = files
        self.preferences = preferences
        bookFiles = FakeBookFiles(root: files.root)
        if fileExists {
            let books = files.root.appendingPathComponent("books", isDirectory: true)
            try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
            try Data("a book".utf8).write(to: books.appendingPathComponent("\(Self.uri).epub"))
        }
        parser = ScriptedBookParser(results, gate: parseGate)
        let environment = ParserEnvironment(
            filesDir: files.root.appendingPathComponent("files", isDirectory: true),
            cacheDir: files.root.appendingPathComponent("cache", isDirectory: true))
        self.live = live ?? LiveAppearance(preferences: preferences)
        self.activity = activity
        viewModel = ReaderViewModel(
            uri: Self.uri, files: bookFiles,
            parse: ParseBookUseCase(parsers: [parser], environment: environment, crashReporter: .none),
            preferences: preferences, appearance: self.live, pictureSizes: PictureSizes(),
            makeTranslation: makeTranslation, makeBookmarks: makeBookmarks, makeWordSaver: makeWordSaver,
            makeSpeech: makeSpeech, makeSessions: makeSessions, appActivity: activity,
            clock: clock, voiceOverRunning: voiceOverRunning, announce: announce)
    }

    convenience init(files: ReaderTestFiles, book: Book) throws {
        try self.init(files: files, results: [.success(book)])
    }

    /// The shown content; nil unless the book is ready.
    var content: ReaderContent? {
        if case .ready(let content) = viewModel.state { content } else { nil }
    }

    /// The failure message; nil unless the load failed.
    var failure: String? {
        if case .failed(let message) = viewModel.state { message } else { nil }
    }
}

/// `chapters` chapters of `paragraphs` paragraphs "c<c>p<p> …" (long enough for an excerpt).
func plainBook(chapters: Int = 3, paragraphs: Int = 10) -> Book {
    makeBook((0..<chapters).map { c in
        (title: "Chapter title \(c)", paragraphs: (0..<paragraphs).map { "c\(c)p\($0)" }, images: [])
    })
}

/// A list for a view model's `listFlush` (which holds it weakly: the test keeps it): counts the
/// flushes and, as the real one, reports `place` within the flush when it is not the last reported.
@MainActor
final class FakeReaderList: ReaderPlaceReporting {
    private(set) var flushes = 0
    /// What is on top now.
    var place: ReadingPosition?
    private var reported: ReadingPosition?
    private let onPosition: @MainActor (ReadingPosition) -> Void

    init(onPosition: @escaping @MainActor (ReadingPosition) -> Void = { _ in }) {
        self.onPosition = onPosition
    }

    /// Attached to `viewModel`, reporting to it as `ReaderScreen` wires it.
    convenience init(for viewModel: ReaderViewModel) {
        self.init { [weak viewModel] in viewModel?.onReadingPositionChanged($0) }
        viewModel.listFlush.attach(self)
    }

    func flushPosition() {
        flushes += 1
        guard let place, place != reported else { return }
        reported = place
        onPosition(place)
    }
}
