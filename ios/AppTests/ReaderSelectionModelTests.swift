#if DEBUG
import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// The reader's model owns the word selection (Plan 2D Task 6): the selection cases of Kotlin's
/// `ReaderViewModelTest`, the clearing events, the lookup's language and its downloads, over the
/// app's real composition (temp packs, echo library, the debug transport; no network, no Keychain).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReaderSelectionModelTests {
    private static func preferences(_ target: Language = .german) -> FakeReadingPreferences {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(target)
        return preferences
    }

    private static func at(_ chapter: Int, _ paragraph: Int) -> ReadingPosition {
        ReadingPosition(chapter: chapter, paragraph: paragraph)
    }

    /// Kotlin's `runBook`: "run fast now", so a handle drag can widen "run" to a sentence; two more
    /// paragraphs for the notes.
    private static let runBook = Book(
        title: "T", author: "A",
        chapters: [Chapter(index: 0, title: "C0", paragraphs: ["run fast now", "walk slowly home", "sit down here"])],
        filePath: "book")

    /// Paragraph i of chapter 0 is "alpha c0p<i>": a lookup of "alpha" is no paragraph's text.
    private static func alphaBook(_ count: Int) -> Book {
        Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "C0", paragraphs: (0..<count).map { "alpha c0p\($0)" })],
            filePath: "book")
    }

    private static let tail = " — long enough to be told apart from a short reply or a name, by some margin."
    /// An English book with a German paragraph (1); "Ein" starts at UTF-16 offset 5 of it.
    private static let germanBook = Book(
        title: "T", author: "A",
        chapters: [Chapter(index: 0, title: "C", paragraphs: ["An English paragraph" + tail, "ger_ Ein Brief" + tail])],
        filePath: "book")

    /// Offline HQ's pack for the pair, installed before the test looks anything up.
    private static func install(_ rig: TranslationRig, _ source: Language = .english, _ target: Language = .german) async throws {
        for try await _ in rig.composition.download(source, target, provider: .bergamot) {}
    }

    /// The model with `runBook` open, "run" selected and translated by DeepL (key "k").
    private static func deeplSelection(_ rig: TranslationRig) async -> ReaderTranslationModel {
        await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
        let model = await rig.opened(runBook)
        model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
        await eventually { model.selection?.translation == .ready(text: "[DEEPL] run", notice: nil) }
        return model
    }

    // MARK: - Kotlin ReaderViewModelTest

    @Test("a word whose provider has no key fails in the popup with the short error")
    func noKeyFailsWithTheShortError() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.select(.deepl)
            let model = await rig.opened(Self.runBook)

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)

            await eventually { model.selection?.translation == .failed("DeepL API key isn't set") }
            #expect(model.selection.map { [$0.word, "\($0.start)", "\($0.end)"] } == ["run", "0", "3"])
        }
    }

    @Test("dragging and releasing sends one request")
    func dragAndReleaseSendsOneRequest() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            try await Self.install(rig)
            let model = await rig.opened(Self.runBook)
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually { model.selection?.translation == .ready(text: "[en-de]run", notice: nil) }
            await eventually { model.snapshot.text(0, 0) == "[en-de]run fast now" }
            await settle(.milliseconds(100))
            // The engine translated the paragraph: emptied, the release's request reaches the library.
            await rig.composition.cache.clearAll()
            let before = rig.bridge.texts.count

            model.dragSelection(start: 0, end: 8)
            model.dragSelection(start: 0, end: 12)
            #expect(model.selection?.translation == .pending)
            // No signal: a request made by a drag step runs in the translator's request task (internal to
            // Core) and is cancelled by the release in the same turn before it runs; only time lets it reach
            // the library first (seam: the translator's request task, or a count of requests launched).
            await settle(.milliseconds(100))
            #expect(Array(rig.bridge.texts.dropFirst(before)) == [], "requests while dragging")
            #expect(model.selection?.type == .sentence)

            model.selectionDragEnded()
            await eventually { model.selection?.translation == .ready(text: "[en-de]run fast now", notice: nil) }
            #expect(Array(rig.bridge.texts.dropFirst(before)) == ["run fast now"], "requests after the release")
        }
    }

    /// Kotlin's Save half is dropped (no Save in 2D): the selection itself must go.
    @Test("a target change drops the selection so Save can't store the old-language text")
    func targetChangeDropsTheSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            try await Self.install(rig)
            let model = await rig.opened(Self.runBook)
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually { model.selection?.translation == .ready(text: "[en-de]run", notice: nil) }

            model.setTargetLanguage(.french)

            #expect(model.selection == nil, "the selection survived the target change")
        }
    }

    @Test("a provider change drops the selection")
    func providerChangeDropsTheSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.azure, key: "k", secondary: nil)
            let model = await Self.deeplSelection(rig)

            await model.selectProvider(.azure)

            await eventually { model.selection == nil }
        }
    }

    /// A new key for the current provider changes no provider, so only `configureProvider` can drop it.
    @Test("saving a key for the current provider drops the selection")
    func savingAKeyDropsTheSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.deeplSelection(rig)
            #expect(model.provider == .deepl, "precondition")

            await model.configureProvider(.deepl, key: "k2", secondary: nil)

            #expect(model.selection == nil, "the selection survived the key change")
        }
    }

    // MARK: - Clearing events

    enum Event: String, CaseIterable, CustomTestStringConvertible {
        case target, source, provider, keySaved, keyCleared, close, translationHidden
        var testDescription: String { rawValue }
    }

    @Test("each clearing event drops the selection", arguments: Event.allCases)
    func clearingEvents(_ event: Event) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.deeplSelection(rig)
            // A drag's release in flight.
            let gate = AsyncGate()
            rig.transport.hold("api.deepl.com", at: gate)
            model.dragSelection(start: 0, end: 8)
            model.selectionDragEnded()
            #expect(model.selection?.translation == .translating(downloadProgress: nil), "precondition")

            switch event {
            case .target: model.setTargetLanguage(.french)
            case .source: model.setSourceLanguage(.french)
            case .provider: await model.selectProvider(.bergamot)
            case .keySaved: await model.configureProvider(.deepl, key: "k2", secondary: nil)
            case .keyCleared: await model.clearProvider(.deepl)
            case .close: model.close()
            case .translationHidden: rig.live.update { var a = $0; a.showTranslation = false; return a }
            }
            await eventually { model.selection == nil }
            gate.open()
        }
    }

    /// Clearing Offline HQ's entry while it is current changes no provider: only `clearProvider`
    /// itself can drop the selection.
    @Test("clearing the current Offline HQ's entry drops the selection")
    func clearingOfflineHQDropsTheSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            try await Self.install(rig)
            let model = await rig.opened(Self.runBook)
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually { model.selection?.translation == .ready(text: "[en-de]run", notice: nil) }

            await model.clearProvider(.bergamot)

            #expect(model.selection == nil, "the selection survived the cleared entry")
        }
    }

    /// Ruling T6-a: no asynchronous check before a lookup, so nothing flickers.
    @Test("with Offline HQ the selection appears in the same turn as the press, and a re-press never publishes nil")
    func selectionInTheSameTurn() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            try await Self.install(rig)
            let model = await rig.opened(Self.runBook)

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            #expect(model.selection?.word == "run", "not in the press's turn")
            await eventually { model.selection?.translation == .ready(text: "[en-de]run", notice: nil) }
            var seen: [WordSelection?] = []
            let mirror = model.selectionTranslator.onChange
            model.selectionTranslator.onChange = { seen.append($0); mirror?($0) }

            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)

            #expect(model.selection?.word == "walk", "not in the re-press's turn")
            await eventually { model.selection?.translation == .ready(text: "[en-de]walk", notice: nil) }
            #expect(!seen.contains { $0 == nil }, "the re-press published nil in between")
        }
    }

    /// The list sends no drag end for a drag a book change cut short, and pushes the owner's selection
    /// back on every update: the model drops it itself.
    @Test("a new book drops the selection, a handle drag cut short included; the late release asks nothing")
    func newBookDropsTheSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.deeplSelection(rig)
            model.dragSelection(start: 0, end: 8)
            #expect(model.selection?.translation == .pending, "precondition")

            await model.bookLoaded(Self.alphaBook(3), at: .START)

            #expect(model.selection == nil)
            model.dragSelection(start: 0, end: 5)
            model.selectionDragEnded()
            // Decided in the calls: a release asks only for a selection it finds, and a request goes through `SelectionTranslator.launch`, and its callers set the selection's state in the same call.
            #expect(model.selection == nil)
            // Read before any task could have sent anything: this rests on the check above.
            let asked = rig.transport.deeplRequests.map(\.text)
            #expect(!asked.contains("run fast") && !asked.contains("alpha"), "the old book's drag was translated: \(asked)")
        }
    }

    /// The model once its engine has translated the whole (short) book and gone quiet: the notes are
    /// then the ones the test publishes.
    private static func quietDeeplModel(_ rig: TranslationRig) async -> ReaderTranslationModel {
        await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
        let model = await rig.opened(runBook)
        model.visibleRange(at(0, 0), at(0, 2))
        await eventually { (0...2).allSatisfy { !model.snapshot.text(0, $0).isEmpty } }
        await settle(.milliseconds(100))
        return model
    }

    private static func notes(_ notes: [Int: ParagraphNote]) -> TranslationUpdate {
        TranslationUpdate(notes: [0: notes])
    }

    @Test("a note for another paragraph keeps the selection")
    func otherParagraphNoteKeeps() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.quietDeeplModel(rig)
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)
            await eventually { model.selection?.translation == .ready(text: "[DEEPL] walk", notice: nil) }
            let selected = model.selection

            model.receive(Self.notes([0: .translatedFrom(.french), 2: .needsModel(.german, .bergamot)]))

            #expect(model.snapshot.note(0, 0) == .translatedFrom(.french), "precondition")
            #expect(model.selection == selected)
        }
    }

    @Test("a note on the selected paragraph that looks up the same way keeps the selection")
    func sameLookupNoteKeeps() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.quietDeeplModel(rig)
            model.receive(Self.notes([1: .needsModel(.german, .bergamot)]))
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)
            await eventually { model.selection?.translation == .unavailable("German paragraph — tap Download and translate beside it") }
            let selected = model.selection

            model.receive(Self.notes([1: .needsModel(.german, .system)]))

            #expect(model.snapshot.note(0, 1) == .needsModel(.german, .system), "precondition")
            #expect(model.selection == selected)
        }
    }

    @Test("a note on the selected paragraph that changes its lookup language or reason drops the selection",
          arguments: [false, true])
    func staleNoteDrops(_ fromNeedsModel: Bool) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.quietDeeplModel(rig)
            if fromNeedsModel { model.receive(Self.notes([1: .needsModel(.german, .bergamot)])) }
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)
            await eventually {
                if case .ready = model.selection?.translation { return true }
                if case .failed = model.selection?.translation { return true }
                if case .unavailable = model.selection?.translation { return true }
                return false
            }

            // No note (the book's English) → German; "German paragraph — …" → German.
            model.receive(Self.notes([1: .translatedFrom(.german)]))

            #expect(model.selection == nil)
        }
    }

    // MARK: - The lookup

    @Test("a lookup under a fallen-back System shows the fallback note")
    func fallbackNoteOnTheLookup() async throws {
        try await withTranslationRig(preferences: Self.preferences(.french)) { rig in
            await rig.composition.settings.select(.system)
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 0) == "[en-fr]run fast now" }
            #expect(model.answering == .bergamot, "precondition")

            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)

            let note = FallbackNote(requested: .system, servedBy: .bergamot, reason: .unsupportedPair)
            await eventually { model.selection?.translation == .ready(text: "[en-fr]walk", notice: note) }
        }
    }

    @Test("a lookup in a paragraph whose model is missing fails with its reason and makes no call")
    func needsModelParagraphFails() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: Self.preferences(.french)) { rig in
            let model = await rig.opened(Self.germanBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 1))
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .bergamot) }
            await settle(.milliseconds(100))
            let log = rig.log.all.count, texts = rig.bridge.texts.count

            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 6)

            await eventually { model.selection?.translation == .unavailable("German paragraph — tap Download and translate beside it") }
            #expect(model.selection?.word == "Ein")
            // The press's own answer: `.unavailable` is given in the press's call, with no request (no
            // source to look up from), so nothing can reach a translator or prepare a pack after it.
            #expect(Array(rig.bridge.texts.dropFirst(texts)) == [], "the lookup reached a translator")
            #expect(Array(rig.log.all.dropFirst(log)) == [], "the lookup prepared a pack")
        }
    }

    @Test("a lookup after close does nothing")
    func lookupAfterClose() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let model = await rig.opened(Self.runBook)
            model.close()

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            // Decided in the call: every request goes through `SelectionTranslator.launch`, and its callers set the selection's state in the same call (a selection); none, so nothing was asked.

            #expect(model.selection == nil)
            // Read before any task could have sent anything: this rests on the check above.
            #expect(!rig.transport.deeplRequests.contains { $0.text == "run" }, "looked up after close")
        }
    }

    @Test("a word in an unknown place, or no word, selects nothing")
    func noWordNoSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let model = await rig.opened(Book(
                title: "T", author: "A", chapters: [Chapter(index: 0, title: "C0", paragraphs: ["run", " — "])],
                filePath: "book"))

            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 1)
            model.selectWord(chapter: 0, paragraph: 2, utf16Offset: 0)
            model.selectWord(chapter: 1, paragraph: 0, utf16Offset: 0)
            // Decided in the calls: a press selects in its own turn or not at all.

            #expect(model.selection == nil)
        }
    }

    /// Review focus 5: a lookup asks the engine for nothing (no re-plan, no retry, no reset).
    @Test("the engine's own work is not disturbed by a lookup")
    func engineUndisturbed() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(Self.alphaBook(20))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.snapshot.text(0, 12) == "[en-de]alpha c0p12" }  // the look-ahead too
            await settle(.milliseconds(100))
            // Emptied: a re-plan would now reach the library.
            await rig.composition.cache.clearAll()
            let translations = model.snapshot.translations
            let texts = rig.bridge.texts.count, retries = model.engineRetries, position = model.position
            var published: [TranslationSnapshot] = []
            model.didPublish = { published.append($0) }

            model.selectWord(chapter: 0, paragraph: 2, utf16Offset: 0)

            await eventually { model.selection?.translation == .ready(text: "[en-de]alpha", notice: nil) }
            #expect(model.engineRetries == retries)
            #expect(model.position == position, "the lookup moved the reading position")
            // Marker on the model's one engine call queue, behind anything the press sent: paragraph 19
            // (past the look-ahead; the cache is empty). Calls reach the engine in order and a viewport
            // cancels no segment, so a reset the press caused is handled, and the segment it launched
            // finished, before 19 is translated; the reset also hides the translations (`published`).
            model.visibleRange(Self.at(0, 19), Self.at(0, 19))
            await eventually { model.snapshot.text(0, 19) == "[en-de]alpha c0p19" }
            // Everything but the marker's own requests (19 and its look-behind 15…18).
            let marker = Set((15...19).map { "alpha c0p\($0)" })
            #expect(Array(rig.bridge.texts.dropFirst(texts)).filter { !marker.contains($0) } == ["alpha"],
                    "the engine asked again")
            let before = (0...12).map { translations[0]?[$0] ?? "" }
            #expect(published.allSatisfy { s in (0...12).map { s.text(0, $0) } == before }, "the lookup changed the shown text")
        }
    }

    // MARK: - Nothing is downloaded by a lookup

    /// The decision of Task 6: the book's pack is neither installed nor being downloaded by the
    /// reader (its download failed): the lookup says so and starts nothing.
    @Test("a lookup whose pack is neither installed nor downloading fails and downloads nothing")
    func missingPackNotDownloaded() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.fetcher.offline = true
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { if case .failed = model.banner { true } else { false } }
            rig.fetcher.offline = false
            await settle(.milliseconds(100))
            let log = rig.log.all.count

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)

            await eventually {
                model.selection?.translation == .failed("Offline HQ's English → German language pack isn't downloaded yet — download it from the banner above")
            }
            // The lookup's own answer ends its request: a pack it prepared would have been begun (and
            // logged) in that request before the answer; the reader's engine is stopped by its failure.
            #expect(Array(rig.log.all.dropFirst(log)) == [], "the lookup started a download")
            #expect(!rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
        }
    }

    @Test("a lookup while the reader downloads the book's pack waits for it and is answered")
    func lookupJoinsTheReadersDownload() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let gate = AsyncGate()
            rig.fetcher.hold = gate
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { rig.log.all.contains("chunk model.ende.intgemm.alphas.bin.gz") }
            var seen: [SelectionTranslation?] = []
            let mirror = model.selectionTranslator.onChange
            model.selectionTranslator.onChange = { seen.append($0?.translation); mirror?($0) }

            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)

            await eventually {
                if case .translating = model.selection?.translation { true } else { false }
            }
            gate.open()
            await eventually { model.selection?.translation == .ready(text: "[en-de]walk", notice: nil) }
            #expect(seen.contains { if case .translating(let p?)? = $0 { p > 0 } else { false } },
                    "the reader's progress was not shown: \(seen)")
        }
    }

    /// Ruling T6-c: a lookup that joined the reader's download never fetches; when the reader's
    /// attempt fails, only the reader's Retry downloads.
    @Test("a lookup joined to the reader's download that fails says the pack is missing; only the reader fetched, and its Retry serves a new press")
    func joinedDownloadFails() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let gate = AsyncGate()
            rig.fetcher.holdBefore = gate
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { rig.log.all.contains { $0.hasPrefix("fetch ") } }
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually { if case .translating = model.selection?.translation { true } else { false } }

            rig.fetcher.offline = true
            gate.open()

            await eventually {
                model.selection?.translation == .failed("Offline HQ's English → German language pack isn't downloaded yet — download it from the banner above")
            }
            await eventually { if case .failed = model.banner { true } else { false } }
            // Both answers are in: the lookup's last ask (after following the reader's download) fetched
            // nothing before its failure, and the reader's engine is stopped by its own.
            #expect(rig.log.all.filter { $0.hasPrefix("fetch ") }.count == 1,
                    "the lookup fetched after the reader's attempt: \(rig.log.all)")

            rig.fetcher.holdBefore = nil
            rig.fetcher.offline = false
            model.retry()
            await eventually { model.snapshot.text(0, 0) == "[en-de]run fast now" }
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)
            await eventually { model.selection?.translation == .ready(text: "[en-de]walk", notice: nil) }
        }
    }

    /// The progress a joined lookup follows must end, or the lookup would wait for ever: when the
    /// reader's download fails and when the reader closes. (A clear cancels the follower's task,
    /// which ends any `AsyncStream` iteration by itself; Core pins that the translator lets go.)
    /// Never awaited without a bound: a follower that does not end is a recorded issue, not a hung
    /// run.
    @Test("the reader's download progress a lookup follows ends on a failure and on close")
    func readerProgressEnds() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let gate = AsyncGate()
            rig.fetcher.holdBefore = gate
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { if case .preparing = model.banner { true } else { false } }
            @MainActor final class Ended { var value = false }
            @MainActor func follow() -> (Task<Void, Never>, Ended)? {
                guard let stream = model.selectionTranslator.readerDownload?(.english, .german) else { return nil }
                let ended = Ended()
                return (Task { for await _ in stream {}; ended.value = true }, ended)
            }

            let failed = try #require(follow(), "precondition: the reader is downloading")
            await settle(.milliseconds(100))
            rig.fetcher.offline = true
            gate.open()
            await eventually { if case .failed = model.banner { true } else { false } }
            await eventually { failed.1.value }

            let again = AsyncGate()
            rig.fetcher.holdBefore = again
            rig.fetcher.offline = false
            model.retry()
            await eventually { if case .preparing = model.banner { true } else { false } }
            let closed = try #require(follow())
            await settle(.milliseconds(100))
            model.close()
            await eventually { closed.1.value }
            again.open()
        }
    }

    @Test("a release after the reader's download failed starts no download and says the pack is missing")
    func releaseAfterTheReadersDownloadFailed() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let gate = AsyncGate()
            rig.fetcher.holdBefore = gate
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { rig.log.all.contains { $0.hasPrefix("fetch ") } }
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually { if case .translating = model.selection?.translation { true } else { false } }
            rig.fetcher.offline = true
            gate.open()
            await eventually { if case .failed = model.banner { true } else { false } }
            await eventually { if case .failed = model.selection?.translation { true } else { false } }
            rig.fetcher.holdBefore = nil
            rig.fetcher.offline = false
            await settle(.milliseconds(100))
            let log = rig.log.all.count

            model.dragSelection(start: 0, end: 8)
            model.selectionDragEnded()

            await eventually {
                model.selection?.translation == .failed("Offline HQ's English → German language pack isn't downloaded yet — download it from the banner above")
            }
            // The release's own answer ends its request: a pack it prepared would have been begun before.
            #expect(Array(rig.log.all.dropFirst(log)) == [], "the release started a download")
            #expect(!rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
        }
    }

    @Test("a lookup refused for its missing pack translates on a release once the pack is here")
    func releaseAfterThePackArrived() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.fetcher.offline = true
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { if case .failed = model.banner { true } else { false } }
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually {
                model.selection?.translation == .failed("Offline HQ's English → German language pack isn't downloaded yet — download it from the banner above")
            }
            rig.fetcher.offline = false
            try await Self.install(rig)

            model.dragSelection(start: 0, end: 8)
            model.selectionDragEnded()

            await eventually { model.selection?.translation == .ready(text: "[en-de]run fast", notice: nil) }
        }
    }

    /// The engine does not run an online provider while the translation is hidden: the fallback is
    /// unknown to the model, and only the use case, after `resolve()`, sees Offline HQ answer.
    @Test("translation hidden, an online provider without the pair: a press downloads nothing and names Offline HQ's pair")
    func hiddenOnlineProviderWithoutThePair() async throws {
        try await withTranslationRig(preferences: Self.preferences(.hindi)) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            rig.live.update { var a = $0; a.showTranslation = false; return a }
            let model = await rig.opened(Self.runBook)
            // No signal: the engine runs no online provider while the translation is hidden, so nothing
            // could report a fallback; a late one would make this precondition pass early (seam: a count
            // of the calls the engine has handled).
            await settle(.milliseconds(100))
            #expect(model.answering == .deepl, "precondition: no fallback reported")
            let log = rig.log.all.count

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)

            await eventually {
                model.selection?.translation == .failed("Offline HQ's English → Hindi language pack isn't downloaded yet")
            }
            // The lookup's own answer ends its request: a pack it prepared would have been begun before.
            #expect(Array(rig.log.all.dropFirst(log)) == [], "the lookup started a download")
        }
    }

    // MARK: - Chinese and Japanese: a press selects one word (batch 2, A5)

    /// A scripted tokenizer: every call recorded; answers `range`.
    final class FakeTokenizer: WordTokenizer, @unchecked Sendable {
        private let lock = NSLock()
        private var _languages: [String] = []
        let range: Range<Int>?

        init(_ range: Range<Int>?) { self.range = range }

        var languages: [String] { lock.withLock { _languages } }

        func word(in text: String, at utf16Offset: Int, language: String) -> Range<Int>? {
            lock.withLock { _languages.append(language) }
            return range
        }
    }

    private static let chineseBook = Book(
        title: "T", author: "A",
        chapters: [Chapter(index: 0, title: "C0", paragraphs: ["我今天去北京大学看朋友。", "run fast now"])],
        filePath: "book")

    @Test("in a book read as Chinese a press selects the tokenizer's word, asked in Chinese; the selection is a WORD")
    func chineseBookPress() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(Self.chineseBook)
            model.setSourceLanguage(.chinese)
            let tokenizer = FakeTokenizer(9..<11)
            model.wordTokenizer = tokenizer

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 10)

            #expect(model.selection.map { [$0.word, "\($0.start)", "\($0.end)"] } == ["朋友", "9", "11"])
            #expect(model.selection?.type == .word)
            #expect(tokenizer.languages == ["zh"])
        }
    }

    @Test("a press the tokenizer finds no word for selects nothing; an English book's press never asks it")
    func tokenizerMissAndLatin() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(Self.chineseBook)
            let english = FakeTokenizer(0..<1)
            model.wordTokenizer = english
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 1)
            #expect(model.selection?.word == "run")
            #expect(english.languages.isEmpty, "a Latin paragraph went through the tokenizer: \(english.languages)")

            model.setSourceLanguage(.chinese)
            let miss = FakeTokenizer(nil)
            model.wordTokenizer = miss
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 11)
            #expect(model.selection == nil)
            #expect(miss.languages == ["zh"])
        }
    }

    @Test("a paragraph noted as Japanese in an English book is segmented as Japanese")
    func japaneseParagraphNote() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let model = await rig.opened(Self.chineseBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 1))
            await eventually { (0...1).allSatisfy { !model.snapshot.text(0, $0).isEmpty } }
            await settle(.milliseconds(100))
            model.receive(Self.notes([0: .translatedFrom(.japanese)]))
            #expect(model.snapshot.note(0, 0) == .translatedFrom(.japanese), "precondition")
            let tokenizer = FakeTokenizer(4..<6)
            model.wordTokenizer = tokenizer

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 5)

            #expect(model.selection?.word == "北京")
            #expect(tokenizer.languages == ["ja"])
        }
    }

    // MARK: - Retry and the reader's recovery (batch 2, A3 and A4)

    private static let enDeMissing = SelectionTranslation.failed(
        "Offline HQ's English → German language pack isn't downloaded yet — download it from the banner above")

    @Test("the bubble's Retry asks a failed lookup again once, never downloading; with the pack there it translates")
    func bubbleRetry() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.fetcher.offline = true
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { if case .failed = model.banner { true } else { false } }
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually { model.selection?.translation == Self.enDeMissing }
            rig.fetcher.offline = false
            let log = rig.log.all.count

            model.retrySelection()
            #expect(model.selection?.translation == .translating(downloadProgress: nil))
            await eventually { model.selection?.translation == Self.enDeMissing }
            // The Retry's own answer ends its request: a pack it prepared would have been begun before.
            #expect(Array(rig.log.all.dropFirst(log)) == [], "the Retry started a download")

            try await Self.install(rig)
            let texts = rig.bridge.texts.count
            model.retrySelection()
            await eventually { model.selection?.translation == .ready(text: "[en-de]run", notice: nil) }
            #expect(Array(rig.bridge.texts.dropFirst(texts)) == ["run"])
        }
    }

    @Test("the reader's Retry downloads the pack and translates again: a failed lookup of the book's pair is asked once more by itself")
    func recoveryAfterTheReadersRetry() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.fetcher.offline = true
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { if case .failed = model.banner { true } else { false } }
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually { model.selection?.translation == Self.enDeMissing }
            rig.fetcher.offline = false
            // Every state the bubble shows from here: one ask is one "Translating…" (a second one, its
            // answer from the cache, would not reach the library).
            var seen: [SelectionTranslation?] = []
            let mirror = model.selectionTranslator.onChange
            model.selectionTranslator.onChange = { seen.append($0?.translation); mirror?($0) }

            model.retry()

            await eventually { model.snapshot.text(0, 0) == "[en-de]run fast now" }
            await eventually { model.selection?.translation == .ready(text: "[en-de]run", notice: nil) }
            // The reader's last snapshot: the book translated and the banner idle, nothing left to plan.
            // A recovery asks the lookup in the receive that brings it (`.translating` in that turn,
            // `seen`), so every receive that could have asked again has happened by now.
            await eventually { (0...2).allSatisfy { !model.snapshot.text(0, $0).isEmpty } && model.banner == .none }
            #expect(rig.bridge.texts.filter { $0 == "run" }.count == 1, "the lookup was asked more than once: \(rig.bridge.texts)")
            #expect(seen.filter { if case .translating? = $0 { true } else { false } }.count == 1,
                    "asked again more than once: \(seen)")
        }
    }

    /// Fix round 1: a reader that never failed has nothing to recover from — a new segment arriving
    /// does not ask a lookup again that failed for its own reason.
    @Test("a healthy reader translating a new segment does not ask again a lookup that failed for its own reason")
    func noRecoveryWithoutAFailure() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let model = await rig.opened(Self.alphaBook(200))
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { (0...2).allSatisfy { !model.snapshot.text(0, $0).isEmpty } }
            await settle(.milliseconds(100))
            rig.transport.failDeepL(texts: ["alpha"])
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)
            await eventually { if case .failed = model.selection?.translation { true } else { false } }
            #expect(model.banner == .none, "precondition: the reader is healthy")

            model.visibleRange(Self.at(0, 150), Self.at(0, 152))
            await eventually { (150...152).allSatisfy { !model.snapshot.text(0, $0).isEmpty } }
            // The new translations have been received: a recovery would have asked the lookup again in
            // that receive (`.translating` in the same turn).
            #expect({ if case .failed = model.selection?.translation { true } else { false } }(), "the lookup was asked again")

            #expect(rig.transport.deeplRequests.filter { $0.text == "alpha" }.count == 1,
                    "the lookup was asked again: \(rig.transport.deeplRequests.map(\.text))")
        }
    }

    /// Fix round 1: a translation arriving while the failure banner still shows (a cached segment,
    /// a paragraph in another language) must not spend the recovery; the banner's Retry that then
    /// makes the reader translate again asks the lookup once more.
    @Test("a translation arriving under the failure banner does not spend the recovery; the banner's Retry then asks the lookup again")
    func recoveryNotSpentUnderTheBanner() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            rig.transport.failDeepL(all: true)
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { if case .failed = model.banner { true } else { false } }
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually { if case .failed = model.selection?.translation { true } else { false } }
            await settle(.milliseconds(100))
            guard case let .failed(message, short, persistent) = model.banner else {
                Issue.record("precondition: the failure banner")
                return
            }

            // An unrelated translation under the same failure.
            model.receive(TranslationUpdate(
                translations: [0: ["", "", "[cached] sit down here"]],
                state: .error(message: message, persistent: persistent, short: short)))
            // A recovery would ask the lookup again in that receive (`.translating` in the same turn).
            #expect({ if case .failed = model.selection?.translation { true } else { false } }(), "the recovery was spent")
            rig.transport.failDeepL()
            model.retry()

            await eventually { model.selection?.translation == .ready(text: "[DEEPL] run", notice: nil) }
        }
    }

    /// Fix round 1, ruling 4: an online translator with the translation hidden runs no engine, so no
    /// banner can offer the download (see `hiddenOnlineProviderWithoutThePair`).
    @Test("the pack-missing text names the banner when the reader can show one: Offline HQ with the translation hidden")
    func packMissingNamesTheBannerWhenOneCanShow() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.fetcher.offline = true
            rig.live.update { var a = $0; a.showTranslation = false; return a }
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { if case .failed = model.banner { true } else { false } }

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)

            await eventually { model.selection?.translation == Self.enDeMissing }
        }
    }

    /// The pack the bubble said was missing is downloaded by the reader's own retry on the return
    /// from the background (ruling R7), and the reader translates again.
    @Test("a failed lookup is asked again once the pack it waited for has downloaded on the return and the reader translates")
    func recoveryAfterTheReturn() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.fetcher.offline = true
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { if case .failed = model.banner { true } else { false } }
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            await eventually { model.selection?.translation == Self.enDeMissing }
            rig.fetcher.offline = false

            model.backgrounded()
            model.foregrounded()

            await eventually { model.snapshot.text(0, 0) == "[en-de]run fast now" }
            await eventually { model.selection?.translation == .ready(text: "[en-de]run", notice: nil) }
        }
    }

    /// `resolve()` is per pair: the book's pair falls back to Offline HQ, the paragraph's Russian is
    /// System's.
    @Test("the book's pair fell back to Offline HQ, a paragraph System translates: the lookup is answered by System")
    func paragraphAnsweredBySystem() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.select(.system)
            rig.system.downloads.markInstalled(source: .english, target: .german)
            rig.system.downloads.markInstalled(source: .russian, target: .german)
            let model = await rig.opened(Self.runBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { (0...2).allSatisfy { !model.snapshot.text(0, $0).isEmpty } }
            await settle(.milliseconds(100))
            model.receive(TranslationUpdate(
                notice: .fallbackNotice(requested: .system, servedBy: .bergamot, reason: .unsupportedPair),
                notes: [0: [1: .translatedFrom(.russian)]]))
            #expect(model.answering == .bergamot, "precondition: the book's pair fell back")

            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)

            await eventually {
                model.selection?.translation == .ready(text: DebugTranslationTransport.translated(.system, "walk"), notice: nil)
            }
        }
    }

    // MARK: - Save (Plan 4B; Review Focus 1)

    /// A saver for `runBook` (uri "book") over an in-memory vocabulary; its notice never hides.
    private static func saver() -> (ReaderWordSaver, FakeSavedWordRepository) {
        let repository = FakeSavedWordRepository()
        let saver = ReaderWordSaver(
            uri: "book", save: SaveWordUseCase(repository: repository), crashReporter: .none,
            notice: TransientNotice(clock: TestClock(), announce: { _ in }))
        return (saver, repository)
    }

    @Test("saving uses the popup translation without a second request")
    func saveUsesThePopupTranslation() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.deeplSelection(rig)
            let (saver, repository) = Self.saver()
            let before = rig.transport.deeplRequests.count

            let request = try #require(saver.request(from: model, book: Self.runBook))
            // Awaited: the save has ended, so anything it asked the transport is in its log.
            await saver.save(request)?.value

            #expect(rig.transport.deeplRequests.dropFirst(before).map(\.text) == [], "requests made by the save")
            #expect(repository.calls == [.insert(word: "run", sourceLang: "en")])
            let row = try #require(repository.stored.first)
            #expect([row.translation, row.sourceLang, row.targetLang] == ["[DEEPL] run", "en", "de"])
        }
    }

    @Test("save does nothing until the translation is ready")
    func saveWaitsForTheTranslation() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let model = await rig.opened(Self.runBook)
            let (saver, repository) = Self.saver()
            let gate = AsyncGate()
            rig.transport.hold("api.deepl.com", at: gate)
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            await eventually { model.selection?.translation == .translating(downloadProgress: nil) }

            let request = saver.request(from: model, book: Self.runBook)
            #expect(request == nil)
            #expect(saver.save(request) == nil)

            // The tap is not kept for later (its nil handle: nothing runs): the translation arriving
            // saves nothing.
            gate.open()
            await eventually { model.selection?.translation == .ready(text: "[DEEPL] run", notice: nil) }
            #expect(repository.calls == [], "saved before the translation was ready")
        }
    }

    @Test("save does nothing when the translation failed")
    func saveAfterAFailure() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.select(.deepl)
            let model = await rig.opened(Self.runBook)
            let (saver, repository) = Self.saver()
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            await eventually { model.selection?.translation == .failed("DeepL API key isn't set") }

            let request = saver.request(from: model, book: Self.runBook)
            #expect(request == nil)
            // A nil handle: nothing runs, so nothing can be stored later.
            #expect(saver.save(request) == nil)
            #expect(repository.calls == [], "saved a failed translation")
        }
    }

    /// The selection the bubble showed is gone after each change, so Save has nothing to store.
    @Test("a target, source or provider change leaves Save nothing to store", arguments: [Event.target, .source, .provider])
    func saveAfterAChange(_ event: Event) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.deeplSelection(rig)
            let (saver, repository) = Self.saver()
            try #require(saver.request(from: model, book: Self.runBook) != nil, "precondition: Save is ready")

            switch event {
            case .target: model.setTargetLanguage(.french)
            case .source: model.setSourceLanguage(.french)
            default: await model.selectProvider(.bergamot)
            }
            await eventually { model.selection == nil }

            let request = saver.request(from: model, book: Self.runBook)
            #expect(request == nil)
            let save = saver.save(request)
            #expect(save == nil)
            await save?.value
            #expect(repository.calls == [])
        }
    }

    /// Kotlin `DownloadParagraphLanguageTest`'s case: a lookup made in the book's language before the
    /// paragraph was told apart must not file its word under English.
    @Test("a popup opened before the paragraph was found to be German is closed, never saved as English")
    func staleEnglishPopupIsNeverSaved() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.quietDeeplModel(rig)
            let (saver, repository) = Self.saver()
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)
            await eventually { model.selection?.translation == .ready(text: "[DEEPL] walk", notice: nil) }
            try #require(saver.request(from: model, book: Self.runBook)?.sourceLang == .english, "precondition")

            model.receive(Self.notes([1: .needsModel(.german, .bergamot)]))

            #expect(model.selection == nil)
            let request = saver.request(from: model, book: Self.runBook)
            #expect(request == nil)
            // A nil handle: nothing runs, so nothing can be stored later.
            #expect(saver.save(request) == nil)
            #expect(repository.calls == [], "saved from the stale popup")
        }
    }

    /// J-TRN-04 step 6: a word from a paragraph in another language is filed under that language.
    @Test("a word on a paragraph translated from German is saved under German")
    func wordFiledUnderItsParagraphsLanguage() async throws {
        // Into French, so the paragraph's language, the book's and the target all differ.
        try await withTranslationRig(preferences: Self.preferences(.french)) { rig in
            let model = await Self.quietDeeplModel(rig)
            let (saver, repository) = Self.saver()
            model.receive(Self.notes([1: .translatedFrom(.german)]))
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)
            await eventually {
                if case .ready = model.selection?.translation { return true }
                return false
            }

            await saver.save(try #require(saver.request(from: model, book: Self.runBook)))?.value

            #expect(repository.calls == [.insert(word: "walk", sourceLang: "de")])
            #expect(repository.stored.first?.targetLang == "fr")
        }
    }

    // MARK: - Listen (Plan 4C; Review Focus 2)

    /// A reader's speech over a fake synthesizer (`noVoice`: the codes it has no voice for); its
    /// notice never hides.
    private static func speech(noVoice: Set<String> = []) -> (ReaderSpeech, FakeSpeechSynthesizer) {
        let synthesizer = FakeSpeechSynthesizer(noVoice: noVoice)
        let speech = ReaderSpeech(synthesizer: synthesizer, notice: TransientNotice(clock: TestClock(), announce: { _ in }))
        return (speech, synthesizer)
    }

    /// Kotlin `ParagraphNoteUiTest`'s.
    @Test("Listen on a word from a German paragraph speaks German")
    func listenOnAGermanParagraphSpeaksGerman() async throws {
        // Into French, so the paragraph's language, the book's and the target all differ.
        try await withTranslationRig(preferences: Self.preferences(.french)) { rig in
            let model = await Self.quietDeeplModel(rig)
            let (speech, synthesizer) = Self.speech()
            model.receive(Self.notes([1: .translatedFrom(.german)]))
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 0)
            try #require(model.selection?.word == "walk", "precondition")

            speech.listen(from: model)

            #expect(synthesizer.spokenCodes == ["de"])
        }
    }

    @Test("Listen speaks the original, never the translation, and asks the translator nothing")
    func listenSpeaksTheOriginal() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.deeplSelection(rig)
            let (speech, synthesizer) = Self.speech()
            let before = rig.transport.deeplRequests.count

            speech.listen(from: model)

            #expect(synthesizer.calls == [.speak(text: "run", code: "en")])
            // Decided in the call: every request goes through `SelectionTranslator.launch`, and its callers set the selection's state in the same call (`.translating`); still answered, nothing asked.
            #expect(model.selection?.translation == .ready(text: "[DEEPL] run", notice: nil))
            // Read before any task could have sent anything: this rests on the check above.
            #expect(rig.transport.deeplRequests.dropFirst(before).map(\.text) == [], "requests made by Listen")
        }
    }

    @Test("Listen is there in every translation state: while translating and after a failure")
    func listenInEveryState() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let model = await rig.opened(Self.runBook)
            let (speech, synthesizer) = Self.speech()
            let gate = AsyncGate()
            rig.transport.hold("api.deepl.com", at: gate)
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            await eventually { model.selection?.translation == .translating(downloadProgress: nil) }
            try #require(model.selection?.translation == .translating(downloadProgress: nil), "precondition")

            speech.listen(from: model)

            #expect(synthesizer.calls == [.speak(text: "run", code: "en")])
            gate.open()
        }
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.select(.deepl)
            let model = await rig.opened(Self.runBook)
            let (speech, synthesizer) = Self.speech()
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            await eventually { model.selection?.translation == .failed("DeepL API key isn't set") }
            try #require(model.selection?.translation == .failed("DeepL API key isn't set"), "precondition")

            speech.listen(from: model)

            #expect(synthesizer.calls == [.speak(text: "run", code: "en")])
        }
    }

    @Test("Listen on a sentence a handle drag widened speaks the whole sentence")
    func listenOnASentence() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.deeplSelection(rig)
            let (speech, synthesizer) = Self.speech()
            model.dragSelection(start: 0, end: 8)
            try #require(model.selection?.type == .sentence, "precondition")

            speech.listen(from: model)

            #expect(synthesizer.calls == [.speak(text: "run fast", code: "en")])
        }
    }

    @Test("Listen leaves the selection and the translation as they were")
    func listenLeavesTheSelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.deeplSelection(rig)
            let (speech, synthesizer) = Self.speech()
            let selected = model.selection
            let snapshot = model.snapshot

            speech.listen(from: model)

            try #require(synthesizer.calls.count == 1, "precondition: Listen spoke")
            #expect(model.selection == selected)
            #expect(model.snapshot == snapshot)
        }
    }

    @Test("Listen in a book the translators lack speaks the language it was detected as")
    func listenInAnUntranslatableBook() async throws {
        try await withTranslationRig { rig in
            let model = await rig.opened(TranslationBooks.marked(Array(repeating: [("fin_", 30)], count: 6)))
            let (speech, synthesizer) = Self.speech()
            try #require(model.detection == .unsupported("fi") && !model.translatable, "precondition")
            model.selectWord(chapter: 1, paragraph: 0, utf16Offset: 6)
            try #require(model.selection?.word == "paragraph", "precondition: \(String(describing: model.selection))")

            speech.listen(from: model)

            #expect(synthesizer.spokenCodes == ["fi"])
        }
    }

    @Test("Listen in a book whose language was not detected speaks nothing and says there is no voice")
    func listenInAnUndetectedBook() async throws {
        try await withTranslationRig(detector: MarkerDetector(fallback: nil), preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(5))
            let (speech, synthesizer) = Self.speech()
            try #require(model.detection == .unknown, "precondition")
            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 0)
            try #require(model.selection != nil, "precondition")

            speech.listen(from: model)

            #expect(synthesizer.calls == [.stop])
            #expect(speech.notice.text == "No voice for this language")
        }
    }

    @Test("Listen in a language without a voice says so and keeps the selection")
    func listenWithoutAVoice() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await Self.deeplSelection(rig)
            let (speech, _) = Self.speech(noVoice: ["en"])
            let selected = model.selection

            speech.listen(from: model)

            #expect(speech.notice.text
                == "No English voice on this device — add one in Settings › Accessibility › Spoken Content")
            #expect(model.selection == selected)
            #expect(model.selection != nil)
        }
    }

    @Test("Listen with no selection does nothing")
    func listenWithoutASelection() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(Self.runBook)
            let (speech, synthesizer) = Self.speech()
            try #require(model.selection == nil, "precondition")

            speech.listen(from: model)

            #expect(synthesizer.calls == [])
            #expect(speech.notice.text == nil)
        }
    }
}
#endif
