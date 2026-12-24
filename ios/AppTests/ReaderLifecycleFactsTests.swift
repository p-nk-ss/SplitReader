import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

#if DEBUG
/// Facts about how the open reader is left, pinned before its lifecycle moves into
/// `ReaderViewModel` (Task 0 of the reader-module plan): the reader in a tab's navigation stack,
/// the tab switched under it as `RootTabs.onOpenURL` does (`selection = .library`).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReaderLifecycleFactsTests {
    @Observable
    final class Tabs {
        var selection = RootTabs.Destination.catalog
        var opened: String?
        var left = 0
    }

    /// `RootTabs`' shape: a `TabView` over `Tab`s, the Catalog's `NavigationStack` pushing the
    /// reader with `navigationDestination(item:)` as `CatalogScreen` does.
    struct TabsHost: View {
        @Bindable var tabs: Tabs
        let live: LiveAppearance
        let make: (String) -> ReaderViewModel

        var body: some View {
            TabView(selection: $tabs.selection) {
                Tab("Library", systemImage: "books.vertical", value: RootTabs.Destination.library) {
                    NavigationStack { Text("Library shelf") }
                }
                Tab("Catalog", systemImage: "building.columns", value: RootTabs.Destination.catalog) {
                    NavigationStack {
                        Text("Catalog list").navigationDestination(item: $tabs.opened) { uri in
                            ReaderScreen(uri: uri, makeViewModel: make, appearance: live) { tabs.left += 1 }
                        }
                    }
                }
            }
        }
    }

    final class Made {
        var viewModel: ReaderViewModel?
    }

    private static func controller(in view: UIViewController) -> ReaderListController? {
        if let c = view as? ReaderListController { return c }
        for child in view.children { if let c = controller(in: child) { return c } }
        return nil
    }

    static func tabBar(_ view: UIViewController) -> UITabBarController? {
        if let c = view as? UITabBarController { return c }
        for child in view.children { if let c = tabBar(child) { return c } }
        return nil
    }

    private static let paragraphs = 150
    private static let far = 120

    private static func book() -> Book {
        Book(
            title: "book-a", author: "A",
            chapters: [Chapter(index: 0, title: "One", paragraphs: (0..<paragraphs).map { "p\($0) run fast now" })],
            filePath: "book-a")
    }

    /// The reader for `book()` (DeepL through the rig's transport) in `TabsHost` while `body` runs.
    private static func hosted(
        rig: TranslationRig, files: ReaderTestFiles, synthesizer: FakeSpeechSynthesizer, made: Made, tabs: Tabs,
        _ body: (UIViewController, HostedTree) async throws -> Void
    ) async throws {
        let books = files.root.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try Data("a book".utf8).write(to: books.appendingPathComponent("book-a.epub"))
        let parse = ParseBookUseCase(
            parsers: [ScriptedBookParser([.success(book())])],
            environment: ParserEnvironment(
                filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
            crashReporter: .none)
        let bookFiles = FakeBookFiles(root: files.root)
        let preferences = rig.preferences
        let live = rig.live
        let host = UIHostingController(rootView: TabsHost(tabs: tabs, live: live) { [weak rig] uri in
            let model = ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(), makeTranslation: rig.map { rig in { rig.model($0) } },
                makeSpeech: { ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in })) },
                appActivity: FakeAppActivity())
            made.viewModel = model
            return model
        })
        try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in try await body(host, tree) }
        made.viewModel = nil
    }

    /// F1, and its control: the tab switched away from the reader and back, then a scroll to a
    /// paragraph never translated before. `switchTabs: false` is the same scroll without the switch.
    private func leaveByTabAndReturn(switchTabs: Bool) async throws -> Outcome {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(.german)
        var outcome = Outcome()
        try await withTranslationRig(preferences: preferences) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let files = try ReaderTestFiles()
            defer { files.close() }
            let synthesizer = FakeSpeechSynthesizer()
            let made = Made()
            let tabs = Tabs()
            try await Self.hosted(rig: rig, files: files, synthesizer: synthesizer, made: made, tabs: tabs) { host, tree in
                tabs.opened = "book-a"
                await tree.settle { _ in Self.controller(in: host) != nil && made.viewModel?.translation?.snapshot.text(0, 0) != "" }
                let viewModel = try #require(made.viewModel)
                let translation = try #require(viewModel.translation)
                let list = try #require(Self.controller(in: host))
                try #require(translation.snapshot.text(0, 0) != "", "precondition: the first paragraph is translated")
                try #require(translation.snapshot.text(0, Self.far) == "", "precondition: the far paragraph is not")
                try #require(!translation.isClosed && !viewModel.hasLeft && synthesizer.calls.isEmpty)

                if switchTabs {
                    tabs.selection = .library
                    // The switch is done when the Catalog's stack (and the list in it) left the window;
                    // the tab bar's own index changes at once, the disappearance a few frames later.
                    // Both onDisappears have run once the list left the window, the screen has left
                    // (ReaderReady's) and the speech was stopped (ReaderScreen's): their order is not given.
                    let gone = await tree.settle { _ in
                        list.viewIfLoaded?.window == nil && viewModel.hasLeft && !synthesizer.calls.isEmpty
                    }
                    try #require(gone, "precondition: the Catalog tab went off screen and both onDisappears ran")
                    try #require(Self.tabBar(host)?.selectedIndex == 0, "precondition: the Library tab is selected")
                    outcome.awayClosed = translation.isClosed
                    outcome.awayHasLeft = viewModel.hasLeft
                    outcome.awaySpeech = synthesizer.calls
                    outcome.awayLeft = tabs.left

                    tabs.selection = .catalog
                    let back = await tree.settle { _ in
                        Self.controller(in: host)?.viewIfLoaded?.window != nil && viewModel.translation !== translation
                    }
                    try #require(back, "precondition: the reader is on screen again, its translation reopened")
                }
                outcome.sameList = Self.controller(in: host) === list
                outcome.sameViewModel = made.viewModel === viewModel

                // A scroll to paragraphs never translated: the engine asks for them unless closed.
                let current = try #require(viewModel.translation)
                outcome.reopened = current !== translation
                let sent = rig.transport.deeplRequests.count
                let shown = try #require(Self.controller(in: host))
                shown.scrollViewWillBeginDragging(shown.collectionView)
                shown.collectionView.contentOffset.y = shown.collectionView.contentSize.height * CGFloat(Self.far) / CGFloat(Self.paragraphs)
                shown.scrollViewDidEndDragging(shown.collectionView, willDecelerate: false)
                await tree.settle(until: { _ in current.snapshot.text(0, Self.far) != "" }, passes: 600)
                outcome.farTranslated = current.snapshot.text(0, Self.far) != ""
                outcome.requestsAfterReturn = rig.transport.deeplRequests.count - sent
                outcome.returnClosed = current.isClosed
            }
        }
        return outcome
    }

    struct Outcome {
        var awayClosed = false
        var awayHasLeft = false
        var awaySpeech: [FakeSpeechSynthesizer.Call] = []
        var awayLeft = 0
        var sameList = false
        var sameViewModel = false
        /// The reader's translation after the return is another (fresh) one.
        var reopened = false
        var farTranslated = false
        var requestsAfterReturn = 0
        var returnClosed = false
    }

    /// F1 (seen in the app: "Open in" while a Catalog book is open) closed the translation for good
    /// until the fix: a tab switch runs both onDisappears, and `ReaderViewModel.shown` on the return
    /// reopens a fresh translation. `awayClosed` stays true on purpose: a hidden reader keeps no
    /// engine (the fix's choice); `returnClosed`, `farTranslated` and `requestsAfterReturn` flipped.
    @Test("F1: switching the tab under an open reader runs both onDisappears and closes its translation; the list is kept; on return a fresh translation translates")
    func tabSwitchReopensTranslationOnReturn() async throws {
        let away = try await leaveByTabAndReturn(switchTabs: true)
        // ReaderReady.onDisappear (hidden) and ReaderScreen.onDisappear (the speech stop) both ran.
        #expect(away.awayHasLeft, "ReaderReady.onDisappear did not run (hidden)")
        // At least once: hidden() calls it, and again for a save that lands after it.
        #expect(away.awayLeft >= 1, "onLeave ran \(away.awayLeft) times")
        #expect(away.awaySpeech == [.stop], "ReaderScreen.onDisappear did not run (speech stop): \(away.awaySpeech)")
        #expect(away.awayClosed, "the translation is still open while the reader's tab is away")
        // The list is kept, not dismantled: the same controller on return.
        #expect(away.sameList, "the list was rebuilt on return")
        #expect(away.sameViewModel)
        // On return a fresh translation translates what was never translated.
        #expect(away.reopened, "the closed translation is still the reader's")
        #expect(!away.returnClosed)
        #expect(away.farTranslated, "no paragraph was translated after the return")
        #expect(away.requestsAfterReturn > 0)
    }

    @Test("F1's control: the same scroll without the tab switch translates the far paragraph")
    func scrollWithoutTabSwitchTranslates() async throws {
        let stayed = try await leaveByTabAndReturn(switchTabs: false)
        #expect(!stayed.returnClosed)
        #expect(stayed.farTranslated, "the scroll reached no untranslated paragraph: F1's test proves nothing")
        #expect(stayed.requestsAfterReturn > 0)
    }

    // MARK: - F4

    @Observable
    final class Opened {
        var uri: String?
    }

    /// The Library's shape: one `NavigationStack` pushing the reader with `navigationDestination(item:)`.
    struct StackHost: View {
        @Bindable var opened: Opened
        let live: LiveAppearance
        let make: (String) -> ReaderViewModel

        var body: some View {
            NavigationStack {
                Text("Shelf").navigationDestination(item: $opened.uri) { uri in
                    ReaderScreen(uri: uri, makeViewModel: make, appearance: live)
                }
            }
        }
    }

    static func navigation(_ view: UIViewController) -> UINavigationController? {
        if let c = view as? UINavigationController { return c }
        for child in view.children { if let c = navigation(child) { return c } }
        return nil
    }

    @Test("F4: another item while the reader shows reuses the pushed ReaderScreen: its task(id:) replaces the view model")
    func otherItemReusesReaderScreen() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let preferences = FakeReadingPreferences()
        let books = files.root.appendingPathComponent("books", isDirectory: true)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        for name in ["book-a", "book-b"] {
            try Data("a book".utf8).write(to: books.appendingPathComponent("\(name).epub"))
        }
        func book(_ title: String) -> Book {
            Book(title: title, author: "A", chapters: [Chapter(index: 0, title: "One", paragraphs: prose(40))], filePath: title)
        }
        let parse = ParseBookUseCase(
            parsers: [ScriptedBookParser([.success(book("book-a")), .success(book("book-b"))])],
            environment: ParserEnvironment(
                filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
            crashReporter: .none)
        let live = LiveAppearance(preferences: preferences)
        let bookFiles = FakeBookFiles(root: files.root)
        let opened = Opened()
        var made: [String] = []
        var speeches: [String: FakeSpeechSynthesizer] = [:]
        var oldSpeechWhenNewMade: [FakeSpeechSynthesizer.Call]?
        let host = UIHostingController(rootView: StackHost(opened: opened, live: live) { uri in
            made.append(uri)
            if uri == "book-b" { oldSpeechWhenNewMade = speeches["book-a"]?.calls }
            let synthesizer = FakeSpeechSynthesizer()
            speeches[uri] = synthesizer
            return ReaderViewModel(
                uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                pictureSizes: PictureSizes(),
                makeSpeech: { ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in })) },
                appActivity: FakeAppActivity())
        })
        try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in
            opened.uri = "book-a"
            await tree.settle { _ in Self.controller(in: host)?.content.book.title == "book-a" }
            let navigation = try #require(Self.navigation(host))
            try #require(navigation.viewControllers.count == 2, "precondition: the reader is pushed")
            try #require(speeches["book-a"]?.calls == [], "precondition: nothing stopped A's speech yet")

            opened.uri = "book-b"
            await tree.settle { _ in Self.controller(in: host)?.content.book.title == "book-b" }
            try #require(Self.controller(in: host)?.content.book.title == "book-b", "precondition: B is shown")
            try #require(made == ["book-a", "book-b"], "precondition: one view model per book: \(made)")

            // A's speech was stopped before B's view model was made: by the same ReaderScreen's
            // `.task(id:)` (its `viewModel` state kept A). A rebuilt screen (seen with `.id(uri)` on
            // it) makes B first and stops A only in the old screen's `onDisappear`, afterwards.
            #expect(oldSpeechWhenNewMade == [.stop], "A's speech when B was made: \(String(describing: oldSpeechWhenNewMade))")
        }
    }
}
#endif
