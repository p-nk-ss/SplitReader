#if DEBUG
import Foundation
import MirrolitCore
import Testing
@testable import Mirrolit

/// The open reader's lifecycle rules on `ReaderViewModel` itself (the reader-module design's rules
/// 1, 5, 6 and the bars' part of 8): the bars and their reactions to the bubble and the banner, the
/// VoiceOver announcements. No hosting: an injected `ManualClock`, VoiceOver probe and announcer.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReaderViewModelLifecycleTests {
    /// "run fast now": a long press on "run" selects it.
    private static let runBook = Book(
        title: "T", author: "A", chapters: [Chapter(index: 0, title: "C0", paragraphs: ["run fast now"])], filePath: "book")

    private static let persistent = TranslationState.error(
        message: "Invalid DeepL API key — tap Switch translator to update it", persistent: true, short: "Invalid key")
    private static let transient = TranslationState.error(message: "No network", short: "No network")

    /// What the announcer was asked to say, in order.
    final class Announcements {
        var texts: [String] = []
    }

    private static func preferences() -> FakeReadingPreferences {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(.german)
        return preferences
    }

    /// A view model over `rig`'s translation; `book` loaded through it unless nil (the bars need no
    /// book; a model never opened takes `receive`d states without an engine writing over them).
    private static func reader(
        _ rig: TranslationRig, files: ReaderTestFiles, book: Book? = runBook, clock: ManualClock,
        announcements: Announcements = Announcements(), voiceOver: @escaping @MainActor () -> Bool = { false }
    ) async throws -> ReaderViewModel {
        let h = try ReaderHarness(
            files: files, results: [.success(book ?? runBook)], preferences: rig.preferences, live: rig.live,
            makeTranslation: { rig.model($0) }, clock: clock, voiceOverRunning: voiceOver,
            announce: { announcements.texts.append($0) })
        if book != nil { await h.viewModel.load() }
        return h.viewModel
    }

    // MARK: - The bars' timer

    @Test("the bars hide 3.5 s after the book is shown, not after it loaded; a second shown() does not restart them")
    func barsHideAfterShown() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let clock = ManualClock()
        let h = try ReaderHarness(files: files, results: [.success(plainBook())], clock: clock)
        let viewModel = h.viewModel
        await viewModel.load()
        clock.advance(10)
        #expect(viewModel.barsVisible, "the bars hid while the book was not yet shown")

        viewModel.shown()
        clock.advance(2)
        viewModel.shown()  // shown again (a tab switch under the reader): no new 3.5 s
        clock.advance(1.49)
        #expect(viewModel.barsVisible)
        clock.advance(0.01)
        #expect(!viewModel.barsVisible)
    }

    @Test("while VoiceOver runs the shown bars never hide by themselves")
    func voiceOverKeepsBars() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let clock = ManualClock()
        let h = try ReaderHarness(files: files, results: [.success(plainBook())], clock: clock, voiceOverRunning: { true })
        await h.viewModel.load()
        h.viewModel.shown()
        clock.advance(60)
        #expect(h.viewModel.barsVisible)
    }

    @Test("showBars shows the hidden bars with the full delay; when they show it does nothing")
    func showBars() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let clock = ManualClock()
        let h = try ReaderHarness(files: files, results: [.success(plainBook())], clock: clock)
        let viewModel = h.viewModel
        await viewModel.load()
        viewModel.shown()
        clock.advance(3.5)
        #expect(!viewModel.barsVisible)

        viewModel.showBars()
        #expect(viewModel.barsVisible)
        clock.advance(2)
        viewModel.showBars()  // already shown: neither hidden nor restarted
        #expect(viewModel.barsVisible)
        clock.advance(1.5)
        #expect(!viewModel.barsVisible)
    }

    // MARK: - Rule 1: a tap

    @Test("a tap with a selection shown closes it and leaves the bars as they were; a tap without one toggles them")
    func tapClosesSelectionOrToggles() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let viewModel = try await Self.reader(rig, files: files, clock: ManualClock())
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            for shown in [true, false] {
                if viewModel.barsVisible != shown { viewModel.tapped() }
                try #require(viewModel.barsVisible == shown)
                translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
                try #require(translation.selection != nil)

                viewModel.tapped()
                #expect(translation.selection == nil)
                #expect(viewModel.barsVisible == shown, "the tap that closed the selection left the bars alone")
            }

            viewModel.tapped()
            #expect(viewModel.barsVisible)
            viewModel.tapped()
            #expect(!viewModel.barsVisible)
        }
    }

    @Test("a reader with no translation model: a tap toggles the bars")
    func tapWithoutTranslation() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try ReaderHarness(files: files, results: [.success(plainBook())], clock: ManualClock())
        await h.viewModel.load()
        h.viewModel.shown()
        h.viewModel.tapped()
        #expect(!h.viewModel.barsVisible)
        h.viewModel.tapped()
        #expect(h.viewModel.barsVisible)
    }

    // MARK: - Rule 5: the bubble and the banner

    @Test("while a selection shows the bars never hide by themselves; when it goes the full 3.5 s start again")
    func selectionPausesBars() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let clock = ManualClock()
            let viewModel = try await Self.reader(rig, files: files, clock: clock)
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            clock.advance(3)
            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            try #require(viewModel.bubble != nil)
            clock.advance(60)
            #expect(viewModel.barsVisible, "the bars hid under the bubble")

            translation.clearSelection()
            clock.advance(3.4)
            #expect(viewModel.barsVisible)
            clock.advance(0.1)
            #expect(!viewModel.barsVisible)
        }
    }

    @Test("a persistent failure holds the shown bars; when it goes the full 3.5 s start again")
    func persistentFailureHoldsBars() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let clock = ManualClock()
            let viewModel = try await Self.reader(rig, files: files, book: nil, clock: clock)
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            clock.advance(3)
            translation.receive(TranslationUpdate(state: Self.persistent))
            try #require(ReaderBars.holdsBars(translation.banner))
            clock.advance(60)
            #expect(viewModel.barsVisible, "the bars hid under a persistent failure")

            translation.receive(TranslationUpdate(state: .translating(0)))
            try #require(translation.banner == .translating(0))
            clock.advance(3.4)
            #expect(viewModel.barsVisible, "the failure's end hid the bars before the full delay")
            clock.advance(0.1)
            #expect(!viewModel.barsVisible)
        }
    }

    @Test("a failure already present when the book is shown holds the bars at once; so does a selection")
    func initialStateCountsAtShown() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let clock = ManualClock()
            let failing = try await Self.reader(rig, files: files, book: nil, clock: clock)
            try #require(failing.translation).receive(TranslationUpdate(state: Self.persistent))
            failing.shown()
            clock.advance(60)
            #expect(failing.barsVisible, "a failure present at shown() did not hold the bars")

            let selecting = try await Self.reader(rig, files: files, clock: clock)
            try #require(selecting.translation).selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            try #require(selecting.bubble != nil)
            selecting.shown()
            clock.advance(60)
            #expect(selecting.barsVisible, "a selection present at shown() did not pause the bars")
        }
    }

    // MARK: - Rule 6: VoiceOver's announcements

    @Test("the bubble is announced when it appears and again when its answer arrives, once each, in order")
    func bubbleAnnouncements() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let files = try ReaderTestFiles()
            defer { files.close() }
            let announcements = Announcements()
            let viewModel = try await Self.reader(rig, files: files, clock: ManualClock(), announcements: announcements)
            let translation = try #require(viewModel.translation)
            viewModel.shown()

            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            await eventually { translation.selection?.translation == .ready(text: "[DEEPL] run", notice: nil) }
            await settle(.milliseconds(100))
            #expect(announcements.texts == ["WORD: run. Translating…", "[DEEPL] run"])

            translation.clearSelection()
            #expect(announcements.texts.count == 2, "the bubble going was announced: \(announcements.texts)")
        }
    }

    @Test("a new failure banner is announced once, in order; nothing before the book is shown")
    func bannerAnnouncements() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let announcements = Announcements()
            let viewModel = try await Self.reader(
                rig, files: files, book: nil, clock: ManualClock(), announcements: announcements)
            let translation = try #require(viewModel.translation)
            translation.receive(TranslationUpdate(state: .error(message: "Before", short: "Before")))
            try #require(translation.banner == .failed(message: "Before", short: "Before", persistent: false))
            #expect(announcements.texts.isEmpty, "announced before the book was shown")

            viewModel.shown()
            #expect(announcements.texts.isEmpty, "shown() announced the banner already there")
            translation.receive(TranslationUpdate(state: Self.persistent))
            // Retry, then the same answer: the same banner is written again (not a new one).
            translation.retry()
            translation.receive(TranslationUpdate(state: Self.persistent))
            translation.receive(TranslationUpdate(state: Self.transient))
            translation.receive(TranslationUpdate(state: .translating(0)))
            try #require(translation.banner == .translating(0))
            #expect(announcements.texts == [
                "Translation failed. Invalid DeepL API key — tap Switch translator to update it",
                "Translation failed. No network",
            ])
        }
    }
}
#endif
