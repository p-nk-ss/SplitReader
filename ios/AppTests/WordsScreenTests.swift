import MirrolitCore
import MirrolitCoreTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The Words tab's list column (WordsMasterPane.kt, the plan's "Differs from Android" 10) hosted
/// over a real `WordsViewModel` and a fake repository: what it shows, what its controls call, and the
/// list changing under it (Review Focus 5).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WordsScreenTests {
    private static let phone = CGSize(width: 393, height: 852)
    private static let tablet = CGSize(width: 1194, height: 834)
    private static let day: Int64 = 86_400_000
    /// The injected "now": 2026-12-18 12:00 UTC.
    private static let now: Int64 = 1_797_595_200_000

    private static func word(
        _ id: Int64, _ text: String, _ lang: String, translation: String, savedAt: Int64
    ) -> SavedWord {
        SavedWord(
            id: id, word: text, sourceLang: lang, targetLang: lang == "en" ? "ru" : "en", translation: translation,
            bookUri: "book", bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "c", note: nil,
            savedAt: savedAt)
    }

    /// Two "en" words today, one "de" word yesterday.
    private static let three = [
        word(1, "haus", "de", translation: "house", savedAt: now - day - 1),
        word(2, "run", "en", translation: "бежать", savedAt: now - 3_600_000),
        word(3, "walk", "en", translation: "идти", savedAt: now - 60_000),
    ]

    private struct Harness {
        let viewModel: WordsViewModel
        let repository: FakeSavedWordRepository
        let speech: FakeSpeechSynthesizer
    }

    private static func harness(_ words: [SavedWord]) -> Harness {
        let repository = FakeSavedWordRepository()
        repository.seed(words)
        let notice = TransientNotice(clock: TestClock(), announce: { _ in })
        let speech = FakeSpeechSynthesizer()
        let viewModel = WordsViewModel(
            repository: repository, crashReporter: FakeCrashReporter(), notice: notice, synthesizer: speech,
            now: { now }, calendar: { utcCalendar })
        return Harness(viewModel: viewModel, repository: repository, speech: speech)
    }

    /// Hosts the screen at `size`; `regular` sets the environment's horizontal size class to regular.
    /// Measured (Task 8): the hosted split view follows that override (at 393 pt it switches to the
    /// two-column layout), and a 1194 pt window is regular on the iPhone simulator without it.
    private static func withScreen(
        _ h: Harness, size: CGSize = phone, regular: Bool = false, theme: ReaderThemeKey = .PAPER,
        _ body: (HostedTree) async throws -> Void
    ) async throws {
        let preferences = FakeReadingPreferences()
        preferences.updateAppearance { var appearance = $0; appearance.theme = theme; return appearance }
        let appearance = LiveAppearance(preferences: preferences)
        let screen = WordsScreen(viewModel: h.viewModel, appearance: appearance)
        let controller = regular
            ? UIHostingController(rootView: AnyView(screen.environment(\.horizontalSizeClass, .regular)))
            : UIHostingController(rootView: AnyView(screen))
        try await HostedTree.host(controller, size: size, body)
    }

    /// Performs `element`'s custom accessibility action `name` (what VoiceOver's Actions rotor does).
    private static func perform(_ name: String, on element: HostedTree.Element) throws {
        let actions = (element.node.accessibilityCustomActions ?? []).filter { $0.name == name }
        let action = try #require(actions.first, "no \(name) action: \(element)")
        if let handler = action.actionHandler {
            _ = handler(action)
        } else {
            _ = (action.target as? NSObject)?.perform(action.selector, with: action)
        }
    }

    @Test("no words: the empty text and its hint, 0 saved words, only the All pill")
    func noWords() async throws {
        let h = Self.harness([])
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("words_empty") != nil }

            #expect(tree.element("words_empty")?.label == "No saved words yet")
            #expect(tree.element("words_empty_hint")?.label == "Long-press any word in the reader\nto save it to your words.")
            #expect(tree.element("words_count")?.label == "0 saved words")
            let pills = tree.elements().compactMap(\.identifier).filter { $0.hasPrefix("words_pill_") }
            #expect(pills == ["words_pill_all"])
        }
    }

    /// The user's answer of 2026-12-19.
    @Test("a search that hides every word: No words match, no hint, the count of every saved word")
    func searchWithNoMatch() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("word_row_de_haus") != nil }

            h.viewModel.query = "zz"
            await tree.settle { _ in tree.element("words_no_match") != nil }

            #expect(tree.element("words_no_match")?.label == "No words match")
            #expect(tree.element("words_empty") == nil)
            #expect(tree.element("words_empty_hint") == nil)
            #expect(tree.element("words_count")?.label == "3 saved words")
            #expect(tree.element("word_row_de_haus") == nil)
        }
    }

    @Test("a search with no saved words at all: No saved words yet with its hint, not No words match")
    func searchWithNoWordsIsNotNoMatch() async throws {
        let h = Self.harness([])
        h.viewModel.query = "zz"
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("words_empty") != nil || tree.element("words_no_match") != nil }
            #expect(tree.element("words_no_match") == nil)
            #expect(tree.element("words_empty")?.label == "No saved words yet")
            #expect(tree.element("words_empty_hint") != nil)
        }
    }

    @Test("three words: the count, TODAY above YESTERDAY, a row's label and badge, the pills All, DE, EN")
    func threeWords() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("word_row_de_haus") != nil }

            #expect(tree.element("words_count")?.label == "3 saved words")
            #expect(tree.element("words_empty") == nil)
            let today = try #require(tree.element("words_group_0"))
            let yesterday = try #require(tree.element("words_group_1"))
            #expect(today.label == "TODAY")
            #expect(yesterday.label == "YESTERDAY")
            #expect(today.node.accessibilityFrame.maxY <= yesterday.node.accessibilityFrame.minY)
            let run = try #require(tree.element("word_row_en_run"))
            #expect(run.label == "run, бежать")
            #expect(run.value == "EN")
            #expect(run.traits.contains(.button))
            let pills = tree.elements().filter { $0.identifier?.hasPrefix("words_pill_") == true }
                .sorted { $0.node.accessibilityFrame.minX < $1.node.accessibilityFrame.minX }
            #expect(pills.map(\.label) == ["All", "DE", "EN"])
            #expect(pills.map(\.identifier) == ["words_pill_all", "words_pill_de", "words_pill_en"])
            #expect(pills.map { $0.traits.contains(.selected) } == [true, false, false])
        }
    }

    @Test("activating the DE pill picks German")
    func pillPicksLanguage() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("words_pill_de") != nil }

            _ = try #require(tree.element("words_pill_de")).node.accessibilityActivate()

            #expect(h.viewModel.filter == .language("de"))
            await tree.settle { _ in tree.element("word_row_en_run") == nil }
            #expect(tree.element("word_row_en_run") == nil)
            #expect(tree.element("words_pill_de")?.traits.contains(.selected) == true)
        }
    }

    @Test("a row's Delete action asks for the confirmation and deletes nothing")
    func deleteActionAsks() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("word_row_en_run") != nil }

            try Self.perform("Delete", on: try #require(tree.element("word_row_en_run")))
            // A few passes, so a delete task started by the action would have reached the repository.
            await tree.settle(passes: 20)

            #expect(h.viewModel.pendingDelete?.id == 2)
            #expect(!h.repository.calls.contains { if case .delete = $0 { true } else { false } })
            h.viewModel.cancelDelete()
        }
    }

    @Test("the confirmation's message")
    func deleteMessage() {
        #expect(WordsScreen.deleteMessage("run") == "\"run\" will be removed from your dictionary.")
    }

    @Test("regular width with nothing selected: the detail column says Select a word")
    func selectPrompt() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h, size: Self.tablet, regular: true) { tree in
            await tree.settle { _ in tree.element("words_select_prompt") != nil && tree.element("word_row_en_run") != nil }

            #expect(tree.element("words_select_prompt")?.label == "Select a word")
            #expect(tree.element("word_row_en_run") != nil)
        }
    }

    @Test("regular width: Pronounce in the detail speaks the selected word in its sourceLang")
    func pronounceOnRegular() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h, size: Self.tablet, regular: true) { tree in
            await tree.settle { _ in tree.element("word_row_de_haus") != nil }
            h.viewModel.selectedID = 1
            await tree.settle { _ in tree.element("word_detail_pronounce") != nil }

            _ = try #require(tree.element("word_detail_pronounce")).node.accessibilityActivate()

            #expect(h.speech.calls == [.speak(text: "haus", code: "de")])
        }
    }

    @Test("regular width: the selected word deleted from its row's action closes the detail to the prompt")
    func selectedDeletedOnRegular() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h, size: Self.tablet, regular: true) { tree in
            await tree.settle { _ in tree.element("word_row_en_run") != nil }
            h.viewModel.selectedID = 2
            await tree.settle { _ in tree.element("word_detail_word") != nil }
            #expect(tree.element("words_select_prompt") == nil)
            #expect(tree.element("word_detail_word")?.label == "run")

            try Self.perform("Delete", on: try #require(tree.element("word_row_en_run")))
            await h.viewModel.confirmDelete()?.value
            await tree.settle { _ in tree.element("words_select_prompt") != nil }

            #expect(h.viewModel.selectedID == nil)
            #expect(tree.element("words_select_prompt")?.label == "Select a word")
            #expect(tree.element("word_row_en_run") == nil)
        }
    }

    @Test("compact width: a selection pushes the detail over the list, and a nil selection returns to it")
    func compactReturnsToList() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("word_row_en_run") != nil }
            h.viewModel.selectedID = 2
            await tree.settle { _ in tree.element("word_detail_word") != nil && tree.element("word_row_en_run") == nil }
            #expect(tree.element("word_detail_word") != nil)
            #expect(tree.element("word_row_en_run") == nil)

            h.viewModel.selectedID = nil
            await tree.settle { _ in tree.element("word_row_en_run") != nil && tree.element("word_detail_word") == nil }

            #expect(tree.element("word_row_en_run") != nil)
            #expect(tree.element("word_detail_word") == nil)
        }
    }

    @Test("the detail's Add note opens the note sheet, whose Save stores the note for that word; Delete asks")
    func detailNoteAndDelete() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h) { tree in
            await tree.settle { $0.contains { $0.identifier == "word_row_en_run" } }
            h.viewModel.selectedID = 2
            await tree.settle { $0.contains { $0.identifier == "word_detail_add_note" } }

            _ = try #require(tree.element("word_detail_add_note")).node.accessibilityActivate()
            await tree.settle { $0.contains { $0.identifier == "word_note_save" } }
            _ = try #require(tree.element("word_note_save")).node.accessibilityActivate()

            await eventually { h.repository.calls.contains(.updateNote(2, "")) }
            #expect(h.repository.calls.contains(.updateNote(2, "")))
            await tree.settle { !$0.contains { $0.identifier == "word_note_save" } }
            #expect(tree.element("word_note_save") == nil)

            _ = try #require(tree.element("word_detail_delete")).node.accessibilityActivate()
            #expect(h.viewModel.pendingDelete?.id == 2)
            h.viewModel.cancelDelete()
        }
    }

    /// Review Focus 5: the selected word gone by another path than the detail's Delete (the stream
    /// sends a list without it): the selection is cleared.
    @Test("regular width: the selected word gone from the stream puts the detail back on Select a word")
    func selectedGoneFromStream() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h, size: Self.tablet, regular: true) { tree in
            await tree.settle { $0.contains { $0.identifier == "word_row_en_run" } }
            h.viewModel.selectedID = 2
            await tree.settle { $0.contains { $0.identifier == "word_detail_translation" } }
            // A precondition: the detail shows the word before it goes.
            let shown = try #require(tree.element("word_detail_translation"))
            #expect(shown.label == "бежать")

            h.repository.seed([Self.three[0], Self.three[2]])
            await tree.settle { $0.contains { $0.identifier == "words_select_prompt" } }

            #expect(h.viewModel.selectedID == nil)
            #expect(h.viewModel.selected == nil)
            #expect(tree.element("words_select_prompt")?.label == "Select a word")
            #expect(tree.element("word_detail_word") == nil)
        }
    }

    /// Review Focus 5 on compact width: the pushed detail pops back to the list.
    @Test("compact width: the selected word gone from the stream pops the detail back to the list")
    func selectedGoneFromStreamCompact() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h) { tree in
            await tree.settle { $0.contains { $0.identifier == "word_row_en_run" } }
            h.viewModel.selectedID = 2
            let pushed = await tree.settle { elements in
                elements.contains { $0.identifier == "word_detail_word" }
                    && !elements.contains { $0.identifier == "word_row_en_walk" }
            }
            try #require(pushed)

            h.repository.seed([Self.three[0], Self.three[2]])
            await tree.settle { elements in
                elements.contains { $0.identifier == "word_row_en_walk" }
                    && !elements.contains { $0.identifier == "word_detail_word" }
            }

            #expect(tree.element("word_row_en_walk") != nil)
            #expect(tree.element("word_detail_word") == nil)
        }
    }

    @Test("the picked language's last word deleted: its pill goes and All is selected again")
    func lastWordOfLanguage() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("words_pill_de") != nil }
            _ = try #require(tree.element("words_pill_de")).node.accessibilityActivate()
            await tree.settle { _ in tree.element("word_row_en_run") == nil }

            try Self.perform("Delete", on: try #require(tree.element("word_row_de_haus")))
            await h.viewModel.confirmDelete()?.value
            await tree.settle { _ in tree.element("words_pill_de") == nil && tree.element("word_row_en_run") != nil }

            #expect(h.viewModel.filter == .all)
            #expect(tree.element("words_pill_de") == nil)
            #expect(tree.element("words_pill_all")?.traits.contains(.selected) == true)
            #expect(tree.element("word_row_en_run") != nil)
        }
    }

    @Test("with 1,000 words the tree settles, the count reads 1000 saved words, and the list is lazy")
    func thousandWords() async throws {
        // Newest first: word 1000 on top, word 1 far below the window.
        let words = (1...1_000).map {
            Self.word(Int64($0), "w\($0)", "en", translation: "t\($0)", savedAt: Self.now - 1_000 + Int64($0))
        }
        let h = Self.harness(words)
        try await Self.withScreen(h) { tree in
            // The condition reads the elements `settle` already walked: over an eager list (1,000 rows
            // in the tree) a second walk per pass would only slow the failing case down.
            let settled = await tree.settle { $0.contains { $0.identifier == "word_row_en_w1000" } }
            #expect(settled)

            #expect(tree.element("words_count")?.label == "1000 saved words")
            #expect(tree.element("word_row_en_w1000") != nil)
            // Laid out lazily: the last row, far below the window, has not been made.
            #expect(tree.element("word_row_en_w1") == nil)
        }
    }

    // MARK: - Colours (drawn)

    /// The empty hint is readable text: drawn in the palette's ink3, never the decorative ink4.
    @Test("the empty hint is drawn in the palette's ink3, not ink4")
    func emptyHintInk3() async throws {
        let h = Self.harness([])
        let paper = ReaderPalette.of(.PAPER)
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("words_empty_hint") != nil }
            let hint = try #require(tree.element("words_empty_hint"))
            let frame = tree.window.convert(hint.node.accessibilityFrame, from: nil)
            let pixels = WordDetailTests.pixels(tree.window, in: frame.insetBy(dx: 1, dy: 1))
            let ground = try #require(pixels.first)
            // The pixel least like the ground is the text's own colour (or nearest it, antialiased).
            let text = try #require(pixels.max {
                WordDetailTests.distance($0, ground) < WordDetailTests.distance($1, ground)
            })
            let ink3 = WordDetailTests.rgb(paper.ink3)
            let ink4 = WordDetailTests.rgb(paper.ink4)
            #expect(WordDetailTests.distance(text, ink3) < WordDetailTests.distance(text, ink4), "\(text)")
            #expect(WordDetailTests.distance(text, ink3) < 60, "\(text)")
        }
    }

    /// The user's answer of 2026-12-19: the selected pill's text on Paper is white, not the bg.
    @Test("on Paper the selected pill's text is drawn white; on Night in the palette's bg")
    func selectedPillText() async throws {
        let h = Self.harness(Self.three)
        try await Self.withScreen(h) { tree in
            await tree.settle { _ in tree.element("words_pill_all") != nil }
            let pill = try #require(tree.element("words_pill_all"))
            let frame = tree.window.convert(pill.node.accessibilityFrame, from: nil)
            #expect(WordDetailTests.whitePixels(WordDetailTests.pixels(tree.window, in: WordDetailTests.insideCapsule(frame))) > 0)
        }
        let night = ReaderPalette.of(.NIGHT)
        try await Self.withScreen(h, theme: .NIGHT) { tree in
            await tree.settle { _ in tree.element("words_pill_all") != nil }
            let pill = try #require(tree.element("words_pill_all"))
            let frame = tree.window.convert(pill.node.accessibilityFrame, from: nil)
            // Inside the capsule only (its round ends and the row around it left out): fill and text.
            let inside = WordDetailTests.insideCapsule(frame)
            let pixels = WordDetailTests.pixels(tree.window, in: inside)
            let accent = WordDetailTests.rgb(night.accent)
            let text = try #require(pixels.max { WordDetailTests.distance($0, accent) < WordDetailTests.distance($1, accent) })
            #expect(WordDetailTests.distance(text, WordDetailTests.rgb(night.bg)) < WordDetailTests.distance(text, WordDetailTests.rgb(.white)), "\(text)")
        }
    }

    /// The notice takes the reader palette, as the reader's does: on Night its capsule is the
    /// palette's bg2, not the system material.
    @Test("on Night the notice's capsule is drawn in the palette's bg2")
    func noticeTakesPalette() async throws {
        let h = Self.harness(Self.three)
        let night = ReaderPalette.of(.NIGHT)
        try await Self.withScreen(h, theme: .NIGHT) { tree in
            h.viewModel.notice.show("Word deleted")
            await tree.settle { _ in tree.element("transient_notice") != nil }
            let notice = try #require(tree.element("transient_notice"))
            let frame = tree.window.convert(notice.node.accessibilityFrame, from: nil)
            // Inside the capsule, in its left padding: the fill, no text.
            let spot = CGRect(x: frame.minX + 6, y: frame.midY - 1, width: 2, height: 2)
            let fill = try #require(WordDetailTests.pixels(tree.window, in: spot).first)
            #expect(WordDetailTests.distance(fill, WordDetailTests.rgb(night.bg2)) < 12, "\(fill)")
        }
    }
}
