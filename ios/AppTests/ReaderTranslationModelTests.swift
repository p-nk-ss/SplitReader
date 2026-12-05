#if DEBUG
import Foundation
import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// The reader's translation model over the app's real composition (temp packs, echo library):
/// the translation cases of Kotlin's `ReaderViewModelTest`, and Review Focus 2–4.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReaderTranslationModelTests {
    private static func preferences(_ target: Language = .german) -> FakeReadingPreferences {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(target)
        return preferences
    }

    private static func at(_ chapter: Int, _ paragraph: Int) -> ReadingPosition {
        ReadingPosition(chapter: chapter, paragraph: paragraph)
    }

    private static func failed(_ banner: ReaderTranslationModel.Banner) -> String? {
        if case .failed(let message) = banner { message } else { nil }
    }

    // MARK: - Kotlin ReaderViewModelTest

    @Test("a language change retranslates every visible paragraph")
    func languageChangeRetranslates() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(20))
            model.visibleRange(Self.at(0, 0), Self.at(0, 9))
            await eventually { (0...9).allSatisfy { model.snapshot.text(0, $0) == "[en-de]c0p\($0)" } }

            model.setTargetLanguage(.french)

            await eventually { (0...9).allSatisfy { model.snapshot.text(0, $0) == "[en-fr]c0p\($0)" } }
            #expect(model.snapshot.target == .french)
        }
    }

    /// Kotlin's "hiding … stops a paid provider and showing it resumes": Offline HQ is on the device,
    /// so it keeps translating while hidden (engine E8); hiding keeps the translations and showing
    /// shows them at once, nothing asked again.
    @Test("hiding the translation keeps translating on the device, and showing shows the kept text at once")
    func hideKeepsShowShows() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(20))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { !model.snapshot.text(0, 4).isEmpty }

            rig.live.update { var a = $0; a.showTranslation = false; return a }
            await eventually { !model.snapshot.shown }
            model.visibleRange(Self.at(0, 10), Self.at(0, 14))
            await eventually { (10...14).allSatisfy { !model.snapshot.text(0, $0).isEmpty } }
            #expect(model.snapshot.text(0, 0) == "[en-de]c0p0", "hiding dropped the translations")
            await eventually { !model.snapshot.text(0, 19).isEmpty }
            await settle(.milliseconds(100))
            let asked = rig.bridge.translates

            rig.live.update { var a = $0; a.showTranslation = true; return a }
            await eventually { model.snapshot.shown }
            #expect((10...14).allSatisfy { model.snapshot.text(0, $0) == "[en-de]c0p\($0)" })
            #expect(rig.bridge.translates == asked, "showing asked the engine again")
        }
    }

    @Test("hide then show in one frame leaves the translation running")
    func hideThenShowInOneFrame() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(20))
            rig.live.update { var a = $0; a.showTranslation = false; return a }
            rig.live.update { var a = $0; a.showTranslation = true; return a }
            model.visibleRange(Self.at(0, 10), Self.at(0, 14))

            await eventually { (10...14).allSatisfy { model.snapshot.text(0, $0) == "[en-de]c0p\($0)" } }
            #expect(model.snapshot.shown)
        }
    }

    /// Review Focus 3: no network on first use; Retry works once it is back.
    @Test("retry reaches the engine")
    func retryReachesEngine() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.fetcher.offline = true
            let model = await rig.opened(TranslationBooks.numbered(30))
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { Self.failed(model.banner) != nil }
            #expect(Self.failed(model.banner)?.hasPrefix("Couldn't download the Offline HQ language pack (en→de") == true,
                    "\(model.banner)")
            #expect(model.snapshot.shown, "the reader stays readable: originals with placeholders")

            rig.fetcher.offline = false
            model.retry()

            await eventually { model.snapshot.text(0, 1) == "[en-de]c0p1" }
            await eventually { model.banner == .none }
        }
    }

    @Test("a target change clears translations and no old-language text appears later")
    func targetChangeNoOldText() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(20))
            model.visibleRange(Self.at(0, 0), Self.at(0, 9))
            await eventually { (0...9).allSatisfy { !model.snapshot.text(0, $0).isEmpty } }
            var seen: [TranslationSnapshot] = []
            model.didPublish = { seen.append($0) }

            model.setTargetLanguage(.french)
            await eventually { (0...9).allSatisfy { model.snapshot.text(0, $0) == "[en-fr]c0p\($0)" } }

            #expect(!seen.isEmpty)
            let leaked = seen.flatMap { $0.translations.values.flatMap { $0 } }.filter { $0.hasPrefix("[en-de]") }
            #expect(leaked.isEmpty, "old-language text after the change: \(Set(leaked))")
        }
    }

    /// Kotlin: activity recreation re-runs `loadBook` on the same view model. Here a second `load`
    /// of the reader's view model does nothing: no new open, the translations stay.
    @Test("reloading the same book keeps its translations")
    func reloadKeepsTranslations() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let harness = try ReaderHarness(
                files: files, results: [.success(TranslationBooks.numbered(20))], preferences: rig.preferences,
                live: rig.live, makeTranslation: { rig.model($0) })
            await harness.viewModel.load()
            let model = try #require(harness.viewModel.translation)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            // The window and its look-ahead (8): nothing more runs by itself.
            await eventually { model.snapshot.text(0, 12) == "[en-de]c0p12" }
            await settle(.milliseconds(100))
            let translations = model.snapshot.translations
            let asked = rig.bridge.translates

            await harness.viewModel.load()
            await settle()

            #expect(harness.parser.calls == 1)
            #expect(model.snapshot.translations == translations)
            #expect(rig.bridge.translates == asked, "translated again")
        }
    }

    @Test("earlier chapters keep their translations after a forward jump")
    func forwardJumpKeepsEarlier() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(10, 10, 10))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { (0...4).allSatisfy { model.snapshot.text(0, $0) == "[en-de]c0p\($0)" } }

            model.jumped(to: Self.at(2, 0))

            await eventually { model.snapshot.text(2, 0) == "[en-de]c2p0" }
            #expect((0...4).allSatisfy { model.snapshot.text(0, $0) == "[en-de]c0p\($0)" })
        }
    }

    // MARK: - The reader's view model

    @Test("the reader's view model opens the translation with the book, forwards a chapter jump, and closes it when it leaves")
    func viewModelWiring() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let harness = try ReaderHarness(
                files: files, results: [.success(TranslationBooks.numbered(10, 10, 10))], preferences: rig.preferences,
                live: rig.live, makeTranslation: { rig.model($0) })
            let model = try #require(harness.viewModel.translation)
            #expect(model.uri == ReaderHarness.uri)
            await harness.viewModel.load()
            #expect(model.source == .english, "detected before the book is shown")
            #expect(model.snapshot.shown)

            harness.viewModel.selectChapter(2)
            await eventually { model.snapshot.text(2, 0) == "[en-de]c2p0" }

            harness.viewModel.didLeave()
            #expect(model.isClosed)
        }
    }

    // MARK: - Review Focus 2–4

    @Test("a book whose language cannot be detected is untranslatable until a language is chosen")
    func undetectedUntilChosen() async throws {
        try await withTranslationRig(detector: MarkerDetector(fallback: nil), preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(5))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await settle()
            #expect(model.detection == .unknown)
            #expect(!model.translatable)
            #expect(!model.snapshot.shown)
            #expect(rig.bridge.translates == 0)
            #expect(rig.log.all.isEmpty)

            model.setSourceLanguage(.english)

            #expect(model.translatable)
            await eventually { model.snapshot.text(0, 4) == "[en-de]c0p4" }
            #expect(model.snapshot.shown)
        }
    }

    @Test("a book already in the target language flips the target")
    func bookInTargetLanguageFlipsTarget() async throws {
        let preferences = Self.preferences(.english)
        try await withTranslationRig(preferences: preferences) { rig in
            let model = await rig.opened(TranslationBooks.numbered(3))
            #expect(model.source == .english)
            #expect(model.target == .russian)
            #expect(preferences.getTargetLanguage() == .russian)
        }
        #expect(ReaderTranslationModel.targetFor(.german, .german) == .english)
        #expect(ReaderTranslationModel.targetFor(.german, .french) == .french)
        #expect(ReaderTranslationModel.targetFor(nil, .french) == .french)
    }

    @Test("closing mid-download cancels it; a later open of the same book resumes the pack")
    func closeMidDownloadThenResume() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let gate = AsyncGate()
            rig.fetcher.hold = gate
            let first = await rig.opened(TranslationBooks.numbered(5))
            first.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { rig.log.all.contains("chunk model.ende.intgemm.alphas.bin.gz") }

            first.close()

            await eventually { rig.log.all.contains("threw Offline HQ en→de") }
            #expect(!rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
            #expect(first.banner == .none)

            rig.fetcher.hold = nil
            let second = await rig.opened(TranslationBooks.numbered(5))
            second.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { second.snapshot.text(0, 4) == "[en-de]c0p4" }
            // The first fetch after the close starts where the cut one stopped.
            #expect(rig.modelFetches.dropFirst().first?.hasSuffix(" @0") == false, "\(rig.modelFetches)")
            gate.open()
        }
    }

    @Test("an installed pack never shows Preparing translation…")
    func installedPackNoPreparing() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            for try await _ in rig.composition.download(.english, .german) {}
            let model = rig.model(clock: TestClock())
            var banners: [ReaderTranslationModel.Banner] = []
            model.didChangeBanner = { banners.append($0) }
            await model.bookLoaded(TranslationBooks.numbered(30), at: .START)
            model.visibleRange(Self.at(0, 0), Self.at(0, 9))
            await eventually { model.snapshot.text(0, 9) == "[en-de]c0p9" }
            await eventually { model.banner == .none }

            #expect(!banners.isEmpty)
            #expect(!banners.contains { if case .preparing = $0 { true } else { false } }, "\(banners)")
        }
    }

    @Test("Preparing translation… shows for a download's progress at once, and after 300 ms of a state with none")
    func preparingAfterDelay() async throws {
        try await withTranslationRig { rig in
            let clock = TestClock()
            let model = rig.model(clock: clock)
            model.receive(TranslationUpdate(state: .translating(0)))
            #expect(model.banner == .translating(0))

            model.receive(TranslationUpdate(state: .downloadingModel(nil)))
            #expect(model.banner == .translating(0))
            await eventually { clock.sleeperCount == 1 }
            clock.advance(by: .milliseconds(299))
            await settle(.milliseconds(50))
            #expect(model.banner == .translating(0))
            clock.advance(by: .milliseconds(1))
            await eventually { model.banner == .preparing(nil) }

            model.receive(TranslationUpdate(state: .downloadingModel(0.426)))
            #expect(model.banner == .preparing(42))

            // A state that ends before 300 ms is never shown.
            model.receive(TranslationUpdate(state: .translating(50)))
            model.receive(TranslationUpdate(state: .downloadingModel(nil)))
            await eventually { clock.sleeperCount == 1 }
            model.receive(TranslationUpdate(state: .translating(60)))
            clock.advance(by: .milliseconds(300))
            await settle(.milliseconds(50))
            #expect(model.banner == .translating(60))
        }
    }

    /// "Differs" 5: a download failure shows its text; the return to the foreground asks once.
    @Test("a download failure shows its text; foregrounded() retries once")
    func downloadFailureForegroundRetriesOnce() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.fetcher.offline = true
            let model = await rig.opened(TranslationBooks.numbered(5))
            await eventually { Self.failed(model.banner) != nil }
            #expect(Self.failed(model.banner)?.hasPrefix("Couldn't download the Offline HQ language pack") == true)
            let begins = rig.begins("Offline HQ en→de")
            var banners: [ReaderTranslationModel.Banner] = []
            model.didChangeBanner = { banners.append($0) }

            model.foregrounded()

            await eventually { rig.begins("Offline HQ en→de") == begins + 1 && Self.failed(model.banner) != nil }
            await settle()
            #expect(rig.begins("Offline HQ en→de") == begins + 1, "retried more than once")
            #expect(banners.contains { if case .translating = $0 { true } else { false } }, "the retry ran: \(banners)")
        }
    }

    // MARK: - A cut in the background (ruling R7, refined)

    @Test("after the background, the first failure is retried once, not shown; a second one is shown")
    func cutFailureRetriedOnce() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            model.receive(TranslationUpdate(state: .translating(0)))
            model.backgrounded()
            let retries = model.engineRetries
            model.foregrounded()
            #expect(model.engineRetries == retries + 1, "the return asks the engine to retry")

            model.receive(TranslationUpdate(state: .transientError("Translation failed")))
            #expect(model.banner == .none)
            #expect(model.engineRetries == retries + 2)

            model.receive(TranslationUpdate(state: .translating(0)))
            model.receive(TranslationUpdate(state: .transientError("Translation failed")))
            #expect(model.banner == .failed("Translation failed"))
            #expect(model.engineRetries == retries + 2, "a retry loop")
        }
    }

    @Test("after the background, a new translation clears the flag: a later failure shows at once")
    func translationAfterReturnClearsFlag() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            model.backgrounded()
            model.foregrounded()
            let retries = model.engineRetries

            model.receive(TranslationUpdate(translations: [0: ["c0p0", ""]], state: .translating(50)))
            model.receive(TranslationUpdate(translations: [0: ["c0p0", ""]], state: .transientError("Translation failed")))

            #expect(model.banner == .failed("Translation failed"))
            #expect(model.engineRetries == retries)
        }
    }

    @Test("after the background, a persistent failure is shown")
    func persistentFailureShown() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            model.backgrounded()
            let retries = model.engineRetries
            let missingKey = TranslationState.error(message: "DeepL API key isn't set", persistent: true, short: "x")

            model.receive(TranslationUpdate(state: missingKey))

            #expect(model.banner == .failed("DeepL API key isn't set"))
            #expect(model.engineRetries == retries)
        }
    }

    @Test("the system's cut of the book pair's download is retried, never shown as a failure")
    func systemCutOfSegmentDownload() async throws {
        try await withTranslationRig(preferences: Self.preferences(), appBackground: true) { rig in
            let host = try #require(rig.host)
            let gate = AsyncGate()
            rig.fetcher.hold = gate
            let model = await rig.opened(TranslationBooks.numbered(5))
            var banners: [ReaderTranslationModel.Banner] = []
            model.didChangeBanner = { banners.append($0) }
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { rig.log.all.contains("chunk model.ende.intgemm.alphas.bin.gz") && host.expirations.count == 1 }

            model.backgrounded()
            host.expirations.first?()
            rig.fetcher.hold = nil
            gate.open()
            model.foregrounded()

            await eventually { model.snapshot.text(0, 4) == "[en-de]c0p4" }
            #expect(!banners.contains { Self.failed($0) != nil }, "\(banners)")
        }
    }

    @Test("a Download and translate cut by the system starts again when the app is active, and resumes")
    func systemCutOfParagraphDownload() async throws {
        let tail = " — long enough to be told apart from a short reply or a name, by some margin."
        let german = "ger_ Ein Brief" + tail
        let book = Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "C", paragraphs: ["An English paragraph" + tail, german])],
            filePath: "book")
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: Self.preferences(.french), appBackground: true) { rig in
            let host = try #require(rig.host)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 1))
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .bergamot) }
            let gate = AsyncGate()
            rig.fetcher.hold = gate
            let expirations = host.expirations.count

            model.download(.german)
            await eventually { rig.log.all.contains("chunk model.deen.intgemm.alphas.bin.gz") && host.expirations.count == expirations + 1 }
            model.backgrounded()
            host.expirations.last?()
            await settle()
            #expect(model.snapshot.downloads[.german] != .failed, "the system's cut shown as a failure")
            #expect(model.snapshot.downloads[.german] != nil)

            rig.fetcher.hold = nil
            gate.open()
            model.foregrounded()

            await eventually { model.snapshot.note(0, 1) == .translatedFrom(.german) }
            #expect(model.snapshot.downloads.isEmpty)
            let deen = rig.modelFetches.filter { $0.contains("deen") }
            #expect(deen.count >= 2 && !deen[1].hasSuffix(" @0"), "the download did not resume: \(rig.modelFetches)")
        }
    }

    // MARK: - The snapshot

    @Test("the snapshot keeps the storage of a chapter that did not change")
    func unchangedChapterKeepsStorage() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(5, 30))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            // The look-ahead (8) ends at c1p7.
            await eventually { model.snapshot.text(1, 7) == "[en-de]c1p7" }
            await settle(.milliseconds(100))
            let first = try #require(model.snapshot.translations[0])

            model.jumped(to: Self.at(1, 20))
            await eventually { model.snapshot.text(1, 20) == "[en-de]c1p20" }

            let after = try #require(model.snapshot.translations[0])
            #expect(TranslationSnapshot.sameStorage(first, after))
        }
    }

    @Test("the split ratio follows the appearance")
    func splitRatioFollowsAppearance() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(3))
            rig.live.update { var a = $0; a.splitRatio = 0.6; return a }
            await eventually { model.snapshot.splitRatio == 0.6 }
            #expect(model.snapshot.shown)
        }
    }
}
#endif
