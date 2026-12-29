import MirrolitCore
import MirrolitCoreTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

#if DEBUG
/// Facts about how the open reader is left, pinned before its lifecycle moves into
/// `ReaderViewModel` (Task 0 of the reader-module plan): the reader in a tab's navigation stack,
/// the tab switched under it with nothing else done. The app itself closes the reader for good when its
/// tab is left (`SelectedTab`, since 2026-12-29), so its tab change is not this one: these are SwiftUI's
/// facts and the module's answer to them. F4 (another
/// item reuses the pushed `ReaderScreen`) is pinned by `ReaderScreenTests.uriChangeOpensOtherBook`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReaderLifecycleFactsTests {
    @Observable
    final class Tabs {
        var selection = AppTab.catalog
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
                Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                    NavigationStack { Text("Library shelf") }
                }
                Tab("Catalog", systemImage: "building.columns", value: AppTab.catalog) {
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
                pictureSizes: PictureSizes(), makeTranslation: rig.map { rig in { rig.model($0, activity: $1) } },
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
                        Self.controller(in: host)?.viewIfLoaded?.window != nil && translation.opens == 2
                    }
                    try #require(back, "precondition: the reader is on screen again, its translation reopened")
                }
                outcome.sameList = Self.controller(in: host) === list
                outcome.sameViewModel = made.viewModel === viewModel

                // A scroll to paragraphs never translated: the engine asks for them unless closed.
                let current = try #require(viewModel.translation)
                outcome.reopened = current === translation && translation.opens == 2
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
        /// The reader's translation after the return is the same one, opened a second time.
        var reopened = false
        var farTranslated = false
        var requestsAfterReturn = 0
        var returnClosed = false
    }

    /// F1 (seen in the app: "Open in" while a Catalog book is open) closed the translation for good
    /// until the fix: a tab switch runs both onDisappears, and `ReaderViewModel.shown` on the return
    /// opens the same translation again. `awayClosed` stays true on purpose: a hidden reader keeps no
    /// engine (the fix's choice); `returnClosed`, `farTranslated` and `requestsAfterReturn` flipped.
    @Test("F1: switching the tab under an open reader runs both onDisappears and closes its translation; the list is kept; on return the translation opens again and translates")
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
        // On return the same translation opens again and translates what was never translated.
        #expect(away.reopened, "the translation did not open again")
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

    /// V1, an observed fact, not a guarantee: the tab flipped away and straight back, the return
    /// started the moment an `onDisappear` has been seen (polled between frames, so SwiftUI has most
    /// likely run both by then; the run prints which it saw). In the runs seen the shown reader ends
    /// with an open translation. The module has no defence against a `hidden()` landing after the
    /// return's `shown()`; this test does not reach that order.
    @Test("V1: a fast tab flip (back at the first onDisappear) ends with the reader shown and its translation open")
    func fastTabFlipEndsOpen() async throws {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(.german)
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
                let first = try #require(viewModel.translation)
                let list = try #require(Self.controller(in: host))

                tabs.selection = .library
                let left = await tree.settle { _ in viewModel.hasLeft || !synthesizer.calls.isEmpty }
                try #require(left, "precondition: an onDisappear ran")
                // Which interleaving this run saw at the flip (SwiftUI guarantees none): both
                // onDisappears already, or only ReaderReady's (hidden) or only ReaderScreen's (close).
                let seen = switch (viewModel.hasLeft, !synthesizer.calls.isEmpty) {
                case (true, true): "both onDisappears before the return"
                case (true, false): "only hidden() before the return"
                default: "only close() before the return"
                }
                print("V1 observed: \(seen)")
                tabs.selection = .catalog
                await tree.settle { _ in
                    list.viewIfLoaded?.window != nil && first.opens == 2 && !first.isClosed
                }
                await first.untilOpened()
                _ = await tree.settle(passes: 40)

                try #require(list.viewIfLoaded?.window != nil, "precondition: the reader is on screen again")
                let current = try #require(viewModel.translation)
                #expect(!current.isClosed, "the shown reader's translation is closed after a fast tab flip (\(seen))")
            }
        }
    }
}
#endif
