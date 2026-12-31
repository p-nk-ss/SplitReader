import MirrolitCore
import MirrolitCoreTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The five tabs as drawn: each stands on the palette's page with the palette's cards, in every palette,
/// and follows a palette chosen while it shows.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct TabLookTests {
    enum Screen: CaseIterable { case library, emptyLibrary, catalog, catalogError, almanac, words, emptyWords, settings }

    private static let size = CGSize(width: 393, height: 852)

    private static func appearance(_ key: ReaderThemeKey) -> LiveAppearance {
        let preferences = FakeReadingPreferences()
        preferences.updateAppearance { var a = $0; a.theme = key; return a }
        return LiveAppearance(preferences: preferences)
    }

    /// Hosts `screen` once it shows what it is about, `ready` being an element of it.
    private static func host(
        _ screen: Screen, _ appearance: LiveAppearance, _ body: (HostedTree) async throws -> Void
    ) async throws {
        func show(_ view: some View, ready: String) async throws {
            try await HostedTree.host(UIHostingController(rootView: view), size: size) { tree in
                let there = await tree.settle { $0.contains { $0.identifier == ready || $0.label == ready } }
                try #require(there, "\(screen): no \(ready)")
                try await body(tree)
            }
        }
        func word(_ id: Int64, _ text: String) -> SavedWord {
            SavedWord(
                id: id, word: text, sourceLang: "en", targetLang: "ru", translation: "бежать", bookUri: "k",
                bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "c", note: nil, savedAt: 1_797_595_200_000)
        }
        switch screen {
        case .library, .emptyLibrary:
            let library = FakeBookLibraryRepository()
            if screen == .library { library.put("a", title: "Book", chapterCount: 10) }
            let h = try LibraryHarness(library: library)
            defer { h.close() }
            if screen == .library { h.preferences.saveProgress("a", 0.3) }
            let summary = LibrarySummaryModel(
                sessions: FakeReadingSessionRepository(), words: FakeSavedWordRepository(), now: { 0 },
                calendar: { utcCalendar }, appActivity: FakeAppActivity())
            try await show(
                LibraryScreen(
                    viewModel: h.viewModel, summary: summary, appearance: appearance,
                    makeReader: { _ in fatalError("no reader") }),
                ready: screen == .library ? "Continue reading" : "Your library is empty")
        case .catalog, .catalogError:
            let h = try CatalogHarness()
            defer { h.close() }
            if screen == .catalog {
                h.catalog.listing = ["1", "2", "3", "4", "5", "6"].map { catalogBook($0) }
            } else {
                h.catalog.searchFailure = FakeFailure("boom")
            }
            try await show(
                CatalogScreen(
                    viewModel: h.viewModel, covers: CatalogCovers(transport: FakeCatalogTransport()), appearance: appearance,
                    makeReader: { _ in fatalError("no reader") }, onReaderClosed: {}),
                ready: screen == .catalog ? "POPULAR" : "Retry")
        case .almanac:
            let viewModel = AlmanacViewModel(
                sessions: FakeReadingSessionRepository(), words: FakeSavedWordRepository(), now: { 0 },
                calendar: { utcCalendar }, appActivity: FakeAppActivity())
            try await show(AlmanacScreen(viewModel: viewModel, appearance: appearance), ready: "almanac_empty_title")
        case .words, .emptyWords:
            let repository = FakeSavedWordRepository()
            if screen == .words { repository.seed([word(1, "run"), word(2, "walk")]) }
            let viewModel = WordsViewModel(
                repository: repository, crashReporter: FakeCrashReporter(),
                notice: TransientNotice(clock: TestClock(), announce: { _ in }), synthesizer: FakeSpeechSynthesizer(),
                now: { 1_797_595_200_000 }, calendar: { utcCalendar })
            try await show(
                WordsScreen(viewModel: viewModel, appearance: appearance),
                ready: screen == .words ? "word_row_en_run" : "words_empty")
        case .settings:
            let viewModel = SettingsViewModel(
                translation: FakeSettingsTranslation(), preferences: FakeReadingPreferences(),
                synthesizer: FakeSpeechSynthesizer(), notice: TransientNotice(clock: TestClock(), announce: { _ in }))
            try await show(
                SettingsScreen(entitlement: FakeEntitlement(), appearance: appearance, viewModel: viewModel),
                ready: "theme_NIGHT")
        }
    }

    /// The share of the window's pixels in `color`, and whether the strip along the left edge (the page:
    /// nothing stands within 8 pt of it) is `bg` throughout.
    private static func look(_ tree: HostedTree, _ palette: ReaderPalette) -> (page: Bool, cards: Double) {
        func near(_ a: WordDetailTests.RGB, _ b: UIColor) -> Bool { WordDetailTests.distance(a, WordDetailTests.rgb(b)) < 3 }
        let strip = WordDetailTests.pixels(tree.window, in: CGRect(x: 1, y: 60, width: 6, height: 700))
        let all = WordDetailTests.pixels(tree.window, in: CGRect(x: 0, y: 100, width: 393, height: 652))
        return (strip.allSatisfy { near($0, palette.bg) }, Double(all.filter { near($0, palette.bg2) }.count) / Double(all.count))
    }

    /// Whether some line at least 100 pt long is drawn in `color`: a separator, a card's border.
    private static func hasLine(_ tree: HostedTree, _ color: UIColor) -> Bool {
        let rect = CGRect(x: 0, y: 100, width: 393, height: 652)
        let pixels = WordDetailTests.pixels(tree.window, in: rect)
        let perRow = pixels.count / Int(rect.height)
        let wanted = WordDetailTests.rgb(color)
        return stride(from: 0, to: pixels.count - perRow + 1, by: perRow).contains { start in
            pixels[start..<(start + perRow)].filter { WordDetailTests.distance($0, wanted) < 6 }.count > perRow / 4
        }
    }

    /// How many pixels of the letters below the title are in `ink` and in `other`. Settings' first card shows
    /// every palette's own colours; there the rows under it are read.
    private static func letters(_ tree: HostedTree, _ screen: Screen, in ink: UIColor, not other: UIColor) -> (Int, Int) {
        let top: CGFloat = screen == .settings ? 500 : 100
        let pixels = WordDetailTests.pixels(tree.window, in: CGRect(x: 0, y: top, width: 393, height: 752 - top))
        func count(_ color: UIColor) -> Int {
            let wanted = WordDetailTests.rgb(color)
            return pixels.filter { WordDetailTests.distance($0, wanted) < 12 }.count
        }
        return (count(ink), count(other))
    }

    /// What a screen has on cards; the empty and error states have none.
    private static func hasCards(_ screen: Screen) -> Bool {
        ![.emptyLibrary, .catalogError, .emptyWords].contains(screen)
    }

    @Test("every tab stands on the palette's page, its rows and cards on the palette's card", arguments: Screen.allCases, ReaderThemeKey.allCases)
    func pageAndCards(_ screen: Screen, _ key: ReaderThemeKey) async throws {
        try await Self.host(screen, Self.appearance(key)) { tree in
            let look = Self.look(tree, .of(key))
            #expect(look.page, "\(screen) on \(key): the page is not bg")
            #expect(!Self.hasCards(screen) || look.cards > 0.03, "\(screen) on \(key): \(look.cards) of it is bg2")
        }
    }

    @Test("a palette chosen while the tab shows is drawn at once", arguments: Screen.allCases)
    func paletteChange(_ screen: Screen) async throws {
        let appearance = Self.appearance(.PAPER)
        try await Self.host(screen, appearance) { tree in
            try #require(Self.look(tree, .of(.PAPER)).page, "precondition: Paper")
            appearance.update { var a = $0; a.theme = .NIGHT; return a }
            await tree.pump(passes: 40)
            let look = Self.look(tree, .of(.NIGHT))
            #expect(look.page, "\(screen): the page did not change")
            #expect(!Self.hasCards(screen) || look.cards > 0.03, "\(screen): \(look.cards) of it is Night's bg2")
            let (new, old) = Self.letters(tree, screen, in: ReaderPalette.of(.NIGHT).ink, not: ReaderPalette.of(.PAPER).ink)
            #expect(new > 20, "\(screen): \(new) pixels of its letters are Night's ink")
            // A cover without a picture is drawn in its own colours, one of them near Paper's ink.
            #expect(old == 0 || screen == .library, "\(screen): \(old) pixels kept Paper's ink")
            #expect(!Self.hasLine(tree, ReaderPalette.of(.PAPER).edge), "\(screen): a line kept Paper's edge")
            if [.catalog, .words].contains(screen) {
                #expect(Self.hasLine(tree, ReaderPalette.of(.NIGHT).edge), "\(screen): no line in Night's edge")
            }
        }
    }
}
