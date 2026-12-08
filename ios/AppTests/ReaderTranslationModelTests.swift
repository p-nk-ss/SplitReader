#if DEBUG
import Foundation
import MirrolitCore
import Testing
import SwiftUI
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

    /// The chapter picked is the one on screen: the jump lands on the range the list reported last,
    /// which it does not report again. The engine must keep that range, not the one paragraph
    /// (paragraphs 9–12 are past the look-ahead of 8).
    @Test("a jump to a chapter whose start is already on screen keeps the whole visible range translated")
    func jumpWithinTheReportedRange() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(30, 30))
            model.visibleRange(Self.at(1, 0), Self.at(1, 12))

            model.jumped(to: Self.at(1, 0))

            await eventually { (0...12).allSatisfy { model.snapshot.text(1, $0) == "[en-de]c1p\($0)" } }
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
            await eventually { first.banner != .none }

            first.close()

            await eventually { rig.log.all.contains("threw Offline HQ en→de") }
            #expect(!rig.composition.offlineHQ.store.isInstalled(TestPacks.enDe))
            #expect(first.banner == .none, "a closed model keeps no engine banner")

            rig.fetcher.hold = nil
            let second = await rig.opened(TranslationBooks.numbered(5))
            second.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { second.snapshot.text(0, 4) == "[en-de]c0p4" }
            // Several chunks: every fetch after the cut one continues where it stopped.
            let later = rig.modelFetches.dropFirst()
            #expect(!later.isEmpty && later.allSatisfy { !$0.hasSuffix(" @0") }, "\(rig.modelFetches)")
            gate.open()
        }
    }

    @Test("an installed pack never shows Preparing translation…")
    func installedPackNoPreparing() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            for try await _ in rig.composition.download(.english, .german, provider: .bergamot) {}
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

    /// The 300 ms are over while the engine has already moved on and its newer state is still on
    /// its way to the model: the engine's own state decides (Task 7 review, M5).
    @Test("the delay over, a state the engine has already left shows no Preparing translation…")
    func preparingDecidedByTheEngine() async throws {
        try await withTranslationRig { rig in
            let clock = TestClock()
            let model = rig.model(clock: clock)
            model.receive(TranslationUpdate(state: .translating(0)))
            model.receive(TranslationUpdate(state: .downloadingModel(nil)))
            await eventually { clock.sleeperCount == 1 }

            clock.advance(by: .milliseconds(300))
            await settle(.milliseconds(100))

            #expect(model.banner == .translating(0), "the engine is idle, not preparing")
        }
    }

    /// The 300 ms are over while the engine has moved on, but the model still says
    /// `downloadingModel`: a later value equal to it (the engine back in `downloadingModel`, the
    /// states between skipped by the newest-only stream) changes no state, so a timer that gave up
    /// would never show "Preparing…" for that wait.
    @Test("a check the engine refused keeps watching while the model still says downloadingModel")
    func preparingTimerKeepsWatching() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let clock = TestClock()
            let gate = AsyncGate()
            rig.fetcher.holdBefore = gate
            let model = rig.model(clock: clock)
            model.receive(TranslationUpdate(state: .downloadingModel(nil)))
            await eventually { clock.sleeperCount == 1 }

            clock.advance(by: .milliseconds(300))  // the engine is idle: refused
            await eventually { clock.sleeperCount == 1 }
            #expect(clock.sleeperCount == 1, "the timer gave up")
            #expect(model.banner == .none)

            // The engine now waits for its pack with no progress; the model already says so.
            model.receive(TranslationUpdate(state: .downloadingModel(nil)))
            await model.bookLoaded(TranslationBooks.numbered(5), at: .START)
            await eventually { rig.log.all.contains { $0.hasPrefix("fetch ") } }
            for _ in 0..<20 where model.banner != .preparing(nil) {
                await eventually { clock.sleeperCount == 1 }
                clock.advance(by: .milliseconds(300))
                await settle(.milliseconds(20))
            }
            #expect(model.banner == .preparing(nil))
            gate.open()
        }
    }

    @Test("Preparing translation… shows for a download's progress at once, and after 300 ms of a state with none")
    func preparingAfterDelay() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let clock = TestClock()
            let gate = AsyncGate()
            rig.fetcher.holdBefore = gate
            let model = rig.model(clock: clock)
            await model.bookLoaded(TranslationBooks.numbered(5), at: .START)
            await eventually { rig.log.all.contains { $0.hasPrefix("fetch ") } && clock.sleeperCount == 1 }
            // `.translating(0)` if the model's subscription saw the segment start, `.none` if its first
            // value was already `downloadingModel(nil)` (the subscription after the open's reset can
            // start late): either way, not "Preparing…" yet.
            let before = model.banner
            #expect(before == .translating(0) || before == .none, "\(before)")

            clock.advance(by: .milliseconds(299))
            await settle(.milliseconds(50))
            #expect(model.banner == before)
            clock.advance(by: .milliseconds(1))
            await eventually { model.banner == .preparing(nil) }
            gate.open()
            await eventually { model.snapshot.text(0, 4) == "[en-de]c0p4" }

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

    /// "Differs" 5 and M3: a shown failure waits for Retry when the app comes back from `.inactive`
    /// (Control Centre); back from the background the engine is asked again.
    @Test("a download failure shows its text; a return from inactive asks nothing, a return from the background asks again")
    func downloadFailureAndReturns() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.fetcher.offline = true
            let model = await rig.opened(TranslationBooks.numbered(5))
            await eventually { Self.failed(model.banner) != nil }
            #expect(Self.failed(model.banner)?.hasPrefix("Couldn't download the Offline HQ language pack") == true)
            let begins = rig.begins("Offline HQ en→de")
            let retries = model.engineRetries

            model.foregrounded()  // .inactive → .active
            await settle()
            #expect(model.engineRetries == retries, "a return from inactive retried")
            #expect(rig.begins("Offline HQ en→de") == begins)
            #expect(Self.failed(model.banner) != nil, "the shown failure waits for Retry")

            model.backgrounded()
            model.foregrounded()
            await eventually { rig.begins("Offline HQ en→de") > begins }
            await eventually { Self.failed(model.banner) != nil }
            await settle()
            // The return's retry, then (its failure being the first after the return) one more.
            #expect(rig.begins("Offline HQ en→de") == begins + 2, "\(rig.begins("Offline HQ en→de") - begins) retries")
        }
    }

    // MARK: - A cut in the background (ruling R7, final form)

    @Test("away, a failure is neither shown nor retried; the return retries; then one failure is retried, the next shown")
    func cutFailureRule() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            model.receive(TranslationUpdate(state: .translating(0)))
            let retries = model.engineRetries
            model.backgrounded()

            model.receive(TranslationUpdate(state: .transientError("Translation failed")))
            #expect(model.banner == .none)
            #expect(model.engineRetries == retries, "retried while away")

            model.foregrounded()
            #expect(model.engineRetries == retries + 1, "the return asks the engine to retry")

            model.receive(TranslationUpdate(state: .translating(0)))
            model.receive(TranslationUpdate(state: .transientError("Translation failed")))
            #expect(model.banner == .none, "the first failure after the return was shown")
            #expect(model.engineRetries == retries + 2)

            model.receive(TranslationUpdate(state: .translating(0)))
            model.receive(TranslationUpdate(state: .transientError("Translation failed")))
            #expect(model.banner == .failed("Translation failed"))
            #expect(model.engineRetries == retries + 2, "a retry loop")
        }
    }

    @Test("a hidden failure retried, then the identical failure with no state between (the newest-only stream skipped them): shown")
    func identicalFailureAfterSilentRetry() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            model.receive(TranslationUpdate(state: .translating(0)))
            model.backgrounded()
            model.foregrounded()
            let retries = model.engineRetries

            model.receive(TranslationUpdate(state: .transientError("Translation failed")))
            #expect(model.banner == .none)
            #expect(model.engineRetries == retries + 1, "the hidden failure is retried")

            model.receive(TranslationUpdate(state: .transientError("Translation failed")))
            #expect(model.banner == .failed("Translation failed"), "no banner and no Retry")

            // Retry, and the engine's next value is idle (nothing left to translate): the failure goes.
            model.retry()
            model.receive(TranslationUpdate(state: .idle))
            #expect(model.banner == .none, "the failure stayed after a retry that ended idle")
        }
    }

    @Test("after the background, a new translation clears the flag: a later failure shows at once")
    func translationAfterReturnClearsFlag() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            model.backgrounded()
            model.receive(TranslationUpdate(translations: [0: ["c0p0", ""]], state: .translating(50)))
            model.foregrounded()
            let retries = model.engineRetries

            model.receive(TranslationUpdate(translations: [0: ["c0p0", ""]], state: .transientError("Translation failed")))

            #expect(retries == 0, "the flag outlived a translation made while away")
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

    /// The system cuts the book pair's download; the stray "Translation failed" lands while the app
    /// is still away (`returnFirst` false) or after it came back (true).
    @Test("the system's cut of the book pair's download is retried, never shown as a failure", arguments: [false, true])
    func systemCutOfSegmentDownload(returnFirst: Bool) async throws {
        try await withTranslationRig(preferences: Self.preferences(), appBackground: true) { rig in
            let host = try #require(rig.host)
            let gate = AsyncGate()
            rig.fetcher.hold = gate
            let model = await rig.opened(TranslationBooks.numbered(5))
            var banners: [ReaderTranslationModel.Banner] = []
            model.didChangeBanner = { banners.append($0) }
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { rig.log.all.contains("chunk model.ende.intgemm.alphas.bin.gz") && host.expirations.count == 1 }
            await eventually { if case .preparing = model.banner { true } else { false } }
            let retries = model.engineRetries

            model.backgrounded()
            if returnFirst { model.foregrounded() }
            rig.fetcher.hold = nil
            host.expirations.first?()
            gate.open()
            if !returnFirst {
                // The failure arrives while away: the banner leaves "Preparing…", nothing is retried.
                await eventually { model.banner == .none }
                await settle(.milliseconds(100))
                #expect(model.engineRetries == retries, "retried while away")
                model.foregrounded()
            }

            await eventually { model.snapshot.text(0, 4) == "[en-de]c0p4" }
            #expect(!banners.contains { Self.failed($0) != nil }, "\(banners)")
            #expect(model.engineRetries == retries + (returnFirst ? 2 : 1), "\(model.engineRetries - retries) retries")
        }
    }

    private static let tail = " — long enough to be told apart from a short reply or a name, by some margin."
    private static let germanBook = Book(
        title: "T", author: "A",
        chapters: [Chapter(index: 0, title: "C", paragraphs: ["An English paragraph" + tail, "ger_ Ein Brief" + tail])],
        filePath: "book")

    @Test("a Download and translate cut while the app is away waits for the return, then resumes")
    func systemCutOfParagraphDownload() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: Self.preferences(.french), appBackground: true) { rig in
            let host = try #require(rig.host)
            let model = await rig.opened(Self.germanBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 1))
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .bergamot) }
            let gate = AsyncGate()
            rig.fetcher.hold = gate
            let expirations = host.expirations.count

            model.download(.german)
            await eventually { rig.log.all.contains("chunk model.deen.intgemm.alphas.bin.gz") && host.expirations.count == expirations + 1 }
            model.backgrounded()
            rig.fetcher.hold = nil
            host.expirations.last?()
            gate.open()
            await settle()
            #expect(model.snapshot.downloads[.german] != .failed, "the system's cut shown as a failure")
            #expect(model.snapshot.downloads[.german] != nil)
            #expect(rig.modelFetches.filter { $0.contains("deen") }.count == 1, "started again while away")

            model.foregrounded()

            await eventually { model.snapshot.note(0, 1) == .translatedFrom(.german) }
            #expect(model.snapshot.downloads.isEmpty)
            let deen = rig.modelFetches.filter { $0.contains("deen") }
            #expect(deen.count >= 2 && deen.dropFirst().allSatisfy { !$0.hasSuffix(" @0") }, "the download did not resume: \(rig.modelFetches)")
        }
    }

    @Test("a Download and translate cut while the app is active starts again once per tap, then fails")
    func paragraphDownloadCutWhileActive() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: Self.preferences(.french), appBackground: true) { rig in
            let host = try #require(rig.host)
            let model = await rig.opened(Self.germanBook)
            model.visibleRange(Self.at(0, 0), Self.at(0, 1))
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .bergamot) }
            let gate = AsyncGate()
            rig.fetcher.hold = gate
            let expirations = host.expirations.count
            @MainActor func deenFetches() -> Int { rig.modelFetches.filter { $0.contains("deen") }.count }

            model.download(.german)
            await eventually { deenFetches() == 1 && host.expirations.count == expirations + 1 }
            host.expirations.last?()
            await eventually { deenFetches() == 2 && host.expirations.count == expirations + 2 }
            #expect(model.snapshot.downloads[.german] != .failed)

            host.expirations.last?()
            await eventually { model.snapshot.downloads[.german] == .failed }
            await settle()
            #expect(deenFetches() == 2, "a third start: no limit")
            gate.open()
        }
    }

    // MARK: - Lifetime (Task 7 review, Important 1 and M9)

    /// A chapter with no paragraphs: a reset changes nothing the engine publishes, so an old follower
    /// that is not cancelled would wait for a value for ever.
    @Test("each reset retires the model's old follower of the engine; the model follows with one")
    func resetsRetireOldFollowers() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            rig.preferences.setSourceLanguage("book", .english)  // nothing to detect in an empty book
            let model = await rig.opened(TranslationBooks.numbered(0))
            #expect(model.translatable)
            await eventually { model.followersEnded == 1 }  // the open's reset replaced the first
            for (n, target) in [Language.french, .german, .french].enumerated() {
                model.setTargetLanguage(target)
                await eventually { model.followersEnded == n + 2 }
            }
            await settle(.milliseconds(100))
            #expect(model.followersEnded == 4, "\(model.followersEnded) followers ended")
            model.close()
            await eventually { model.followersEnded == 5 }
        }
    }

    @Test("a load cancelled while the book's language is detected closes the book's translation")
    func cancelledLoadCloses() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let detector = GatedDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let harness = try ReaderHarness(
                files: files, results: [.success(TranslationBooks.numbered(5))], preferences: rig.preferences,
                live: rig.live, makeTranslation: { rig.model($0) })
            let model = try #require(harness.viewModel.translation)
            let load = Task { await harness.viewModel.load() }
            await eventually { detector.arrived }

            load.cancel()
            detector.gate.open()
            await load.value

            #expect(model.isClosed, "the engine works on for a reader that has gone")
            // The engine shuts down: its snapshots end (they never do while it is open).
            let ended = Task {
                for await _ in model.engineUpdates {}
                return true
            }
            #expect(await valueOrFalse(ended, after: .seconds(5)), "the engine was not shut down")
        }
    }

    /// Leaving while the book loads or after its failure: `ReaderReady`'s `didLeave` never runs.
    @Test("leaving the reader while its book loads, or after it failed, closes the book's translation", arguments: [false, true])
    func leavingWithoutABookCloses(failed: Bool) async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let books = files.root.appendingPathComponent("books", isDirectory: true)
            try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
            try Data("a book".utf8).write(to: books.appendingPathComponent("book-a.epub"))
            let hanging = ReaderScreenTests.HangingBookParser()
            let parser: any BookParser = failed ? ScriptedBookParser([.failure(FakeFailure("broken book"))]) : hanging
            let parse = ParseBookUseCase(
                parsers: [parser],
                environment: ParserEnvironment(
                    filesDir: files.root.appendingPathComponent("files", isDirectory: true),
                    cacheDir: files.root.appendingPathComponent("cache", isDirectory: true)),
                crashReporter: .none)
            let bookFiles = FakeBookFiles(root: files.root)
            let stack = ReaderScreenTests.Stack()
            var made: ReaderViewModel?

            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
            let host = UIHostingController(rootView: ReaderScreenTests.StackHost(stack: stack, live: rig.live) { uri in
                let viewModel = ReaderViewModel(
                    uri: uri, files: bookFiles, parse: parse, preferences: rig.preferences, appearance: rig.live,
                    pictureSizes: PictureSizes(), makeTranslation: { rig.model($0) })
                made = viewModel
                return viewModel
            })
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            @MainActor func settleWindow() async {
                for _ in 0..<20 {
                    window.layoutIfNeeded()
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
            @MainActor func isFailed() -> Bool { if case .failed = made?.state { true } else { false } }

            for _ in 0..<100 where !(failed ? isFailed() : hanging.started) { await settleWindow() }
            let model = try #require(made?.translation)
            #expect(!model.isClosed)

            stack.path.removeAll()
            for _ in 0..<100 where !model.isClosed { await settleWindow() }
            #expect(model.isClosed, "the translation outlived the reader")
        }
    }

    /// `task`'s value, or false when it has not ended within `limit` (the task is then cancelled).
    private func valueOrFalse(_ task: Task<Bool, Never>, after limit: Duration) async -> Bool {
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { await task.value }
            group.addTask {
                try? await Task.sleep(for: limit)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            task.cancel()
            return first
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
