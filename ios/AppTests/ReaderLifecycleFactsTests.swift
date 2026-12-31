import MirrolitCore
import MirrolitCoreTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

#if DEBUG
/// A reader is shown once: what SwiftUI does to a pushed reader, and the screen's answer when it shows
/// one again. The reader stands in a tab's navigation stack and the tab is switched under it with
/// nothing else done. The app never does that (`SelectedTab` closes the reader and pops it), and no other
/// path is known that shows a pushed reader again; should one exist, the screen makes a new reader and
/// loads the book, never shows the ended one. Another item in the pushed `ReaderScreen` is pinned by
/// `ReaderScreenTests.uriChangeOpensOtherBook`.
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

    /// The view models the screen made, in order.
    final class Made {
        var all: [ReaderViewModel] = []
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

    /// About three screens and more below the start.
    private static let scroll: CGFloat = 4_000

    private static func book() -> Book {
        Book(
            title: "book-a", author: "A",
            chapters: [Chapter(index: 0, title: "One", paragraphs: (0..<150).map { "p\($0) run fast now" })],
            filePath: "book-a")
    }

    /// A reader for `book()` (DeepL through a rig's transport) in `TabsHost`, pushed, while `body` runs.
    /// Every parse gives the next of `results`, after `gate` when there is one.
    private static func hosted(
        results: [Result<Book, FakeFailure>] = [.success(book())], gate: Gate? = nil,
        _ body: @MainActor (UIViewController, HostedTree, Tabs, Made, FakeReadingPreferences) async throws -> Void
    ) async throws {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(.german)
        try await withTranslationRig(preferences: preferences) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let files = try ReaderTestFiles()
            defer { files.close() }
            let books = files.root.appendingPathComponent("books", isDirectory: true)
            try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
            try Data("a book".utf8).write(to: books.appendingPathComponent("book-a.epub"))
            let parse = ParseBookUseCase(
                parsers: [ScriptedBookParser(results, gate: gate)],
                environment: ParserEnvironment(
                    filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                    cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
                crashReporter: .none)
            let bookFiles = FakeBookFiles(root: files.root)
            let live = rig.live
            let tabs = Tabs()
            let made = Made()
            let host = UIHostingController(rootView: TabsHost(tabs: tabs, live: live) { [weak rig] uri in
                let model = ReaderViewModel(
                    uri: uri, files: bookFiles, parse: parse, preferences: preferences, appearance: live,
                    pictureSizes: PictureSizes(), makeTranslation: rig.map { rig in { rig.model($0, activity: $1) } },
                    appActivity: FakeAppActivity())
                made.all.append(model)
                return model
            })
            try await HostedTree.host(host, size: ReaderListHarness.phone) { tree in
                tabs.opened = "book-a"
                try await body(host, tree, tabs, made, preferences)
            }
            made.all = []
        }
    }

    /// The list on screen now.
    private static func shownList(_ host: UIViewController) -> ReaderListController? {
        controller(in: host).flatMap { $0.viewIfLoaded?.window == nil ? nil : $0 }
    }

    private static func isReady(_ viewModel: ReaderViewModel?) -> Bool {
        if case .ready = viewModel?.state { true } else { false }
    }

    /// The paragraph on top of the list on screen, once it is translated.
    private static func translatedTop(_ host: UIViewController, _ viewModel: ReaderViewModel?) -> Int? {
        guard let paragraph = shownList(host)?.currentPosition().paragraph,
              viewModel?.translation?.snapshot.text(0, paragraph) == "[DEEPL] p\(paragraph) run fast now" else { return nil }
        return paragraph
    }

    @Test("a screen that appears again after its reader ended shows a new reader: the book at the place it was left, translated")
    func shownAgainMakesANewReader() async throws {
        try await Self.hosted { host, tree, tabs, made, preferences in
            await tree.settle { _ in Self.translatedTop(host, made.all.last) == 0 }
            let first = try #require(made.all.first)
            let list = try #require(Self.shownList(host))
            try #require(Self.translatedTop(host, first) == 0, "precondition: the book is shown and translated")
            list.scrollViewWillBeginDragging(list.collectionView)
            list.collectionView.contentOffset.y += Self.scroll
            list.scrollViewDidEndDragging(list.collectionView, willDecelerate: false)
            tree.window.layoutIfNeeded()
            let place = list.currentPosition()
            try #require(place.paragraph > 20, "precondition: scrolled far")

            tabs.selection = .library
            let gone = await tree.settle { _ in list.viewIfLoaded?.window == nil && first.translation?.isClosed == true && tabs.left > 0 }
            try #require(gone, "precondition: the reader went off screen, both onDisappears ran")
            #expect(preferences.getReadingPosition("book-a") == place)

            tabs.selection = .catalog
            await tree.settle(until: { _ in made.all.count > 1 && Self.translatedTop(host, made.all.last) != nil }, passes: 1_000)
            try #require(Self.shownList(host) != nil, "precondition: a reader is on screen again")
            #expect(made.all.count == 2, "\(made.all.count) readers made")
            #expect(first.translation?.isClosed == true, "the ended reader works again")
            #expect(made.all.last?.position == place)
            #expect(Self.translatedTop(host, made.all.last) == place.paragraph, "not at the place it was left, or not translated")
        }
    }

    enum Before: CaseIterable { case loading, failed }

    @Test("the same when the reader ended while its book was loading, or after it failed", arguments: Before.allCases)
    func shownAgainWithoutABook(_ before: Before) async throws {
        let gate = before == .loading ? Gate() : nil
        let results: [Result<Book, FakeFailure>] =
            before == .loading ? [.success(Self.book())] : [.failure(FakeFailure("Broken book")), .success(Self.book())]
        try await Self.hosted(results: results, gate: gate) { host, tree, tabs, made, _ in
            @MainActor func isStarted() -> Bool {
                if case .failed = made.all.first?.state { true } else { gate?.reached ?? false }
            }
            await tree.settle { _ in isStarted() }
            try #require(isStarted(), "precondition: \(before)")
            let first = try #require(made.all.first)

            tabs.selection = .library
            let gone = await tree.settle { _ in first.translation?.isClosed == true }
            try #require(gone, "precondition: the reader closed")
            tabs.selection = .catalog
            await tree.settle { _ in made.all.count > 1 }
            gate?.open()
            await tree.settle(until: { _ in Self.translatedTop(host, made.all.last) == 0 }, passes: 1_000)

            #expect(made.all.count == 2, "\(made.all.count) readers made")
            #expect(!Self.isReady(first), "the ended reader loaded the book")
            #expect(Self.translatedTop(host, made.all.last) == 0, "the book is not shown, or not translated")
        }
    }

    /// SwiftUI begins the item's task inside the update that brings the item (seen in iOS 26.5), so the
    /// second item's reader is made and closes the first even when it is gone in the next update. The
    /// order in which that task is cancelled before it begins could not be produced here; the screen's
    /// decision for it is `ReaderViewModelLifecycleTests.whatATaskKeeps`.
    @Test("another item and back while the first book loads: the book is shown by a new reader, no spinner stays")
    func anotherItemAndBackWhileLoading() async throws {
        let gate = Gate()
        try await Self.hosted(gate: gate) { host, tree, tabs, made, _ in
            await tree.settle { _ in gate.reached }
            let first = try #require(made.all.first)
            try #require(gate.reached && !Self.isReady(first), "precondition: the first book loads")

            tabs.opened = "book-b"
            tree.window.layoutIfNeeded()
            tabs.opened = "book-a"
            tree.window.layoutIfNeeded()
            gate.open()
            await tree.settle(until: { _ in Self.translatedTop(host, made.all.last) == 0 }, passes: 1_000)

            #expect(first.hasEnded && made.all.last !== first, "the first reader, its load cancelled, is still the screen's")
            #expect(made.all.last?.uri == "book-a")
            #expect(Self.translatedTop(host, made.all.last) == 0, "the book is not shown, or not translated")
        }
    }

    /// An observed fact, not a guarantee: the return starts the moment an `onDisappear` has been seen
    /// (polled between frames, so SwiftUI has most likely run both by then). The screen has no defence
    /// against a `hidden()` landing after the return's `onAppear`; this test does not reach that order.
    @Test("a fast tab flip (back at the first onDisappear) ends with a live reader on screen")
    func fastTabFlipEndsOpen() async throws {
        try await Self.hosted { host, tree, tabs, made, _ in
            await tree.settle { _ in Self.translatedTop(host, made.all.last) == 0 }
            let first = try #require(made.all.first)
            tabs.selection = .library
            let left = await tree.settle { _ in first.translation?.isClosed == true }
            try #require(left, "precondition: an onDisappear ran")
            tabs.selection = .catalog
            await tree.settle(until: { _ in made.all.count > 1 && Self.translatedTop(host, made.all.last) == 0 }, passes: 1_000)

            #expect(Self.shownList(host) != nil && made.all.last?.translation?.isClosed == false)
            #expect(Self.translatedTop(host, made.all.last) == 0)
        }
    }

    /// The premise of "shown once": an iPad window made narrow or wide again changes the size class and
    /// the tab bar's form under the open reader, and ends nothing.
    @Test("another width and size class keep the reader, its list and its translation")
    func anotherSizeClassKeepsTheReader() async throws {
        try await Self.hosted { host, tree, tabs, made, _ in
            await tree.settle { _ in Self.translatedTop(host, made.all.last) == 0 }
            let viewModel = try #require(made.all.first)
            for (size, sizeClass) in [
                (CGSize(width: 1_194, height: 834), UIUserInterfaceSizeClass.regular), (CGSize(width: 375, height: 834), .compact),
                (CGSize(width: 1_194, height: 834), .regular),
            ] {
                tree.window.frame.size = size
                host.traitOverrides.horizontalSizeClass = sizeClass
                let turned = await tree.settle { _ in Self.shownList(host)?.view.bounds.width == size.width }
                try #require(turned, "precondition: the list has the new width")
                try #require(Self.shownList(host)?.traitCollection.horizontalSizeClass == sizeClass)
                await tree.pump(passes: 60)
                #expect(made.all.count == 1 && Self.shownList(host) != nil)
                #expect(viewModel.translation?.isClosed == false && tabs.left == 0, "the reader ended at \(size)")
            }
        }
    }
}
#endif
