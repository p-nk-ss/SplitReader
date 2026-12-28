import MirrolitCore
import MirrolitCoreTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// `ReaderScreen` in a SwiftUI host: the wiring only. The ordering rules live in `ReaderViewModel`
/// and are pinned there (`ReaderViewModelLifecycleTests`); these check that the view's triggers reach
/// it — another item opens another book (the old book's list reports its last place to the old
/// book as it goes), the bookmarks are followed before any sheet, opening Bookmarks and
/// leaving reach the real list's flush, Back while loading closes, and the bubble's Listen / Close through the
/// accessibility tree.
@MainActor
struct ReaderScreenTests {
    @Observable
    final class Model {
        var uri = "book-a"
        /// The pushed reader's item (`PushedHost`).
        var opened: String?
        var made: [String] = []
        var left = 0
    }

    private static func controller(in view: UIViewController) -> ReaderListController? {
        if let c = view as? ReaderListController { return c }
        for child in view.children { if let c = controller(in: child) { return c } }
        return nil
    }

    private static func book(_ title: String) -> Book {
        Book(
            title: title, author: "A",
            chapters: [Chapter(index: 0, title: "One", paragraphs: prose(40))],
            filePath: title)
    }

    /// The Library's shape (and the Catalog's): one `NavigationStack` pushing the reader with
    /// `navigationDestination(item:)`. Another item while the reader shows reuses the pushed
    /// `ReaderScreen` (its `task(id:)` replaces the view model) rather than building another.
    struct PushedHost: View {
        @Bindable var model: Model
        let live: LiveAppearance
        let make: (String) -> ReaderViewModel

        var body: some View {
            NavigationStack {
                Text("Shelf").navigationDestination(item: $model.opened) { uri in
                    ReaderScreen(uri: uri, makeViewModel: make, appearance: live) { model.left += 1 }
                }
            }
        }
    }

    private static func navigation(_ view: UIViewController) -> UINavigationController? {
        if let c = view as? UINavigationController { return c }
        for child in view.children { if let c = navigation(child) { return c } }
        return nil
    }

    @Test("another item while the reader is pushed opens another book in the same screen: the old book's last place is saved under the old uri, and its speech stopped before the new view model is made")
    func uriChangeOpensOtherBook() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let preferences = FakeReadingPreferences()
        let books = files.root.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        for name in ["book-a", "book-b"] {
            try Data("a book".utf8).write(to: books.appendingPathComponent("\(name).epub"))
        }
        let parser = ScriptedBookParser([.success(Self.book("book-a")), .success(Self.book("book-b"))])
        let parse = ParseBookUseCase(
            parsers: [parser],
            environment: ParserEnvironment(
                filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
            crashReporter: .none)
        let live = LiveAppearance(preferences: preferences)
        let bookFiles = FakeBookFiles(root: files.root)
        let model = Model()
        // Each book's speech, and what the old book's had recorded when the new book's view model
        // was made (before the new book loads).
        var speeches: [String: FakeSpeechSynthesizer] = [:]
        var oldSpeechBeforeNewBook: [FakeSpeechSynthesizer.Call]?

        let host = UIHostingController(rootView: PushedHost(model: model, live: live) { uri in
            model.made.append(uri)
            if uri == "book-b" { oldSpeechBeforeNewBook = speeches["book-a"]?.calls }
            let synthesizer = FakeSpeechSynthesizer()
            speeches[uri] = synthesizer
            return ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(),
                makeSpeech: { ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in })) },
                appActivity: FakeAppActivity())
        })

        func shownTitle() -> String? { Self.controller(in: host)?.content.book.title }

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            model.opened = "book-a"
            for _ in 0..<100 where shownTitle() == nil { await tree.pump(passes: 20) }
            #expect(shownTitle() == "book-a")
            try #require(Self.navigation(host)?.viewControllers.count == 2, "precondition: the reader is pushed")
            let list = try #require(Self.controller(in: host))
            list.scrollViewWillBeginDragging(list.collectionView)
            list.collectionView.contentOffset.y += 600
            await tree.pump(passes: 20)
            let seen = list.currentPosition()
            #expect(seen != .START)
            try #require(speeches["book-a"]?.calls == [], "precondition: nothing stopped the speech yet")

            model.opened = "book-b"
            for _ in 0..<100 where shownTitle() != "book-b" { await tree.pump(passes: 20) }

            #expect(model.made == ["book-a", "book-b"])
            #expect(shownTitle() == "book-b")
            #expect(preferences.getReadingPosition("book-a") == seen)
            #expect(preferences.getReadingPosition("book-b") == .START)
            #expect(model.left >= 1)  // the old book's screen part went: the Library hears of it
            // The old book's speech was cut before the new book's view model was made: by the same
            // ReaderScreen's `.task(id:)` (its `viewModel` state kept A). A rebuilt screen (seen with
            // `.id(uri)` on it) makes B first and stops A only in the old screen's `onDisappear`.
            #expect(oldSpeechBeforeNewBook == [.stop])
            #expect(speeches["book-b"]?.calls == [])
        }
    }

    @Test("the shown book follows its bookmarks before any sheet opens: the stored list arrives, and a change after it")
    func shownBookFollowsBookmarks() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let preferences = FakeReadingPreferences()
        let books = files.root.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try Data("a book".utf8).write(to: books.appendingPathComponent("book-a.epub"))
        let parse = ParseBookUseCase(
            parsers: [ScriptedBookParser([.success(Self.book("book-a"))])],
            environment: ParserEnvironment(
                filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
            crashReporter: .none)
        let live = LiveAppearance(preferences: preferences)
        let bookFiles = FakeBookFiles(root: files.root)
        let repository = FakeBookmarkRepository()
        repository.seed([bookmark(1, 0, 3, uri: "book-a")])
        var made: ReaderViewModel?

        let host = UIHostingController(rootView: Host(model: Model(), live: live) { uri in
            let model = ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(),
                makeBookmarks: { ReaderBookmarks(uri: $0, repository: repository, crashReporter: .none) },
                appActivity: FakeAppActivity())
            made = model
            return model
        })

        func shown() -> Bool { Self.controller(in: host) != nil }

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            for _ in 0..<100 where !shown() { await tree.pump(passes: 20) }
            #expect(shown())
            let bookmarks = try #require(made?.bookmarks)
            for _ in 0..<100 where bookmarks.bookmarks.isEmpty { await tree.pump(passes: 20) }
            #expect(bookmarks.bookmarks == [bookmark(1, 0, 3, uri: "book-a")])

            repository.seed([bookmark(1, 0, 3, uri: "book-a"), bookmark(2, 0, 7, uri: "book-a")])
            for _ in 0..<100 where bookmarks.bookmarks.count < 2 { await tree.pump(passes: 20) }
            #expect(bookmarks.bookmarks == [bookmark(1, 0, 3, uri: "book-a"), bookmark(2, 0, 7, uri: "book-a")])
        }
    }

    /// No clock is read and nothing is awaited between the scroll and the check: the list's own report
    /// (300 ms on the main actor) cannot come in between, however slow the run.
    @Test("opening the Bookmarks sheet reports the place the list shows within the tap, not 300 ms later")
    func bookmarksFlushesPosition() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let preferences = FakeReadingPreferences()
        let books = files.root.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try Data("a book".utf8).write(to: books.appendingPathComponent("book-a.epub"))
        let parse = ParseBookUseCase(
            parsers: [ScriptedBookParser([.success(Self.book("book-a"))])],
            environment: ParserEnvironment(
                filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
            crashReporter: .none)
        let live = LiveAppearance(preferences: preferences)
        let bookFiles = FakeBookFiles(root: files.root)
        let repository = FakeBookmarkRepository()
        var made: ReaderViewModel?
        let host = UIHostingController(rootView: Host(model: Model(), live: live) { uri in
            let model = ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(),
                makeBookmarks: { ReaderBookmarks(uri: $0, repository: repository, crashReporter: .none) },
                appActivity: FakeAppActivity())
            made = model
            return model
        })

        try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in
            await tree.settle { _ in Self.controller(in: host) != nil && tree.element("reader:bookmarksButton") != nil }
            let list = try #require(Self.controller(in: host))
            let viewModel = try #require(made)
            let button = try #require(tree.element("reader:bookmarksButton"))
            // Preconditions of the test, not claims about the app: a fresh book at its start, a
            // scroll that really moved the list, and no report of it before the tap.
            try #require(viewModel.position == .START, "position is START before")

            list.scrollViewWillBeginDragging(list.collectionView)
            list.collectionView.contentOffset.y += 600
            list.scrollViewDidEndDragging(list.collectionView, willDecelerate: false)
            tree.window.layoutIfNeeded()
            let shown = list.currentPosition()
            try #require(shown != .START, "the list moved (shown != START)")
            try #require(viewModel.position == .START, "the scroll is not reported yet")
            _ = button.node.accessibilityActivate()
            try #require(viewModel.sheet == .bookmarks, "the tap opened the sheet within the call")
            #expect(viewModel.position == shown, "the place the list shows, at once: \(viewModel.position), shown \(shown)")
        }
    }

    /// A parse that never ends by itself: it waits until its task is cancelled, and says so.
    final class HangingBookParser: BookParser, @unchecked Sendable {
        private let lock = NSLock()
        private var _started = false
        private var _cancelled = false
        var started: Bool { lock.withLock { _started } }
        var cancelled: Bool { lock.withLock { _cancelled } }
        var supportedExtensions: [String] { ["epub"] }
        var priority: Int { 0 }

        func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
            lock.withLock { _started = true }
            await AsyncGate().wait()  // never opened: returns when the task is cancelled
            if Task.isCancelled {
                lock.withLock { _cancelled = true }
                throw CancellationError()
            }
            Issue.record("the parse was not cancelled")
            throw CancellationError()
        }
    }

    @Observable
    final class Stack {
        var path = ["book-a"]
    }

    @Test("leaving the reader while its book loads cancels the parse and changes nothing")
    func backWhileLoading() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let preferences = FakeReadingPreferences()
        let books = files.root.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try Data("a book".utf8).write(to: books.appendingPathComponent("book-a.epub"))
        let parser = HangingBookParser()
        let parse = ParseBookUseCase(
            parsers: [parser],
            environment: ParserEnvironment(
                filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
            crashReporter: .none)
        let live = LiveAppearance(preferences: preferences)
        let bookFiles = FakeBookFiles(root: files.root)
        let stack = Stack()
        var model: ReaderViewModel?
        let synthesizer = FakeSpeechSynthesizer()

        let host = UIHostingController(rootView: StackHost(stack: stack, live: live) { uri in
            let made = ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(),
                makeSpeech: { ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in })) },
                appActivity: FakeAppActivity())
            model = made
            return made
        })

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in

            for _ in 0..<100 where !parser.started { await tree.pump(passes: 20) }
            #expect(parser.started)
            try #require(synthesizer.calls == [], "precondition: nothing stopped the speech yet")

            // What the loading screen's Back does (`dismiss`): the reader leaves the stack.
            stack.path.removeAll()
            for _ in 0..<100 where !parser.cancelled { await tree.pump(passes: 20) }
            #expect(parser.cancelled, "the parse still runs after the reader left")
            // Leaving while the book loads cuts the reader's speech too.
            for _ in 0..<100 where synthesizer.calls.isEmpty { await tree.pump(passes: 20) }
            #expect(synthesizer.calls == [.stop])
            // The cancelled load changed nothing: no failure shown, no book, no jump (a later open loads again).
            guard case .loading = model?.state else {
                Issue.record("the state changed: \(String(describing: model?.state))")
                return
            }
        }
    }

    @Test("speech stops when the app enters the background, not when it resigns active, becomes active or terminates")
    func speechLifecycle() {
        #expect(SpeechLifecycle.stops(at: .enteredBackground))
        #expect(!SpeechLifecycle.stops(at: .resignedActive))
        #expect(!SpeechLifecycle.stops(at: .becameActive))
        #expect(!SpeechLifecycle.stops(at: .terminating))
    }

    /// The Library's stack, the reader pushed on it.
    struct StackHost: View {
        @Bindable var stack: Stack
        let live: LiveAppearance
        let make: (String) -> ReaderViewModel

        var body: some View {
            NavigationStack(path: $stack.path) {
                Color.clear.navigationDestination(for: String.self) { uri in
                    ReaderScreen(uri: uri, makeViewModel: make, appearance: live)
                }
            }
        }
    }

    struct Host: View {
        let model: Model
        let live: LiveAppearance
        let make: (String) -> ReaderViewModel

        var body: some View {
            ReaderScreen(uri: model.uri, makeViewModel: make, appearance: live) { model.left += 1 }
        }
    }
}

#if DEBUG
/// The bubble's Listen and Close in the hosted reader, over the app's real translation composition
/// (`TranslationRig`: DeepL through the recording transport; no network, no Keychain, no sound).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReaderScreenSpeechTests {
    private static func controller(in view: UIViewController) -> ReaderListController? {
        if let c = view as? ReaderListController { return c }
        for child in view.children { if let c = controller(in: child) { return c } }
        return nil
    }

    /// Holds the reader's view model weakly: it goes with the screen, before the rig checks that its
    /// composition was let go.
    final class Made {
        weak var viewModel: ReaderViewModel?
    }

    @Test("the bubble's Listen speaks the selected word and keeps the selection; closing the bubble cuts no speech")
    func listenAndCloseInTheReader() async throws {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(.german)
        try await withTranslationRig(preferences: preferences) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let files = try ReaderTestFiles()
            defer { files.close() }
            let synthesizer = FakeSpeechSynthesizer()
            let made = Made()
            try await Self.hosted(rig: rig, files: files, synthesizer: synthesizer, made: made) { host, tree in
                await tree.settle { _ in Self.controller(in: host) != nil }
                let translation = try #require(made.viewModel?.translation)
                translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
                await tree.settle { _ in tree.element("word_popup_listen") != nil }
                let listen = try #require(tree.element("word_popup_listen"))
                let selected = try #require(translation.selection)

                _ = listen.node.accessibilityActivate()
                await tree.settle { _ in !synthesizer.calls.isEmpty }

                #expect(synthesizer.calls == [.speak(text: "run", code: "en")])
                #expect(translation.selection?.word == selected.word)
                #expect(tree.element("word_popup_close") != nil, "Listen closed the bubble")

                let close = try #require(tree.element("word_popup_close"))
                _ = close.node.accessibilityActivate()
                await tree.settle { _ in translation.selection == nil && tree.element("word_popup_close") == nil }

                #expect(translation.selection == nil, "precondition: the bubble closed")
                #expect(synthesizer.calls == [.speak(text: "run", code: "en")], "closing the bubble touched the speech")
            }
            _ = await pollUntil(within: .seconds(3), every: .milliseconds(10)) { made.viewModel == nil }
            // Precondition of the rig's own check that its composition was let go.
            try #require(made.viewModel == nil, "precondition: the reader's view model outlived its screen")
        }
    }

    /// The reader over `rig` for a two-paragraph book ("run fast now", …), hosted while `body` runs;
    /// the host is let go when this returns.
    private static func hosted(
        rig: TranslationRig, files: ReaderTestFiles, synthesizer: FakeSpeechSynthesizer, made: Made,
        _ body: (UIViewController, HostedTree) async throws -> Void
    ) async throws {
        let books = files.root.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try Data("a book".utf8).write(to: books.appendingPathComponent("book-a.epub"))
        let book = Book(
            title: "book-a", author: "A",
            chapters: [Chapter(index: 0, title: "One", paragraphs: ["run fast now", "walk slowly home"])],
            filePath: "book-a")
        let parse = ParseBookUseCase(
            parsers: [ScriptedBookParser([.success(book)])],
            environment: ParserEnvironment(
                filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
            crashReporter: .none)
        let bookFiles = FakeBookFiles(root: files.root)
        let preferences = rig.preferences
        let live = rig.live
        let host = UIHostingController(rootView: ReaderScreenTests.Host(model: ReaderScreenTests.Model(), live: live) {
            [weak rig] uri in
            let model = ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(), makeTranslation: rig.map { rig in { rig.model($0, activity: $1) } },
                makeSpeech: { ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in })) },
                appActivity: FakeAppActivity())
            made.viewModel = model
            return model
        })
        try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in try await body(host, tree) }
    }
}
#endif

// MARK: - Sessions

/// The reader's session tracker wired to `ReaderReady`'s lifecycle (Plan 4D Differs 3): the hosted
/// reader over a `ReaderHarness` whose tracker writes to `FakeReadingSessionRepository` on a
/// `ManualMillis` clock. The rules themselves (the app's activity, shown and hidden, the session's
/// place and language) are `ReaderViewModelLifecycleTests`'; this pins only the wiring no module
/// test can: a sheet presented over the reader does not make SwiftUI hide it (no `hidden()`).
extension ReaderScreenTests {
    private static let t0: Int64 = 1_700_000_000_000

    @Observable
    final class SessionModel {
        var shown = true
        var left = 0
    }

    /// The reader under `model`: the harness's view model, taken by `ReaderScreen` when it first appears
    /// (the host holds the harness weakly and the view model weakly, so the view model goes with the
    /// screen). With the harness gone nothing is shown; a view model asked for after its own went is a
    /// placeholder that loads nothing, and the test records it.
    struct SessionHost: View {
        let model: SessionModel
        weak var harness: ReaderHarness?
        let live: LiveAppearance

        init(model: SessionModel, harness: ReaderHarness) {
            self.model = model
            self.harness = harness
            live = harness.live
        }

        var body: some View {
            if model.shown, let viewModel = harness?.viewModel {
                ReaderScreen(
                    uri: ReaderHarness.uri, makeViewModel: { [weak viewModel] _ in viewModel ?? Self.gone() },
                    appearance: live
                ) {
                    model.left += 1
                }
            }
        }

        /// A view model for a harness that has gone: no book file, nothing parsed.
        private static func gone() -> ReaderViewModel {
            Issue.record("the host asked for the harness's view model after it had gone")
            let preferences = FakeReadingPreferences()
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("mirrolit-gone-\(UUID().uuidString)")
            return ReaderViewModel(
                uri: ReaderHarness.uri, files: FakeBookFiles(root: root),
                parse: ParseBookUseCase(
                    parsers: [], environment: ParserEnvironment(filesDir: root, cacheDir: root), crashReporter: .none),
                preferences: preferences, appearance: LiveAppearance(preferences: preferences),
                pictureSizes: PictureSizes(), appActivity: FakeAppActivity())
        }
    }

    /// The sessions' repository and clock, and the tracker factory for a harness.
    final class SessionRig: Sendable {
        let repository = FakeReadingSessionRepository()
        /// Starts at `t0`.
        let clock = ManualMillis(1_700_000_000_000)

        @MainActor
        func make(_ uri: String) -> ReaderSessionTracker {
            let clock = clock
            return ReaderSessionTracker(
                uri: uri, repository: repository, now: { clock.now },
                background: RecordingBackgroundWork(log: EventLog()), crashReporter: .none)
        }
    }

    /// `harness`'s reader hosted under `model` while `body` runs.
    private static func hostSessions(
        _ harness: ReaderHarness, model: SessionModel, _ body: (UIViewController, HostedTree) async throws -> Void
    ) async throws {
        let host = UIHostingController(rootView: SessionHost(model: model, harness: harness))
        try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in try await body(host, tree) }
    }

    @Test("the Bookmarks sheet over the reader keeps the session running", .timeLimit(.minutes(1)))
    func sessionRunsUnderASheet() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let rig = SessionRig()
        let bookmarks = FakeBookmarkRepository()
        let harness = try ReaderHarness(
            files: files, results: [.success(Self.book("book-a"))],
            makeBookmarks: { ReaderBookmarks(uri: $0, repository: bookmarks, crashReporter: .none) },
            makeSessions: { rig.make($0) })
        let model = SessionModel()
        let tracker = try #require(harness.viewModel.sessions)
        try await Self.hostSessions(harness, model: model) { host, tree in
            await tree.settle { _ in
                Self.controller(in: host) != nil && tracker.startedAt != nil && tree.element("reader:bookmarksButton") != nil
            }
            rig.clock.now = Self.t0 + 30_000

            harness.viewModel.open(.bookmarks)
            await tree.settle { _ in tree.element("bookmarks_toggle") != nil }

            try #require(tree.element("bookmarks_toggle") != nil, "precondition: the Bookmarks sheet is open")
            #expect(tracker.startedAt == Self.t0)
            #expect(rig.repository.calls.isEmpty)
        }
    }

    enum Leave: CaseIterable { case hidden, background, resignActive }

    /// The real list behind the view model's calls: nothing is awaited between the scroll and the
    /// check, so only the flush can have reported the place.
    @Test("leaving right after a scroll: the real list's place on top is saved within the call, and a session's end counts it", .timeLimit(.minutes(1)), arguments: Leave.allCases)
    func leavingRightAfterAScroll(_ leave: Leave) async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let rig = SessionRig()
        let book = Self.book("book-a")
        let harness = try ReaderHarness(files: files, results: [.success(book)], makeSessions: { rig.make($0) })
        let model = SessionModel()
        let viewModel = harness.viewModel
        let tracker = try #require(viewModel.sessions)
        try await Self.hostSessions(harness, model: model) { host, tree in
            await tree.settle { _ in Self.controller(in: host) != nil && tracker.startedAt != nil }
            let list = try #require(Self.controller(in: host))
            rig.clock.now = Self.t0 + 30_000
            list.scrollViewWillBeginDragging(list.collectionView)
            list.collectionView.contentOffset.y += 600
            list.scrollViewDidEndDragging(list.collectionView, willDecelerate: false)
            tree.window.layoutIfNeeded()
            let shown = list.currentPosition()
            let advanced = book.paragraphsAdvanced(from: .START, to: shown)
            try #require(advanced > 0 && viewModel.position == .START, "precondition: scrolled, not reported yet")

            switch leave {
            case .hidden: viewModel.hidden()
            case .background: harness.activity.send(.enteredBackground)
            case .resignActive: harness.activity.send(.resignedActive)
            }
            #expect(viewModel.position == shown)
            #expect(harness.preferences.getReadingPosition(ReaderHarness.uri) == shown)
            guard leave != .resignActive else { return }
            await eventually { !rig.repository.recorded.isEmpty }
            #expect(rig.repository.recorded.map(\.paragraphsRead) == [advanced])
        }
    }

    /// The same through SwiftUI's own teardown, whichever of the list's dismantling and the screen's
    /// `onDisappear` comes first. A run slower than 300 ms between the scroll and the teardown would
    /// pass without the flush, never fail with it.
    @Test("the reader taken off the screen right after a scroll: the session counts the scroll", .timeLimit(.minutes(1)))
    func teardownRightAfterAScroll() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let rig = SessionRig()
        let book = Self.book("book-a")
        let harness = try ReaderHarness(files: files, results: [.success(book)], makeSessions: { rig.make($0) })
        let model = SessionModel()
        let tracker = try #require(harness.viewModel.sessions)
        try await Self.hostSessions(harness, model: model) { host, tree in
            await tree.settle { _ in Self.controller(in: host) != nil && tracker.startedAt != nil }
            let list = try #require(Self.controller(in: host))
            rig.clock.now = Self.t0 + 30_000
            list.scrollViewWillBeginDragging(list.collectionView)
            list.collectionView.contentOffset.y += 600
            list.scrollViewDidEndDragging(list.collectionView, willDecelerate: false)
            tree.window.layoutIfNeeded()
            let advanced = book.paragraphsAdvanced(from: .START, to: list.currentPosition())
            try #require(advanced > 0, "precondition: scrolled")

            model.shown = false
            await tree.settle { _ in !rig.repository.recorded.isEmpty }
            #expect(rig.repository.recorded.map(\.paragraphsRead) == [advanced])
            #expect(model.left == 1, "the Library hears of the leave once: the place was saved before it")
        }
    }
}
