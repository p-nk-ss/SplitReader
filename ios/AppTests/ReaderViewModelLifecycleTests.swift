#if DEBUG
import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// The open reader's lifecycle rules on `ReaderViewModel` itself (the reader-module design's rules
/// 1–11): the bars and their reactions to the bubble, the banner and the sheets, the selection's
/// closing, the VoiceOver announcements, the app's activity, the sessions, shown, hidden, close and
/// whileShown. No hosting: an injected `ManualClock`, VoiceOver probe, announcer and `FakeAppActivity`.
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
    /// With `sessions`, its tracker writes there; the app's activity is `activity`.
    private static func reader(
        _ rig: TranslationRig, files: ReaderTestFiles, book: Book? = runBook, clock: ManualClock,
        translationClock: any Clock<Duration> = ContinuousClock(),
        announcements: Announcements = Announcements(), voiceOver: @escaping @MainActor () -> Bool = { false },
        sessions: Sessions? = nil, activity: FakeAppActivity = FakeAppActivity(),
        speech: FakeSpeechSynthesizer? = nil
    ) async throws -> ReaderViewModel {
        let h = try ReaderHarness(
            files: files, results: [.success(book ?? runBook)], preferences: rig.preferences, live: rig.live,
            makeTranslation: { rig.model($0, clock: translationClock, activity: $1) }, makeSpeech: speech.map { speech in { Self.speech(speech) } },
            makeSessions: sessions.map { sessions in { sessions.make($0) } },
            activity: activity, clock: clock, voiceOverRunning: voiceOver,
            announce: { announcements.texts.append($0) })
        if book != nil { await h.viewModel.load() }
        return h.viewModel
    }

    /// The reader's Listen over `synthesizer`.
    private static func speech(_ synthesizer: FakeSpeechSynthesizer) -> ReaderSpeech {
        ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in }))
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
        viewModel.shown()  // a second call: no new 3.5 s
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
            try #require(translation.banner.isPersistent)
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

    /// The bars' hold for System's needs-download card through the model's banner listener (the
    /// card comes from the model's System check, not a `receive`d banner).
    @Test("System's needs-download card holds the shown bars through the banner listener; when it goes the full 3.5 s start again")
    func needsDownloadHoldsBars() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let clock = ManualClock()
            let viewModel = try await Self.reader(rig, files: files, book: nil, clock: clock)
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            clock.advance(3)
            translation.receive(TranslationUpdate(state: .needsDownload(source: .english, target: .german, provider: .system)))
            await eventually { if case .needsDownload = translation.banner { true } else { false } }
            clock.advance(60)
            #expect(viewModel.barsVisible, "the bars hid under the needs-download card")

            translation.receive(TranslationUpdate(state: .translating(0)))
            try #require(translation.banner == .translating(0))
            clock.advance(3.4)
            #expect(viewModel.barsVisible, "the card's end hid the bars before the full delay")
            clock.advance(0.1)
            #expect(!viewModel.barsVisible)
        }
    }

    @Test("while shown, losing the front (Control Centre) stops the wait for System's languages; coming back asks at once")
    func systemWaitFollowsTheActivity() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let activity = FakeAppActivity()
            let waits = TestClock()
            await rig.composition.settings.select(.system)
            let viewModel = try await Self.reader(
                rig, files: files, clock: ManualClock(), translationClock: waits, activity: activity)
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            await eventually { if case .needsDownload = translation.banner { true } else { false } }
            translation.downloadSystemLanguages()
            await translation.systemDownloadFinished(.english, .german)
            await eventually { waits.sleeperCount == 1 }
            let asked = rig.system.statusCalls(.english, .german)

            activity.send(.resignedActive)
            await eventually { waits.sleeperCount == 0 }
            #expect(rig.system.statusCalls(.english, .german) == asked)

            activity.send(.becameActive)
            await eventually { rig.system.statusCalls(.english, .german) == asked + 1 }
            await eventually { waits.sleeperCount == 1 }
            viewModel.hidden()
            await eventually { waits.sleeperCount == 0 }
            #expect(waits.sleeperCount == 0)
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

    // MARK: - Rule 2: one sheet

    /// The ids every `ReaderSheet` case maps to: exhaustive, so a new case does not compile here
    /// until it has one, and `everySheetIsListed` then fails until `allCases` lists it.
    private static func kind(_ sheet: ReaderSheet) -> String {
        switch sheet {
        case .display: "display"
        case .chapters: "chapters"
        case .bookmarks: "bookmarks"
        case .translator: "translator"
        case .languages(let tab): "languages-\(tab.rawValue)"
        }
    }

    @Test("every sheet is listed in ReaderSheet.allCases, once")
    func everySheetIsListed() {
        let kinds = ReaderSheet.allCases.map(Self.kind)
        #expect(kinds.count == Set(kinds).count)
        #expect(Set(kinds) == Set(
            ["display", "chapters", "bookmarks", "translator"]
                + LanguagePickerTab.allCases.map { Self.kind(.languages($0)) }))
    }

    @Test("a sheet opening clears the selection and pauses the bars; every sheet closed starts the full 3.5 s; Bookmarks makes the list report its place", arguments: ReaderSheet.allCases)
    func sheetOpensAndCloses(_ sheet: ReaderSheet) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let clock = ManualClock()
            let viewModel = try await Self.reader(rig, files: files, clock: clock)
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            #expect(viewModel.sheet == nil)
            let list = FakeReaderList(for: viewModel)
            clock.advance(3)
            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            try #require(translation.selection != nil)

            viewModel.open(sheet)
            #expect(viewModel.sheet == sheet)
            #expect(translation.selection == nil, "\(sheet): the selection stayed under the sheet")
            #expect(list.flushes == (sheet == .bookmarks ? 1 : 0))
            clock.advance(60)
            #expect(viewModel.barsVisible, "\(sheet): the bars hid under the sheet")

            viewModel.sheet = nil  // SwiftUI's drag-dismiss writes nil
            clock.advance(3.4)
            #expect(viewModel.barsVisible, "\(sheet): the sheet's closing hid the bars before the full delay")
            clock.advance(0.1)
            #expect(!viewModel.barsVisible)
            #expect(list.flushes == (sheet == .bookmarks ? 1 : 0), "closing reported the place")
        }
    }

    @Test("a sheet replaced by another (or written again) clears no selection made under it and keeps the bars paused", arguments: ReaderSheet.allCases, ReaderSheet.allCases)
    func sheetReplaced(_ first: ReaderSheet, _ second: ReaderSheet) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let clock = ManualClock()
            let viewModel = try await Self.reader(rig, files: files, clock: clock)
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            let list = FakeReaderList(for: viewModel)
            viewModel.open(first)
            let flushes = list.flushes
            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            try #require(translation.selection != nil)

            viewModel.open(second)
            #expect(translation.selection != nil, "\(first) → \(second) cleared the selection again")
            let flushed = second == .bookmarks && first != .bookmarks
            #expect(list.flushes == flushes + (flushed ? 1 : 0), "\(first) → \(second)")
            translation.clearSelection()  // the bubble's own pause goes: only the sheet's is left
            clock.advance(60)
            #expect(viewModel.barsVisible, "\(first) → \(second): the bars hid under the second sheet")
        }
    }

    // MARK: - Rule 3: iOS's download sheet

    @Test("iOS's download sheet opening clears the selection and does not pause the bars; another request or its end clears nothing")
    func systemDownloadClosesSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let clock = ManualClock()
            let viewModel = try await Self.reader(rig, files: files, clock: clock)
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            let list = FakeReaderList(for: viewModel)
            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            try #require(translation.selection != nil)

            translation.systemDownloadRequest = SystemDownloadRequest(source: .english, target: .german)
            #expect(translation.selection == nil, "the selection stayed under iOS's sheet")
            clock.advance(3.4)
            #expect(viewModel.barsVisible)
            clock.advance(0.1)
            #expect(!viewModel.barsVisible, "iOS's sheet paused the bars")
            #expect(list.flushes == 0)

            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            translation.systemDownloadRequest = SystemDownloadRequest(source: .english, target: .french)
            #expect(translation.selection != nil, "a second request while the sheet shows cleared the selection")
            translation.systemDownloadRequest = nil
            #expect(translation.selection != nil, "the sheet's end cleared the selection")
        }
    }

    // MARK: - Rule 4: Word highlight on tap

    @Test("Word highlight is on at entry; turned off it clears the selection; turned on, or off again, it clears nothing")
    func wordHighlightOffClosesSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let viewModel = try await Self.reader(rig, files: files, clock: ManualClock())
            let translation = try #require(viewModel.translation)
            #expect(viewModel.wordHighlight)
            viewModel.shown()
            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            viewModel.wordHighlight = true
            #expect(translation.selection != nil, "turned on (again) cleared the selection")

            viewModel.wordHighlight = false
            #expect(translation.selection == nil)
            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            viewModel.wordHighlight = false
            #expect(translation.selection != nil, "written off again cleared the selection")
            viewModel.wordHighlight = true
            #expect(translation.selection != nil)
        }
    }

    // MARK: - The bubble's actions

    @Test("the bubble's Close clears the selection")
    func closeSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let viewModel = try await Self.reader(rig, files: files, clock: ManualClock())
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            translation.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            try #require(translation.selection != nil)
            viewModel.closeSelection()
            #expect(translation.selection == nil)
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
            // The announcement is made in the same turn as the selection's write.
            await eventually { translation.selection?.translation == .ready(text: "[DEEPL] run", notice: nil) }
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

    // MARK: - Rules 7–9: the app's activity, shown and hidden

    nonisolated private static let t0: Int64 = 1_700_000_000_000

    /// A clock that runs `onRead` on the main actor each time it is read: the tracker reads it once
    /// when a session starts and once when it ends, so `onRead` sees the moment of each.
    final class ProbedClock: @unchecked Sendable {
        let millis = ManualMillis(ReaderViewModelLifecycleTests.t0)
        /// Set and read on the main actor only.
        var onRead: (@MainActor () -> Void)?

        var now: Int64 {
            MainActor.assumeIsolated { onRead?() }
            return millis.now
        }
    }

    /// The reader's sessions: their repository, their probed clock, the tracker factory.
    final class Sessions: Sendable {
        let repository = FakeReadingSessionRepository()
        let clock = ProbedClock()

        @MainActor
        func make(_ uri: String) -> ReaderSessionTracker {
            let clock = clock
            return ReaderSessionTracker(
                uri: uri, repository: repository, now: { clock.now },
                background: RecordingBackgroundWork(log: EventLog()), crashReporter: .none)
        }

        func at(_ seconds: Int64) { clock.millis.now = ReaderViewModelLifecycleTests.t0 + seconds * 1000 }

        /// (startedAt, durationSeconds) of every stored session.
        var spans: [[Int64]] { repository.recorded.map { [$0.startedAt, Int64($0.durationSeconds)] } }
    }

    /// The translation has heard the background (ruling R7): a non-persistent failure arriving now is
    /// not shown. A probe: it writes that failure.
    private static func heardBackground(_ translation: ReaderTranslationModel) -> Bool {
        translation.receive(TranslationUpdate(state: transient))
        return translation.banner == .none
    }

    @Test("rule 7: while shown, will-resign-active only makes the list report its place: the session runs on, the translation does not hear the background")
    func inactiveOnlyFlushes() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let sessions = Sessions()
            let activity = FakeAppActivity()
            let viewModel = try await Self.reader(
                rig, files: files, clock: ManualClock(), sessions: sessions, activity: activity)
            let translation = try #require(viewModel.translation)
            let tracker = try #require(viewModel.sessions)
            viewModel.shown()
            try #require(tracker.startedAt == Self.t0, "precondition: the session runs")
            let list = FakeReaderList(for: viewModel)
            sessions.at(20)

            activity.send(.resignedActive)
            #expect(list.flushes == 1)
            #expect(tracker.startedAt == Self.t0, "inactive ended the session")
            #expect(sessions.repository.calls.isEmpty)
            #expect(!Self.heardBackground(translation), "inactive told the translation the app went to the background")
        }
    }

    @Test("rule 7: while shown, entering the background makes the list report its place, tells the translation, then ends the session, in that order")
    func backgroundFlushesThenBackgroundsThenEnds() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let sessions = Sessions()
            let activity = FakeAppActivity()
            let viewModel = try await Self.reader(
                rig, files: files, clock: ManualClock(), sessions: sessions, activity: activity)
            let translation = try #require(viewModel.translation)
            let tracker = try #require(viewModel.sessions)
            viewModel.shown()
            let list = FakeReaderList(for: viewModel)
            sessions.at(30)
            let log = EventLog()
            sessions.clock.onRead = {
                log.add("end flushes=\(list.flushes) backgrounded=\(Self.heardBackground(translation))")
            }

            activity.send(.enteredBackground)
            sessions.clock.onRead = nil
            #expect(log.all == ["end flushes=1 backgrounded=true"])
            #expect(tracker.startedAt == nil)
            #expect(list.flushes == 1)
            await eventually { !sessions.repository.recorded.isEmpty }
            #expect(sessions.spans == [[Self.t0, 30]])
        }
    }

    @Test("rule 7: while shown, becoming active tells the translation, then starts the next session; nothing is flushed")
    func activeForegroundsThenStarts() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let sessions = Sessions()
            let activity = FakeAppActivity()
            let viewModel = try await Self.reader(
                rig, files: files, clock: ManualClock(), sessions: sessions, activity: activity)
            let translation = try #require(viewModel.translation)
            let tracker = try #require(viewModel.sessions)
            viewModel.shown()
            sessions.at(30)
            activity.send(.resignedActive, .enteredBackground)
            await eventually { !sessions.repository.recorded.isEmpty }
            let list = FakeReaderList(for: viewModel)
            let retries = translation.engineRetries
            sessions.at(100)
            let log = EventLog()
            // Back from the background the translation asks its engine again (R7): that is how it heard.
            sessions.clock.onRead = { log.add("start retries=\(translation.engineRetries - retries)") }

            activity.send(.becameActive)
            sessions.clock.onRead = nil
            #expect(log.all == ["start retries=1"])
            #expect(tracker.startedAt == Self.t0 + 100_000)
            #expect(list.flushes == 0, "becoming active made the list report its place")
            sessions.at(160)
            viewModel.hidden()
            await eventually { sessions.repository.recorded.count == 2 }
            #expect(sessions.spans == [[Self.t0, 30], [Self.t0 + 100_000, 60]])
        }
    }

    @Test("rule 8: a book shown while the app is in the background starts no session until it is active")
    func shownInBackgroundStartsWhenActive() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let sessions = Sessions()
        let activity = FakeAppActivity(phase: .background)
        let h = try ReaderHarness(
            files: files, results: [.success(plainBook())], makeSessions: { sessions.make($0) }, activity: activity)
        await h.viewModel.load()
        let tracker = try #require(h.viewModel.sessions)
        h.viewModel.shown()
        #expect(tracker.startedAt == nil, "a session started in the background")

        sessions.at(5)
        activity.send(.becameActive)
        #expect(tracker.startedAt == Self.t0 + 5_000)
    }

    @Test("rule 7: the app's activity before shown() and after hidden() makes no flush and reaches no translation")
    func activityOutsideShown() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let activity = FakeAppActivity()
            let viewModel = try await Self.reader(rig, files: files, clock: ManualClock(), activity: activity)
            let translation = try #require(viewModel.translation)
            let retries = translation.engineRetries
            let list = FakeReaderList(for: viewModel)

            activity.send(.resignedActive, .enteredBackground, .becameActive)
            #expect(list.flushes == 0, "flushed before the book was shown")
            #expect(translation.engineRetries == retries, "the translation heard the return before the book was shown")
            #expect(!Self.heardBackground(translation), "the translation heard the background before the book was shown")

            viewModel.shown()
            viewModel.hidden()
            try #require(list.flushes == 1, "precondition: hidden() flushed once")
            activity.send(.resignedActive, .enteredBackground, .becameActive)
            #expect(list.flushes == 1, "flushed after the book was hidden")
        }
    }

    @Test("rule 7: will-terminate after hidden() still waits for the session's write, held by the database")
    func terminateAfterHiddenWaitsForTheWrite() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let sessions = Sessions()
        let gate = Gate()
        sessions.repository.recordGate = gate
        let activity = FakeAppActivity()
        let h = try ReaderHarness(
            files: files, results: [.success(plainBook())], makeSessions: { sessions.make($0) }, activity: activity)
        await h.viewModel.load()
        h.viewModel.shown()
        sessions.at(30)
        h.viewModel.hidden()
        await eventually { gate.reached }
        try #require(sessions.repository.recorded.isEmpty, "precondition: the write waits at the gate")

        // Let the write through 300 ms from now, from another thread: will-terminate is waiting by then
        // (its bound is 2 s), and returns only after the row is stored. Without the gate the write is
        // stored before the check even when will-terminate does not reach the sessions (seen green so).
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(300)) { gate.open() }
        activity.send(.terminating)
        #expect(sessions.spans == [[Self.t0, 30]], "will-terminate returned before the write in flight was stored")
    }

    @Test("rule 9: hidden() reports the place, ends the session, then closes the translation and calls onLeft; onLeft again after a later save")
    func hiddenEndsSessionThenLeaves() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let sessions = Sessions()
            let viewModel = try await Self.reader(rig, files: files, clock: ManualClock(), sessions: sessions)
            let translation = try #require(viewModel.translation)
            var left = 0
            viewModel.onLeft = { left += 1 }
            viewModel.shown()
            let list = FakeReaderList(for: viewModel)
            sessions.at(40)
            let log = EventLog()
            sessions.clock.onRead = {
                log.add("end flushes=\(list.flushes) closed=\(translation.isClosed) left=\(viewModel.hasLeft)")
            }

            viewModel.hidden()
            sessions.clock.onRead = nil
            #expect(log.all == ["end flushes=1 closed=false left=false"])
            #expect(translation.isClosed)
            #expect(viewModel.hasLeft)
            #expect(left == 1)
            await eventually { !sessions.repository.recorded.isEmpty }
            #expect(sessions.spans == [[Self.t0, 40]])
            #expect(sessions.repository.recorded.map(\.sourceLang) == ["en"])

            viewModel.onReadingPositionChanged(ReadingPosition(chapter: 0, paragraph: 0, offset: 5))
            #expect(left == 2, "a save after hidden() did not call onLeft again")
        }
    }

    // MARK: - The flush: the place on top before the next statement

    /// Paragraph 2 of chapter 1, reached inside the last 0.3 s: the list has not reported it yet.
    private static let onTop = ReadingPosition(chapter: 1, paragraph: 2, offset: 7)

    enum SessionEnd: CaseIterable { case hidden, background }

    @Test("rules 7 and 9: a session's end counts a scroll the list had not reported yet: the place on top is in, and saved, before the session ends", arguments: SessionEnd.allCases)
    func sessionEndHasThePlaceOnTop(_ end: SessionEnd) async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let sessions = Sessions()
        let activity = FakeAppActivity()
        let h = try ReaderHarness(
            files: files, results: [.success(plainBook())], makeSessions: { sessions.make($0) }, activity: activity)
        let viewModel = h.viewModel
        await viewModel.load()
        let advanced = try #require(h.content?.book).paragraphsAdvanced(from: .START, to: Self.onTop)
        try #require(advanced > 0)
        viewModel.shown()
        let list = FakeReaderList(for: viewModel)
        list.place = Self.onTop
        sessions.at(20)
        let log = EventLog()
        sessions.clock.onRead = { log.add("end at=\(viewModel.position == Self.onTop) saved=\(h.preferences.getReadingPosition(ReaderHarness.uri) == Self.onTop)") }

        switch end {
        case .hidden: viewModel.hidden()
        case .background: activity.send(.enteredBackground)
        }
        sessions.clock.onRead = nil
        #expect(log.all == ["end at=true saved=true"])
        await eventually { !sessions.repository.recorded.isEmpty }
        #expect(sessions.repository.recorded.map(\.paragraphsRead) == [advanced])
        #expect(list.flushes == 1)
    }

    @Test("resigning active while shown saves the place on top within the event")
    func resignActiveSavesThePlaceOnTop() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let activity = FakeAppActivity()
        let h = try ReaderHarness(files: files, results: [.success(plainBook())], activity: activity)
        await h.viewModel.load()
        h.viewModel.shown()
        let list = FakeReaderList(for: h.viewModel)
        list.place = Self.onTop
        activity.send(.resignedActive)
        #expect(h.preferences.getReadingPosition(ReaderHarness.uri) == Self.onTop)
        #expect(list.flushes == 1)
    }

    @Test("opening Bookmarks: the toggle and the top bar's button read the place on top at once")
    func bookmarksReadThePlaceOnTop() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let repository = FakeBookmarkRepository()
        repository.seed([bookmark(1, Self.onTop.chapter, Self.onTop.paragraph, uri: ReaderHarness.uri)])
        let h = try ReaderHarness(
            files: files, results: [.success(plainBook())],
            makeBookmarks: { ReaderBookmarks(uri: $0, repository: repository, crashReporter: .none) })
        let viewModel = h.viewModel
        await viewModel.load()
        viewModel.shown()
        let following = Task { await viewModel.whileShown() }
        defer { following.cancel() }
        await eventually { viewModel.bookmarks?.bookmarks.count == 1 }
        let list = FakeReaderList(for: viewModel)
        list.place = Self.onTop
        try #require(!viewModel.isCurrentBookmarked, "precondition: the place reported so far is not bookmarked")

        viewModel.open(.bookmarks)
        #expect(viewModel.position == Self.onTop)
        #expect(viewModel.isCurrentBookmarked, "the toggle reads an older place")
        #expect(list.flushes == 1)
    }

    /// The list has not heard of the jump yet (SwiftUI's next update hands it over): what it shows is
    /// the place being left, and reporting that would save it over the jump's target.
    @Test("while a jump waits for the list a flush reports nothing: the place stays the jump's target; once the list has taken it, a flush reports again")
    func flushDuringPendingJump() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let activity = FakeAppActivity()
        let h = try ReaderHarness(files: files, results: [.success(plainBook())], activity: activity)
        let viewModel = h.viewModel
        await viewModel.load()
        viewModel.shown()
        let list = FakeReaderList(for: viewModel)
        list.place = Self.onTop
        viewModel.selectChapter(2)
        let target = ReadingPosition(chapter: 2, paragraph: 0, offset: 0)
        try #require(viewModel.pendingJump != nil && viewModel.position == target)

        activity.send(.resignedActive)
        #expect(viewModel.position == target, "the place being left replaced the jump's target")
        #expect(h.preferences.getReadingPosition(ReaderHarness.uri) == .START)

        list.place = target
        viewModel.consumePendingJump()
        activity.send(.resignedActive)
        #expect(h.preferences.getReadingPosition(ReaderHarness.uri) == target)
    }

    @Test("with no list, before it is made or after it has gone, leaving and Bookmarks report nothing")
    func flushWithoutAList() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let activity = FakeAppActivity()
        let h = try ReaderHarness(files: files, results: [.success(plainBook())], activity: activity)
        let viewModel = h.viewModel
        await viewModel.load()
        viewModel.shown()
        activity.send(.resignedActive)
        viewModel.open(.bookmarks)
        #expect(viewModel.position == .START)

        let list = FakeReaderList(for: viewModel)
        list.place = Self.onTop
        viewModel.listFlush.detach(list)
        activity.send(.enteredBackground)
        viewModel.hidden()
        #expect(list.flushes == 0, "a list that has gone was asked for its place")
        #expect(viewModel.position == .START)
    }

    @Test("rule 8: the session reads the view model's own place and language (\"und\" without a translation)")
    func sessionReadsTheViewModel() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let sessions = Sessions()
        let h = try ReaderHarness(
            files: files, results: [.success(plainBook())], makeSessions: { sessions.make($0) })
        await h.viewModel.load()
        let book = try #require(h.content?.book)
        let place = ReadingPosition(chapter: 1, paragraph: 2, offset: 0)
        let advanced = book.paragraphsAdvanced(from: .START, to: place)
        try #require(advanced > 0)
        h.viewModel.shown()
        h.viewModel.onReadingPositionChanged(place)
        sessions.at(20)
        h.viewModel.hidden()
        await eventually { !sessions.repository.recorded.isEmpty }
        #expect(sessions.repository.recorded.map(\.sourceLang) == ["und"])
        #expect(sessions.repository.recorded.map(\.bookTitle) == [book.title])
        #expect(sessions.repository.recorded.map(\.paragraphsRead) == [advanced])
    }

    // MARK: - Rules 10 and 11: close, whileShown

    @Test("rule 10: close() closes the translation, then stops the speech; a second close() is harmless")
    func closeClosesTranslationThenStopsSpeech() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let synthesizer = FakeSpeechSynthesizer()
            let viewModel = try await Self.reader(rig, files: files, clock: ManualClock(), speech: synthesizer)
            let translation = try #require(viewModel.translation)
            var left = 0
            viewModel.onLeft = { left += 1 }
            viewModel.shown()
            let log = EventLog()
            synthesizer.onStop = { log.add("stop closed=\(translation.isClosed)") }

            viewModel.close()
            #expect(log.all == ["stop closed=true"])
            viewModel.close()
            #expect(log.all == ["stop closed=true", "stop closed=true"])
            #expect(translation.isClosed)
            #expect(left == 0, "close() called onLeft")
            guard case .ready = viewModel.state else {
                Issue.record("close() changed the state: \(viewModel.state)")
                return
            }
        }
    }

    @Test("rule 11: close() while the book loads calls no onLeft, and the cancelled load changes nothing")
    func closeWhileLoading() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let gate = Gate()
            let synthesizer = FakeSpeechSynthesizer()
            let h = try ReaderHarness(
                files: files, results: [.success(Self.runBook)], parseGate: gate, preferences: rig.preferences,
                live: rig.live, makeTranslation: { rig.model($0, activity: $1) }, makeSpeech: { Self.speech(synthesizer) })
            var left = 0
            h.viewModel.onLeft = { left += 1 }
            let load = Task { await h.viewModel.load() }
            await eventually { gate.reached }

            h.viewModel.close()  // ReaderScreen.onDisappear, then SwiftUI cancels the `.task`
            load.cancel()
            gate.open()
            await load.value

            #expect(left == 0, "leaving while loading called onLeft")
            #expect(!h.viewModel.hasLeft)
            #expect(synthesizer.calls == [.stop])
            #expect(try #require(h.viewModel.translation).isClosed)
            guard case .loading = h.viewModel.state else {
                Issue.record("the cancelled load changed the state: \(h.viewModel.state)")
                return
            }
        }
    }

    @Test("rule 11: close() from the failure screen calls no onLeft and keeps the failure")
    func closeAfterFailure() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let synthesizer = FakeSpeechSynthesizer()
        let h = try ReaderHarness(
            files: files, results: [.failure(FakeFailure("Broken book"))], makeSpeech: { Self.speech(synthesizer) })
        var left = 0
        h.viewModel.onLeft = { left += 1 }
        await h.viewModel.load()
        try #require(h.failure == "Broken book")

        h.viewModel.close()
        #expect(left == 0, "leaving from the failure called onLeft")
        #expect(!h.viewModel.hasLeft)
        #expect(synthesizer.calls == [.stop])
        #expect(h.failure == "Broken book")
    }

    // MARK: - What a task of the screen keeps

    @Test("a beginning task keeps the reader of its own book that is shown or failed; a load still running (its task was cancelled), an ended reader and another book's are replaced")
    func whatATaskKeeps() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let shown = try ReaderHarness(files: files, results: [.success(plainBook())]).viewModel
        await shown.load()
        #expect(shown.serves(ReaderHarness.uri))
        #expect(!shown.serves("another-book"))
        shown.close()
        #expect(!shown.serves(ReaderHarness.uri), "an ended reader is kept")

        let failed = try ReaderHarness(files: files, results: [.failure(FakeFailure("Broken book"))]).viewModel
        await failed.load()
        #expect(failed.serves(ReaderHarness.uri))

        let gate = Gate()
        let loading = try ReaderHarness(files: files, results: [.success(plainBook())], parseGate: gate).viewModel
        let load = Task { await loading.load() }
        await eventually { gate.reached }
        load.cancel()
        // The parse has not noticed the cancel yet: nothing has ended the reader.
        try #require(!loading.hasEnded)
        #expect(!loading.serves(ReaderHarness.uri), "a reader whose load was cancelled is kept: it ends under the spinner")
        gate.open()
        await load.value
        #expect(loading.hasEnded)
    }

    // MARK: - The reader's tab is left

    @Test("leave() stores the place on top, ends the session, closes the translation and stops the speech within the call; nothing that comes later — SwiftUI's disappearances, the list's reports, a show — writes or runs anything")
    func leaveIsFinal() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let sessions = Sessions()
            let synthesizer = FakeSpeechSynthesizer()
            let activity = FakeAppActivity()
            let viewModel = try await Self.reader(
                rig, files: files, book: plainBook(), clock: ManualClock(), sessions: sessions, activity: activity,
                speech: synthesizer)
            let translation = try #require(viewModel.translation)
            var left = 0
            viewModel.onLeft = { left += 1 }
            viewModel.shown()
            let list = FakeReaderList(for: viewModel)
            list.place = Self.onTop
            sessions.at(40)
            let uri = ReaderHarness.uri

            viewModel.leave()
            #expect(rig.preferences.getReadingPosition(uri) == Self.onTop, "the place on top is not stored when leave() returns")
            #expect(translation.isClosed)
            #expect(synthesizer.calls == [.stop])
            #expect(left == 1)
            await eventually { !sessions.repository.recorded.isEmpty }
            #expect(sessions.spans == [[Self.t0, 40]])

            // The book is read on, or deleted with its reading data, elsewhere: its data is not this reader's.
            rig.preferences.forgetBook(uri)
            sessions.at(100)
            list.place = ReadingPosition(chapter: 2, paragraph: 1, offset: 0)
            viewModel.close()
            viewModel.hidden()
            list.flushPosition()  // the list's own going
            viewModel.bookEndChanged(true)
            viewModel.shown()
            activity.send(.resignedActive, .enteredBackground, .becameActive)
            viewModel.hidden()
            viewModel.leave()

            #expect(rig.preferences.getReadingPosition(uri) == .START, "a place was stored after leave()")
            #expect(rig.preferences.getProgress(uri) == nil)
            #expect(rig.preferences.getExcerpt(uri) == nil)
            #expect(!rig.preferences.isFinished(uri))
            #expect(translation.isClosed && translation.opens == 1, "the translation opened again")
            #expect(synthesizer.calls == [.stop], "a late stop would cut another reader's Listen")
            #expect(left == 1)
            #expect(viewModel.sessions?.startedAt == nil, "a session runs in a reader that was left")
            #expect(sessions.spans == [[Self.t0, 40]])
        }
    }

    @Test("leave() of a reader already closed (Back, the model still alive) leaves the app's one speech alone: another reader's Listen may run; one hidden and not closed yet stops its own")
    func leaveAfterClose() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let synthesizer = FakeSpeechSynthesizer()
            @MainActor func shownReader() async throws -> ReaderViewModel {
                let viewModel = try await Self.reader(
                    rig, files: files, book: plainBook(), clock: ManualClock(), speech: synthesizer)
                viewModel.shown()
                return viewModel
            }
            let closed = try await shownReader()
            closed.hidden()
            closed.close()
            try #require(synthesizer.calls == [.stop])
            closed.leave()
            #expect(synthesizer.calls == [.stop], "a closed reader's leave stopped the speech")
            #expect(closed.translation?.isClosed == true)

            let hidden = try await shownReader()
            hidden.hidden()
            hidden.leave()
            #expect(synthesizer.calls == [.stop, .stop], "a hidden reader keeps speaking after it left")
        }
    }

    @Test("leave() closes the sheet over the reader", arguments: ReaderSheet.allCases)
    func leaveClosesTheSheet(_ sheet: ReaderSheet) async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try ReaderHarness(files: files, book: plainBook())
        await h.viewModel.load()
        h.viewModel.shown()
        h.viewModel.open(sheet)

        h.viewModel.leave()

        #expect(h.viewModel.sheet == nil)
    }

    @Test("leave() while the book loads: the load that still ends opens no translation, a show starts no session, onLeft is not called")
    func leaveWhileLoading() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let gate = Gate()
            let sessions = Sessions()
            let h = try ReaderHarness(
                files: files, results: [.success(Self.runBook)], parseGate: gate, preferences: rig.preferences,
                live: rig.live, makeTranslation: { rig.model($0, activity: $1) }, makeSessions: { sessions.make($0) })
            var left = 0
            h.viewModel.onLeft = { left += 1 }
            let load = Task { await h.viewModel.load() }
            await eventually { gate.reached }

            h.viewModel.leave()
            gate.open()  // its task is not cancelled yet: the load runs to its end
            await load.value
            h.viewModel.shown()
            h.viewModel.hidden()

            let translation = try #require(h.viewModel.translation)
            #expect(translation.isClosed && translation.opens == 0)
            #expect(h.viewModel.sessions?.startedAt == nil)
            #expect(left == 0, "leaving while loading changed nothing the Library shows")
        }
    }

    @Test("leave() before the load began: nothing is loaded")
    func leaveBeforeLoading() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try ReaderHarness(files: files, book: plainBook())

        h.viewModel.leave()
        await h.viewModel.load()

        #expect(h.parser.calls == 0)
        #expect(h.content == nil)
    }

    @Test("leave() from the failure screen calls no onLeft")
    func leaveFromFailure() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let h = try ReaderHarness(files: files, results: [.failure(FakeFailure("Broken book"))])
        var left = 0
        h.viewModel.onLeft = { left += 1 }
        await h.viewModel.load()
        try #require(h.failure == "Broken book")

        h.viewModel.leave()

        #expect(left == 0)
    }

    @Test("whileShown() follows the book's bookmarks until its task is cancelled")
    func whileShownFollowsBookmarks() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let repository = FakeBookmarkRepository()
        repository.seed([bookmark(1, 0, 3)])
        let h = try ReaderHarness(
            files: files, results: [.success(plainBook())],
            makeBookmarks: { ReaderBookmarks(uri: $0, repository: repository, crashReporter: .none) })
        await h.viewModel.load()
        let bookmarks = try #require(h.viewModel.bookmarks)
        try #require(bookmarks.bookmarks.isEmpty, "precondition: nothing followed before whileShown()")

        let shown = Task { await h.viewModel.whileShown() }
        await eventually { bookmarks.bookmarks == [bookmark(1, 0, 3)] }
        #expect(bookmarks.bookmarks == [bookmark(1, 0, 3)])
        repository.seed([bookmark(1, 0, 3), bookmark(2, 1, 4)])
        await eventually { bookmarks.bookmarks.count == 2 }
        #expect(bookmarks.bookmarks == [bookmark(1, 0, 3), bookmark(2, 1, 4)])

        try #require(repository.streamsTerminated == 0, "precondition: the stream runs")
        shown.cancel()
        await shown.value  // returns once cancelled
        #expect(repository.streamsTerminated == 1, "the bookmarks' stream outlived whileShown()")
    }

    @Test("a released view model unregisters from the app's activity")
    func releasedViewModelUnregisters() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let activity = FakeAppActivity()
        do {
            let h = try ReaderHarness(files: files, results: [.success(plainBook())], activity: activity)
            await h.viewModel.load()
            h.viewModel.shown()
            try #require(activity.observerCount == 1, "precondition: the view model observes the activity")
        }
        await eventually { activity.observerCount == 0 }
        #expect(activity.observerCount == 0)
    }

    // MARK: - Shown once

    private static func at(_ paragraph: Int) -> ReadingPosition {
        ReadingPosition(chapter: 0, paragraph: paragraph, offset: 0)
    }

    enum End: CaseIterable { case hidden, close, leave }

    @Test("a reader that has ended — hidden, closed or left — is over: shown or loaded again it starts no session, tells no activity and opens no translation", arguments: End.allCases)
    func endedReaderIsOver(_ end: End) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let sessions = Sessions()
            let activity = FakeAppActivity()
            let h = try ReaderHarness(
                files: files, results: [.success(Self.runBook)], preferences: rig.preferences, live: rig.live,
                makeTranslation: { rig.model($0, activity: $1) }, makeSessions: { sessions.make($0) }, activity: activity)
            let viewModel = h.viewModel
            await viewModel.load()
            viewModel.shown()
            let translation = try #require(viewModel.translation)
            #expect(!viewModel.hasEnded)
            switch end {
            case .hidden: viewModel.hidden()
            case .close:
                viewModel.close()
                viewModel.hidden()
            case .leave: viewModel.leave()
            }
            #expect(viewModel.hasEnded)
            let list = FakeReaderList(for: viewModel)
            sessions.at(100)

            viewModel.shown()
            await viewModel.load()
            activity.send(.resignedActive, .enteredBackground, .becameActive)

            #expect(viewModel.sessions?.startedAt == nil, "a session runs in an ended reader")
            #expect(list.flushes == 0, "an ended reader hears the activity")
            #expect(translation.isClosed && translation.opens == 1, "the translation opened again")
            #expect(h.parser.calls == 1)
        }
    }

    /// Back runs `close` first (seen on both simulators, 2026-12-31), and the list may report its last
    /// place after both.
    @Test("closed before it is hidden: the place on top is still saved, the session ends with the book's language, onLeft runs, and again after the list's last report")
    func closedThenHidden() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let sessions = Sessions()
            let viewModel = try await Self.reader(
                rig, files: files, book: plainBook(), clock: ManualClock(), sessions: sessions)
            var left: [ReadingPosition] = []
            viewModel.onLeft = { left.append(rig.preferences.getReadingPosition(ReaderHarness.uri)) }
            viewModel.shown()
            let list = FakeReaderList(for: viewModel)
            list.place = Self.onTop
            sessions.at(40)

            viewModel.close()
            #expect(left.isEmpty)
            viewModel.hidden()
            #expect(left == [Self.onTop], "the place was not saved before onLeft")
            await eventually { !sessions.repository.recorded.isEmpty }
            #expect(sessions.spans == [[Self.t0, 40]])
            #expect(sessions.repository.recorded.map(\.sourceLang) == ["en"])

            let last = ReadingPosition(chapter: 2, paragraph: 1, offset: 0)
            list.place = last
            list.flushPosition()  // the list's own going
            #expect(left == [Self.onTop, last], "the last report was lost, or the Library did not hear of it")
        }
    }

    @Test("close() during a load whose task runs on: the load ends with the translation closed, never opened")
    func closeDuringAnUncancelledLoad() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let gate = Gate()
            var made: [ReaderTranslationModel] = []
            let h = try ReaderHarness(
                files: files, results: [.success(Self.runBook)], parseGate: gate, preferences: rig.preferences,
                live: rig.live,
                makeTranslation: { uri, activity in
                    let model = rig.model(uri, activity: activity)
                    made.append(model)
                    return model
                })
            let viewModel = h.viewModel
            let first = try #require(viewModel.translation)
            let load = Task { await viewModel.load() }
            await eventually { gate.reached }
            viewModel.close()  // the load's task is not cancelled
            gate.open()
            await load.value

            #expect(made.count == 1)
            #expect(first.isClosed, "the load opened the translation after close()")
            #expect(first.opens == 0)
        }
    }

    @Test("a selection showing when the reader closes goes with it, and the bars' pause too")
    func selectionAtClose() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let clock = ManualClock()
            let viewModel = try await Self.reader(rig, files: files, clock: clock)
            let first = try #require(viewModel.translation)
            viewModel.shown()
            first.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            try #require(viewModel.bubble != nil, "precondition: a bubble shows")
            clock.advance(60)
            try #require(viewModel.barsVisible, "precondition: the bubble pauses the bars")

            viewModel.close()
            viewModel.hidden()
            #expect(viewModel.bubble == nil, "the bubble outlived the closed translation")
            clock.advance(3.5)
            #expect(!viewModel.barsVisible, "the gone bubble still pauses the bars")
        }
    }

    @Test("a persistent failure showing when the reader closes: its hold goes with the close, and nothing is said again")
    func persistentFailureAtClose() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "bad", secondary: nil)
            let files = try ReaderTestFiles()
            defer { files.close() }
            let clock = ManualClock()
            let announcements = Announcements()
            let viewModel = try await Self.reader(rig, files: files, clock: clock, announcements: announcements)
            let first = try #require(viewModel.translation)
            viewModel.shown()
            viewModel.visibleRange(Self.at(0), Self.at(0))
            await eventually { first.banner.isPersistent }
            try #require(first.banner.isPersistent, "precondition: a persistent failure: \(first.banner)")
            guard case .failed(let message, _, _) = first.banner else { return }
            let said = TranslationBannerText.failureValue(message)
            try #require(announcements.texts.filter { $0 == said }.count == 1, "precondition: said once: \(announcements.texts)")
            clock.advance(60)
            try #require(viewModel.barsVisible, "precondition: the failure holds the bars")

            viewModel.close()
            viewModel.hidden()
            clock.advance(3.5)
            #expect(!viewModel.barsVisible, "the closed translation's failure still holds the bars")
            #expect(announcements.texts.filter { $0 == said }.count == 1, "the close said the failure again")
        }
    }

    /// Spec D6 (2026-12-25-ios-app-activity): as the session tracker is told at `shown()` (rule 8),
    /// so is the translation.
    @Test("a book first shown while the app is in the background: its translation hears the background, then the return")
    func shownInBackgroundTellsTheTranslation() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let activity = FakeAppActivity(phase: .background)
            let viewModel = try await Self.reader(rig, files: files, clock: ManualClock(), activity: activity)
            let translation = try #require(viewModel.translation)
            let retries = translation.engineRetries

            viewModel.shown()
            #expect(Self.heardBackground(translation), "the translation of a book shown in the background did not hear it")

            activity.send(.becameActive)
            #expect(translation.engineRetries == retries + 1, "the return was not heard as a return from the background")
        }
    }

    @Test("a book first shown while the app is not active (Control Centre): a silent System is not asked again until it is")
    func shownInactiveAsksNothing() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let files = try ReaderTestFiles()
            defer { files.close() }
            let activity = FakeAppActivity(phase: .inactive)
            let waits = TestClock()
            await rig.composition.settings.select(.system)
            rig.system.silent = true
            let viewModel = try await Self.reader(
                rig, files: files, clock: ManualClock(), translationClock: waits, activity: activity)
            let translation = try #require(viewModel.translation)
            viewModel.shown()
            await eventually { if case .failed = translation.banner { true } else { false } }
            let asked = rig.system.statusCalls(.english, .german)

            // Only a wait held while the app was not active asks at once now; one already running would
            // stand on the clock, which nobody moves.
            activity.send(.becameActive)
            await eventually { rig.system.statusCalls(.english, .german) == asked + 1 }
            #expect(rig.system.statusCalls(.english, .german) == asked + 1, "the wait ran while the app was not active")
        }
    }
}
#endif
