import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// `ReaderScreen` in a SwiftUI host: another `uri` opens another book, and the old book's list
/// reports its last place to the old book as it goes.
@MainActor
struct ReaderScreenTests {
    @Observable
    final class Model {
        var uri = "book-a"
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

    @Test("another uri opens another book; the old book's last place is saved under the old uri")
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

        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: Host(model: model, live: live) { uri in
            model.made.append(uri)
            if uri == "book-b" { oldSpeechBeforeNewBook = speeches["book-a"]?.calls }
            let synthesizer = FakeSpeechSynthesizer()
            speeches[uri] = synthesizer
            return ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(),
                makeSpeech: { ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in })) })
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() async {
            for _ in 0..<20 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        func shownTitle() -> String? { Self.controller(in: host)?.content.book.title }

        for _ in 0..<100 where shownTitle() == nil { await settle() }
        #expect(shownTitle() == "book-a")
        let list = try #require(Self.controller(in: host))
        list.scrollViewWillBeginDragging(list.collectionView)
        list.collectionView.contentOffset.y += 600
        await settle()
        let seen = list.currentPosition()
        #expect(seen != .START)
        try #require(speeches["book-a"]?.calls == [], "precondition: nothing stopped the speech yet")

        model.uri = "book-b"
        for _ in 0..<100 where shownTitle() != "book-b" { await settle() }

        #expect(model.made == ["book-a", "book-b"])
        #expect(shownTitle() == "book-b")
        #expect(preferences.getReadingPosition("book-a") == seen)
        #expect(preferences.getReadingPosition("book-b") == .START)
        #expect(model.left >= 1)  // the old book's screen part went: the Library hears of it
        // The old book's speech was cut before the new book's view model was made.
        #expect(oldSpeechBeforeNewBook == [.stop])
        #expect(speeches["book-b"]?.calls == [])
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

        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: Host(model: Model(), live: live) { uri in
            let model = ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(),
                makeBookmarks: { ReaderBookmarks(uri: $0, repository: repository, crashReporter: .none) })
            made = model
            return model
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() async {
            for _ in 0..<20 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        func shown() -> Bool { Self.controller(in: host) != nil }

        for _ in 0..<100 where !shown() { await settle() }
        #expect(shown())
        let bookmarks = try #require(made?.bookmarks)
        for _ in 0..<100 where bookmarks.bookmarks.isEmpty { await settle() }
        #expect(bookmarks.bookmarks == [bookmark(1, 0, 3, uri: "book-a")])

        repository.seed([bookmark(1, 0, 3, uri: "book-a"), bookmark(2, 0, 7, uri: "book-a")])
        for _ in 0..<100 where bookmarks.bookmarks.count < 2 { await settle() }
        #expect(bookmarks.bookmarks == [bookmark(1, 0, 3, uri: "book-a"), bookmark(2, 0, 7, uri: "book-a")])
    }

    @Test("opening the Bookmarks sheet reports the place the list shows at once, not 300 ms later")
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
                makeBookmarks: { ReaderBookmarks(uri: $0, repository: repository, crashReporter: .none) })
            made = model
            return model
        })

        try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in
            await tree.settle { _ in Self.controller(in: host) != nil && tree.element("reader:bookmarksButton") != nil }
            let list = try #require(Self.controller(in: host))
            let viewModel = try #require(made)
            // The button found before the scroll: walking the tree takes time the 300 ms do not have.
            let button = try #require(tree.element("reader:bookmarksButton"))
            // Preconditions of the test, not claims about the app: a fresh book at its start, a
            // scroll that really moved the list, and a check made inside the 300 ms.
            try #require(viewModel.position == .START, "position is START before")

            list.scrollViewWillBeginDragging(list.collectionView)
            list.collectionView.contentOffset.y += 600
            list.scrollViewDidEndDragging(list.collectionView, willDecelerate: false)
            tree.window.layoutIfNeeded()
            let shown = list.currentPosition()
            try #require(shown != .START, "the list moved (shown != START)")
            let scrolled = Date()
            _ = button.node.accessibilityActivate()
            for _ in 0..<6 {
                tree.window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
            let elapsed = Date().timeIntervalSince(scrolled)
            try #require(elapsed < ReaderListController.reportDelay, "checked \(elapsed) s after the scroll")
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
            do {
                try await Task.sleep(for: .seconds(3_600))
            } catch {
                lock.withLock { _cancelled = true }
                throw error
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

        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: StackHost(stack: stack, live: live) { uri in
            let made = ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(),
                makeSpeech: { ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in })) })
            model = made
            return made
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() async {
            for _ in 0..<20 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }

        for _ in 0..<100 where !parser.started { await settle() }
        #expect(parser.started)
        try #require(synthesizer.calls == [], "precondition: nothing stopped the speech yet")

        // What the loading screen's Back does (`dismiss`): the reader leaves the stack.
        stack.path.removeAll()
        for _ in 0..<100 where !parser.cancelled { await settle() }
        #expect(parser.cancelled, "the parse still runs after the reader left")
        // Leaving while the book loads cuts the reader's speech too.
        for _ in 0..<100 where synthesizer.calls.isEmpty { await settle() }
        #expect(synthesizer.calls == [.stop])
        // The cancelled load changed nothing: no failure shown, no book, no jump (a later open loads again).
        guard case .loading = model?.state else {
            Issue.record("the state changed: \(String(describing: model?.state))")
            return
        }
    }

    @Test("leaving the reader with its book shown cuts its speech")
    func leavingTheShownBookStopsSpeech() async throws {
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
        let stack = Stack()
        let synthesizer = FakeSpeechSynthesizer()
        let host = UIHostingController(rootView: StackHost(stack: stack, live: live) { uri in
            ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(),
                makeSpeech: { ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in })) })
        })

        try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in
            await tree.settle { _ in Self.controller(in: host) != nil }
            try #require(Self.controller(in: host) != nil, "precondition: the book is shown")
            try #require(synthesizer.calls == [], "precondition: nothing stopped the speech yet")

            stack.path.removeAll()
            await tree.settle { _ in !synthesizer.calls.isEmpty }

            #expect(synthesizer.calls == [.stop])
        }
    }

    @Test("speech stops when the app goes to the background, not when it is inactive or active")
    func speechLifecycle() {
        #expect(SpeechLifecycle.stops(at: .background))
        #expect(!SpeechLifecycle.stops(at: .inactive))
        #expect(!SpeechLifecycle.stops(at: .active))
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
            for _ in 0..<300 where made.viewModel != nil { try? await Task.sleep(for: .milliseconds(10)) }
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
                pictureSizes: PictureSizes(), makeTranslation: rig.map { rig in { rig.model($0) } },
                makeSpeech: { ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in })) })
            made.viewModel = model
            return model
        })
        try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in try await body(host, tree) }
    }
}
#endif
