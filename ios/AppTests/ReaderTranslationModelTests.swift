#if DEBUG
import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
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
        if case .failed(let message, _, _) = banner { message } else { nil }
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
                live: rig.live, makeTranslation: { rig.model($0, activity: $1) })
            await harness.viewModel.load()
            let model = try #require(harness.viewModel.translation)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            // The window and its look-ahead (8): nothing more runs by itself.
            await eventually { model.snapshot.text(0, 12) == "[en-de]c0p12" }
            await settle(.milliseconds(100))
            let translations = model.snapshot.translations
            let asked = rig.bridge.texts.count
            var seen: [TranslationSnapshot] = []
            model.didPublish = { seen.append($0) }

            await harness.viewModel.load()
            #expect(harness.parser.calls == 1)
            // Marker on the model's one engine call queue, after anything the second load sent: paragraph
            // 19, past the look-ahead. Calls reach the engine in order and a viewport cancels no segment,
            // so a re-open's reset is handled (and its segment finished) before 19 is translated; the reset
            // hides the translations in the model's own publish until it is answered (`seen`).
            model.visibleRange(Self.at(0, 19), Self.at(0, 19))
            await eventually { model.snapshot.text(0, 19) == "[en-de]c0p19" }

            @MainActor func kept(_ s: TranslationSnapshot) -> Bool { (0...12).allSatisfy { s.text(0, $0) == translations[0]?[$0] } }
            #expect(seen.allSatisfy(kept), "the second load hid or changed the translations")
            let again = rig.bridge.texts.dropFirst(asked).filter { t in (0...12).contains { "c0p\($0)" == t } }
            #expect(again.isEmpty, "translated again: \(again)")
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
                live: rig.live, makeTranslation: { rig.model($0, activity: $1) })
            let model = try #require(harness.viewModel.translation)
            #expect(model.uri == ReaderHarness.uri)
            await harness.viewModel.load()
            #expect(model.source == .english, "detected before the book is shown")
            #expect(model.snapshot.shown)

            harness.viewModel.selectChapter(2)
            await eventually { model.snapshot.text(2, 0) == "[en-de]c2p0" }

            harness.viewModel.hidden()
            #expect(model.isClosed)
        }
    }

    @Test("a bookmark jump is forwarded: the target paragraph is translated first")
    func bookmarkJumpForwarded() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let harness = try ReaderHarness(
                files: files, results: [.success(TranslationBooks.numbered(10, 10, 10))], preferences: rig.preferences,
                live: rig.live, makeTranslation: { rig.model($0, activity: $1) })
            let model = try #require(harness.viewModel.translation)
            await harness.viewModel.load()

            // What the load set going has ended: the next text asked is the jump's.
            await settle()
            let asked = rig.bridge.texts.count

            harness.viewModel.jumpToBookmark(chapter: 2, paragraph: 5)

            await eventually { model.snapshot.text(2, 5) == "[en-de]c2p5" }
            #expect(rig.bridge.texts.dropFirst(asked).first == "c2p5", "\(rig.bridge.texts.dropFirst(asked))")
        }
    }

    // MARK: - Review Focus 2–4

    @Test("a book whose language cannot be detected is untranslatable until a language is chosen")
    func undetectedUntilChosen() async throws {
        try await withTranslationRig(detector: MarkerDetector(fallback: nil), preferences: Self.preferences()) { rig in
            let model = await rig.opened(TranslationBooks.numbered(5))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            // No signal: the engine is never opened here, so it ignores a viewport and nothing sent to
            // it has an effect the test could wait for; an open sent by mistake would translate later
            // (seam: a count of the calls the engine has handled).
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
            model.onBannerChange = { _, new in banners.append(new) }
            await model.bookLoaded(TranslationBooks.numbered(30), at: .START)
            model.visibleRange(Self.at(0, 0), Self.at(0, 9))
            await eventually { model.snapshot.text(0, 9) == "[en-de]c0p9" }
            await eventually { model.banner == .none }

            #expect(!banners.isEmpty)
            #expect(!banners.contains { if case .preparing = $0 { true } else { false } }, "\(banners)")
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
                // The woken timer decides: "Preparing…", or it watches again (a new sleeper).
                await eventually { model.banner == .preparing(nil) || clock.sleeperCount == 1 }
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
            // The delay's only sleeper is still asleep: nothing can end the wait before 300 ms.
            #expect(clock.sleeperCount == 1, "the preparing delay ended before 300 ms")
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
            // The state that ended the wait cancelled its delay: no sleeper is left to wake.
            #expect(clock.sleeperCount == 0, "the preparing delay outlived the state that ended it")
            clock.advance(by: .milliseconds(300))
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

            // The rule decides in the call: a retry would be asked of the engine (and counted) before
            // `foregrounded` returns. A download begun anyway would also show in the end count below.
            model.foregrounded()  // .inactive → .active
            #expect(model.engineRetries == retries, "a return from inactive retried")
            #expect(rig.begins("Offline HQ en→de") == begins)  // rests on the check above and the end count
            #expect(Self.failed(model.banner) != nil, "the shown failure waits for Retry")

            model.backgrounded()
            model.foregrounded()
            await eventually { rig.begins("Offline HQ en→de") > begins }
            await eventually { Self.failed(model.banner) != nil }
            // The failure shows: the rule decided it in the receive that wrote it, so every retry it
            // asks has been asked (counted) by now, and each began its download before failing. With
            // the engine stopped by the shown failure, nothing else can begin one.
            #expect(model.engineRetries == retries + 2, "\(model.engineRetries - retries) retries asked")
            // The return's retry, then (its failure being the first after the return) one more.
            #expect(rig.begins("Offline HQ en→de") == begins + 2, "\(rig.begins("Offline HQ en→de") - begins) retries")
        }
    }

    // MARK: - A cut in the background (ruling R7, final form)

    /// The rule's background cases are Core's (`TranslationBannerRuleTests`); here the model's count
    /// of the snapshot's translations reaches the rule as "more translations than before".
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
            #expect(model.banner == .failed(message: "Translation failed", short: "Translation failed", persistent: false))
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
            model.onBannerChange = { _, new in banners.append(new) }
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
                // The failure was received in the same turn that wrote `.none`; a retry would have been
                // asked (counted) in it.
                await eventually { model.banner == .none }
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
            rig.toBackground(model)
            rig.fetcher.hold = nil
            host.expirations.last?()
            gate.open()
            // No signal: the model handles the cut in its download task, keeps a waiting cut as
            // `.running` (as a running download) and a restart starts in another task; nothing tells the
            // test that the cut has been handled (seam: a probe of the cut rule's waiting set).
            await settle()
            #expect(model.snapshot.downloads[.german] != .failed, "the system's cut shown as a failure")
            #expect(model.snapshot.downloads[.german] != nil)
            #expect(rig.modelFetches.filter { $0.contains("deen") }.count == 1, "started again while away")

            rig.toForeground(model)

            await eventually { model.snapshot.note(0, 1) == .translatedFrom(.german) }
            #expect(model.snapshot.downloads.isEmpty)
            let deen = rig.modelFetches.filter { $0.contains("deen") }
            #expect(deen.count >= 2 && deen.dropFirst().allSatisfy { !$0.hasSuffix(" @0") }, "the download did not resume: \(rig.modelFetches)")
        }
    }

    /// No limit across trips (spec D3): each trip that cuts it again parks it, each return resumes it.
    @Test("a Download and translate cut on two trips to the background in a row resumes after each return")
    func paragraphDownloadCutOnTwoTrips() async throws {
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
            for trip in 1...2 {
                await eventually { deenFetches() == trip && host.expirations.count == expirations + trip }
                rig.toBackground(model)
                host.expirations.last?()
                // No signal: the model handles the cut in its download task, keeps a waiting cut as
                // `.running` (as a running download) and a restart starts in another task; nothing tells the
                // test that the cut has been handled (seam: a probe of the cut rule's waiting set).
                await settle()
                #expect(deenFetches() == trip, "trip \(trip): started again while away")
                #expect(model.snapshot.downloads[.german] != .failed, "trip \(trip): the cut shown as a failure")
                #expect(model.snapshot.downloads[.german] != nil, "trip \(trip): the button left Downloading…")
                rig.toForeground(model)
            }

            await eventually { deenFetches() == 3 }
            rig.fetcher.hold = nil
            gate.open()
            await eventually { model.snapshot.note(0, 1) == .translatedFrom(.german) }
            #expect(model.snapshot.downloads.isEmpty)
            #expect(deenFetches() == 3)
        }
    }

    /// Nothing is downloaded silently: a forget (a target change, a close) drops a cut download that
    /// waits for the return.
    @Test("a Download and translate cut while away, then forgotten, is not started again by the return",
          arguments: [false, true])
    func forgottenCutNotResumed(byClose: Bool) async throws {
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
            rig.toBackground(model)
            host.expirations.last?()
            // No signal: the model handles the cut in its download task, keeps a waiting cut as
            // `.running` (as a running download) and a restart starts in another task; nothing tells the
            // test that the cut has been handled (seam: a probe of the cut rule's waiting set).
            await settle()
            try #require(model.snapshot.downloads[.german] != nil, "precondition: the cut download waits")

            if byClose {
                model.close()
                await model.bookLoaded(Self.germanBook, at: .START)
                model.backgrounded()  // what the view model does on a return in the background
            } else {
                model.setTargetLanguage(.spanish)
            }
            rig.toForeground(model)
            // No signal: a download started by the return would fetch from its own task; the start
            // itself (`downloads` `.running`) is synchronous and checked below, but a cut handled late
            // (see above) could still restart it (seam: a probe of the cut rule's waiting set).
            await settle()

            #expect(deenFetches() == 1, "the forgotten download started again by itself: \(rig.modelFetches)")
            #expect(model.snapshot.downloads[.german] == nil, "\(model.snapshot.downloads)")
            rig.fetcher.hold = nil
            gate.open()
        }
    }

    /// "Away" is the background only (spec D4): a cut reported while the app is inactive (on the way
    /// back, or under a system sheet) starts again at once.
    @Test("a Download and translate cut while the app is only inactive starts again at once")
    func paragraphDownloadCutWhileInactive() async throws {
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
            rig.activity.send(.resignedActive)
            host.expirations.last?()
            // Started again with no return: an inactive app is not away.
            await eventually { deenFetches() == 2 }
            rig.fetcher.hold = nil
            gate.open()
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
            // No signal: a third start would fetch from its own download task, which nothing orders
            // against this check (seam: a count of the downloads the model has started).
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
            // No signal: a follower that ends late ends in its own task, which nothing orders against
            // this check (seam: a count of the followers started, to compare with the ended ones).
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
                live: rig.live, makeTranslation: { rig.model($0, activity: $1) })
            let model = try #require(harness.viewModel.translation)
            let load = Task { await harness.viewModel.load() }
            await eventually { detector.arrived }

            load.cancel()
            detector.gate.open()
            await load.value

            #expect(model.isClosed, "the engine works on for a reader that has gone")
            // The engine shuts down: its snapshots end (they never do while it is open).
            let engine = EngineWatch(model)
            await eventually { engine.ended }
            #expect(engine.ended, "the engine was not shut down")
        }
    }

    /// Leaving while the book loads or after its failure: `ReaderReady`'s `hidden` never runs.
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

            let host = UIHostingController(rootView: ReaderScreenTests.StackHost(stack: stack, live: rig.live) { uri in
                let viewModel = ReaderViewModel(
                    uri: uri, files: bookFiles, parse: parse, preferences: rig.preferences, appearance: rig.live,
                    pictureSizes: PictureSizes(), makeTranslation: { rig.model($0, activity: $1) }, appActivity: FakeAppActivity())
                made = viewModel
                return viewModel
            })
            try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
                @MainActor func isFailed() -> Bool { if case .failed = made?.state { true } else { false } }

                for _ in 0..<100 where !(failed ? isFailed() : hanging.started) { await tree.pump(passes: 20) }
                let model = try #require(made?.translation)
                #expect(!model.isClosed)

                stack.path.removeAll()
                for _ in 0..<100 where !model.isClosed { await tree.pump(passes: 20) }
                #expect(model.isClosed, "the translation outlived the reader")
            }
        }
    }

    // MARK: - Open again after close (D9, D10)

    /// Every snapshot of the engine the model runs now, until that engine shuts down (`ended`).
    @MainActor final class EngineWatch {
        var seen: [TranslationUpdate] = []
        var ended = false

        init(_ model: ReaderTranslationModel) {
            let updates = model.engineUpdates
            Task { [weak self] in
                for await update in updates { self?.seen.append(update) }
                self?.ended = true
            }
        }

        /// Whether any snapshot carried a translation of chapter `c`'s paragraph `p`.
        func translated(_ c: Int, _ p: Int) -> Bool {
            seen.contains { ($0.translations[c]?.indices.contains(p) ?? false) && $0.translations[c]![p] != "" }
        }
    }

    /// A reopen that waits at the book's language detection (`detector.hold`) until `gate` opens.
    fileprivate static func heldReopen(
        _ model: ReaderTranslationModel, _ book: Book, detector: HeldDetector, gate: AsyncGate
    ) async -> Task<Void, Never> {
        detector.hold = gate
        // The open's synchronous start runs now (a second held open finds `arrived` already true).
        let task = Task.immediate { await model.bookLoaded(book, at: .START) }
        await eventually { detector.arrived }
        return task
    }

    @Test("closed, then bookLoaded: the model opens again with a new engine and translates; the closed engine was shut down and got none of the new work")
    func reopenTranslatesWithANewEngine() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(60)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.snapshot.text(0, 4) == "[en-de]c0p4" }
            let old = EngineWatch(model)

            model.close()
            try #require(model.isClosed && model.opens == 1)
            await eventually { old.ended }
            #expect(old.ended, "the closed engine was not shut down")

            await model.bookLoaded(book, at: .START)
            #expect(!model.isClosed)
            #expect(model.opens == 2)
            let new = EngineWatch(model)
            model.visibleRange(Self.at(0, 40), Self.at(0, 44))
            await eventually { model.snapshot.text(0, 40) == "[en-de]c0p40" }
            #expect(model.snapshot.text(0, 40) == "[en-de]c0p40", "the reopened model does not translate")
            #expect(!new.ended, "the new engine is shut down")
            #expect(!old.translated(0, 40), "the closed engine translated work sent after its close")
        }
    }

    @Test("while it reopens: a target choice, a word selection and a jump are kept; a fill and a Retry change nothing; the new engine starts at the jump, in the language chosen")
    func actionsWhileReopening() async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10, 10, 10)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.snapshot.text(0, 4) == "[en-de]c0p4" }
            await settle()
            model.close()
            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await Self.heldReopen(model, book, detector: detector, gate: gate)
            try #require(!model.isClosed && model.opens == 2, "precondition: reopening")
            let asked = rig.bridge.texts.count

            model.setTargetLanguage(.french)
            model.selectWord(chapter: 0, paragraph: 1, utf16Offset: 1)
            model.jumped(to: Self.at(2, 5))
            model.fillChapter()
            model.retry()
            #expect(model.selection != nil, "a word selected while reopening was dropped")

            gate.open()
            await reopen.value
            #expect(model.target == .french, "the target chosen while reopening was lost")
            #expect(model.selection != nil, "the open dropped the selection made while it reopened")
            await eventually { model.snapshot.text(2, 5) == "[en-fr]c2p5" }
            // The engine's first text (the selection's lookup is not the engine's).
            let engineTexts = rig.bridge.texts.dropFirst(asked).filter { $0 != "c0p1" }
            #expect(engineTexts.first == "c2p5", "\(engineTexts)")
        }
    }

    @Test("a jump made while closed is where the new engine starts")
    func jumpWhileClosed() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10, 10, 10)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.snapshot.text(0, 4) == "[en-de]c0p4" }
            await settle()
            model.close()
            model.jumped(to: Self.at(2, 5))
            let asked = rig.bridge.texts.count

            await model.bookLoaded(book, at: .START)
            await eventually { model.snapshot.text(2, 5) == "[en-de]c2p5" }
            #expect(rig.bridge.texts.dropFirst(asked).first == "c2p5", "\(rig.bridge.texts.dropFirst(asked))")
        }
    }

    @Test("closed before its first open had the book, then opened: it starts at the position it is given")
    func firstOpenClosedThenOpened() async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10, 10, 10)
            let model = rig.model()
            let gate = AsyncGate()
            defer { gate.open() }
            let first = await Self.heldReopen(model, book, detector: detector, gate: gate)
            model.close()  // the load cancelled while the language was detected
            gate.open()
            await first.value
            detector.hold = nil

            await model.bookLoaded(book, at: Self.at(2, 5))
            await eventually { model.snapshot.text(2, 5) == "[en-de]c2p5" }
            #expect(rig.bridge.texts.first == "c2p5", "\(rig.bridge.texts)")
        }
    }

    @Test("a paragraph's Download tapped while it reopens is kept and translates the paragraph")
    func downloadWhileReopening() async throws {
        let detector = HeldDetector(book: "en")
        let tail = " — long enough to be told apart from a short reply or a name, by some margin."
        let book = Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "C", paragraphs: ["An English paragraph" + tail, "ger_ Ein Brief" + tail])],
            filePath: "book")
        try await withTranslationRig(detector: detector, preferences: Self.preferences(.french)) { rig in
            let model = await rig.opened(book)
            model.visibleRange(.START, Self.at(0, 1))
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .bergamot) }
            model.close()
            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await Self.heldReopen(model, book, detector: detector, gate: gate)

            model.download(.german)
            await eventually { rig.log.all.contains { $0.hasPrefix("fetch model.deen") } }
            #expect(rig.log.all.contains { $0.hasPrefix("fetch model.deen") }, "the download tapped while reopening was dropped")

            gate.open()
            await reopen.value
            await eventually { model.snapshot.text(0, 1).hasPrefix("[en-fr][de-en]") }
            #expect(model.snapshot.text(0, 1).hasPrefix("[en-fr][de-en]"))
        }
    }

    @Test("close while it reopens: the open never happens, the new engine is shut down, nothing follows")
    func closeWhileReopening() async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 2) == "[en-de]c0p2" }
            await settle()
            model.close()
            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await Self.heldReopen(model, book, detector: detector, gate: gate)
            let engine = EngineWatch(model)
            model.visibleRange(Self.at(0, 6), Self.at(0, 8))
            let asked = rig.bridge.translates

            model.close()
            gate.open()
            await reopen.value
            await model.untilOpened()

            #expect(model.isClosed)
            await eventually { engine.ended }
            #expect(engine.ended, "the reopen's engine was not shut down")
            await eventually { model.configFollowEnded }
            #expect(model.configFollowEnded, "the settings are still followed")
            // The reopen has returned and its engine is shut down: no open was or can be sent.
            #expect(rig.bridge.translates == asked, "a closed reopen translated")
        }
    }

    @Test("closed and opened again while the first reopen still waits: only the newest open happens, on the newest engine")
    func twoReopensInARow() async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            // The stale reopen is given another book (fewer paragraphs): if it opened, that book shows.
            let stale = TranslationBooks.numbered(3)
            let book = TranslationBooks.numbered(10)
            let model = await rig.opened(book)
            model.close()
            let firstGate = AsyncGate()
            defer { firstGate.open() }
            let first = await Self.heldReopen(model, stale, detector: detector, gate: firstGate)
            let firstEngine = EngineWatch(model)
            model.close()
            detector.hold = nil
            await model.bookLoaded(book, at: .START)
            model.visibleRange(Self.at(0, 0), Self.at(0, 6))
            await eventually { model.snapshot.text(0, 6) == "[en-de]c0p6" }

            firstGate.open()
            await first.value  // the stale open has returned: whatever it did is done
            await eventually { firstEngine.ended }
            #expect(model.opens == 3)
            #expect(!model.isClosed)
            #expect(firstEngine.ended, "the first reopen's engine was not shut down")
            #expect(model.paragraphText(0, 6) == "c0p6", "the stale reopen opened its book after the newer one")
            #expect(model.snapshot.text(0, 6) == "[en-de]c0p6")
        }
    }

    @Test("closed while it reopened, then opened again: the aborted open left nothing behind; the closed snapshot is still kept")
    func closeWhileReopeningThenReopen() async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 2) == "[en-de]c0p2" }
            model.close()
            let gate = AsyncGate()
            defer { gate.open() }
            let aborted = await Self.heldReopen(model, book, detector: detector, gate: gate)
            model.close()
            gate.open()
            await aborted.value

            let second = AsyncGate()
            defer { second.open() }
            let reopen = await Self.heldReopen(model, book, detector: detector, gate: second)
            #expect(model.snapshot.text(0, 2) == "[en-de]c0p2", "the aborted open dropped the kept snapshot")
            second.open()
            await reopen.value
        }
    }

    @Test("the fallback strip goes at the close and does not come back from the kept snapshot while it reopens")
    func fallbackStripNotRevivedByReopen() async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(3)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 2) == "[en-de]c0p2" }
            await settle()
            var kept = TranslationUpdate(translations: model.snapshot.translations)
            kept.notice = .fallbackNotice(requested: .system, servedBy: .bergamot, reason: .unsupportedPair)
            model.receive(kept)
            try #require(model.notice != nil, "precondition: the strip shows")
            model.close()
            #expect(model.notice == nil)

            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await Self.heldReopen(model, book, detector: detector, gate: gate)
            #expect(model.notice == nil, "the closed engine's fallback strip came back while reopening")
            gate.open()
            await reopen.value
        }
    }

    @Test("D10: reopened with the same source, target and translator, the closed snapshot stays until the engine opens")
    func snapshotKeptForTheSameLanguages() async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            // Azure has a key but is not in use: clearing it later changes the settings, not the provider.
            let settings = await rig.composition.settings
            await settings.saveKey(.azure, key: "k", secondary: nil)
            await settings.select(.bergamot)
            let book = TranslationBooks.numbered(10)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 2) == "[en-de]c0p2" }
            model.close()
            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await Self.heldReopen(model, book, detector: detector, gate: gate)
            // While the open waits only the reopen's two followers run: the appearance's and the
            // settings'. A marker on each, behind its first value: a split ratio, and Azure's key
            // cleared (the provider in use stays).
            rig.live.update { var a = $0; a.splitRatio = 0.6; return a }
            await settings.clear(.azure)
            await eventually { model.snapshot.splitRatio == 0.6 && model.config?.configs[.azure]?.configured == false }

            #expect(model.snapshot.text(0, 2) == "[en-de]c0p2", "the snapshot went though nothing changed")
            gate.open()
            await reopen.value
        }
    }

    @Test("D10: reopened after the target changed, the closed snapshot goes at once", arguments: [false, true])
    func snapshotClearedForAnotherTarget(source: Bool) async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 2) == "[en-de]c0p2" }
            model.close()
            // Settings changed the target, or the book's language was chosen (as German: the target
            // then goes to English).
            if source { rig.preferences.setSourceLanguage("book", .german) } else { rig.preferences.setTargetLanguage(.french) }
            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await Self.heldReopen(model, book, detector: detector, gate: gate)

            #expect(model.snapshot.text(0, 2) == "", "the old pair's text is still on screen")
            #expect(model.snapshot.target == (source ? .english : .french))
            gate.open()
            await reopen.value
        }
    }

    @Test("D10: reopened after the translator changed, the closed snapshot goes once the settings say so")
    func snapshotClearedForAnotherTranslator() async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 2) == "[en-de]c0p2" }
            model.close()
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await Self.heldReopen(model, book, detector: detector, gate: gate)

            await eventually { model.provider == .deepl }
            #expect(model.provider == .deepl, "the reopened model does not follow the settings")
            #expect(model.snapshot.text(0, 2) == "", "the old translator's text is still on screen")
            gate.open()
            await reopen.value
            await eventually { model.snapshot.text(0, 2) == "[DEEPL] c0p2" }
        }
    }

    // MARK: - Kept rows across a return (2026-12-25 follow-up)

    /// Every snapshot the model publishes, in order.
    @MainActor final class Published {
        var all: [TranslationSnapshot] = []
        /// The translator in use at each publish.
        var providers: [TranslationProvider] = []

        init(_ model: ReaderTranslationModel) {
            model.didPublish = { [weak self, weak model] in
                self?.all.append($0)
                self?.providers.append(model?.provider ?? .bergamot)
            }
        }

        /// Snapshots in which paragraph `p` of chapter `c` showed something else than `text`.
        func showing(_ c: Int, _ p: Int, other text: String) -> [String] {
            all.map { $0.text(c, p) }.filter { $0 != text }
        }
    }

    @Test("a return with the same pair keeps the translated rows on screen: no placeholder before the engine answers")
    func noPlaceholderFlashOnReturn() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(30)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.snapshot.text(0, 4) == "[en-de]c0p4" }
            await settle()
            model.close()
            let published = Published(model)

            await model.bookLoaded(book, at: .START)
            let engine = EngineWatch(model)
            await eventually { (0...4).allSatisfy { engine.translated(0, $0) } }
            // Marker through the new engine and the model's own follower: paragraph 25 was never kept, so
            // its text can only come from a new engine snapshot that reached the model. The engine runs the
            // open's segment (0…4) first, and the follower that brings 25 starts only once the open's reset
            // is answered: every receive for rows 0…4 comes before it.
            model.visibleRange(Self.at(0, 25), Self.at(0, 25))
            await eventually { model.snapshot.text(0, 25) == "[en-de]c0p25" }

            try #require((0...4).allSatisfy { engine.translated(0, $0) }, "precondition: the new engine answered")
            // With nothing to change the model may publish nothing at all; whatever it publishes shows
            // the text, and so does the list's snapshot at the end.
            for p in 0...4 {
                #expect(model.snapshot.text(0, p) == "[en-de]c0p\(p)", "paragraph \(p) at the end")
                #expect(published.showing(0, p, other: "[en-de]c0p\(p)").isEmpty,
                        "paragraph \(p) flashed: \(published.showing(0, p, other: "[en-de]c0p\(p)"))")
            }
        }
    }

    @Test("an engine snapshot that arrives before the open's reset is answered does not take a kept row away")
    func keptRowsSurviveTheResetWindow() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.snapshot.text(0, 4) == "[en-de]c0p4" }
            await settle()
            model.close()
            let published = Published(model)

            await model.bookLoaded(book, at: .START)
            // Same turn: the open's reset is sent, not answered; the model shows nothing of the engine.
            // A snapshot of the first follower that already translates row 0 (the cache answered fast).
            model.receive(TranslationUpdate(translations: [0: ["[en-de]c0p0"]], state: .translating(20)))

            #expect(model.snapshot.text(0, 0) == "[en-de]c0p0", "row 0 shows the placeholder in the reset window")
            #expect(published.showing(0, 0, other: "[en-de]c0p0").isEmpty, "\(published.showing(0, 0, other: "[en-de]c0p0"))")
        }
    }

    /// A model whose chapter 0 showed paragraphs 0…2 translated (or `atClose`, put in through the
    /// model's own `receive`, the engine idle) when it closed, with the list moved to chapter 2 while
    /// it was closed: the reopened engine works only there and never answers for chapter 0 (checked).
    private static func reopenedFarAway(
        _ rig: TranslationRig, atClose: TranslationUpdate? = nil, target: Language = .german
    ) async throws -> ReaderTranslationModel {
        let book = TranslationBooks.numbered(10, 10, 30)
        let pair = "[en-\(target.code)]"
        let model = await rig.opened(book)
        model.visibleRange(Self.at(0, 0), Self.at(0, 2))
        await eventually { model.snapshot.text(0, 2) == "\(pair)c0p2" }
        await settle()
        if let atClose { model.receive(atClose) }
        model.close()
        model.visibleRange(Self.at(2, 20), Self.at(2, 22))
        await model.bookLoaded(book, at: .START)
        let engine = EngineWatch(model)
        await eventually { model.snapshot.text(2, 22) == "\(pair)c2p22" }
        // No signal: the engine's look-ahead and look-behind run under an idle banner; nothing says it
        // has planned its last segment (seam: the engine's running segments). Chapter 0 lies outside
        // its window by construction.
        await settle()
        try #require(model.snapshot.text(2, 22) == "\(pair)c2p22", "precondition: the new engine translates chapter 2")
        try #require(!(0..<10).contains { engine.translated(0, $0) }, "precondition: the new engine never reached chapter 0")
        return model
    }

    @Test("a chapter with kept rows keeps its storage from one snapshot to the next while nothing in it changes")
    func keptChapterKeepsStorage() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = try await Self.reopenedFarAway(rig)
            let first = try #require(model.snapshot.translations[0])
            try #require(model.snapshot.text(0, 0) == "[en-de]c0p0", "precondition: kept")

            model.jumped(to: Self.at(2, 2))
            await eventually { model.snapshot.text(2, 2) == "[en-de]c2p2" }

            let after = try #require(model.snapshot.translations[0])
            #expect(TranslationSnapshot.sameStorage(first, after))
        }
    }

    @Test("a row kept across the return stays while the new engine has said nothing for it")
    func keptRowsStayUntilAnswered() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = try await Self.reopenedFarAway(rig)
            for p in 0...2 { #expect(model.snapshot.text(0, p) == "[en-de]c0p\(p)", "paragraph \(p)") }
            #expect(model.snapshot.column(0, 0, original: "c0p0") == .text("[en-de]c0p0", note: nil, download: nil))
            #expect(model.banner == .none, "the kept rows touched the banner")
        }
    }

    @Test("a failure from the new engine replaces every kept row, for good",
          arguments: [TranslationState.transientError("Translation failed"),
                      .error(message: "DeepL API key isn't set", persistent: true, short: "x")])
    func failureReplacesKeptRows(failure: TranslationState) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = try await Self.reopenedFarAway(rig)
            try #require(model.snapshot.text(0, 0) == "[en-de]c0p0", "precondition: kept")

            model.receive(TranslationUpdate(state: failure))
            #expect(Self.failed(model.banner) != nil, "the failure does not show")
            for p in 0...2 { #expect(model.snapshot.text(0, p) == "", "paragraph \(p) hides the failure") }
            model.receive(TranslationUpdate())
            for p in 0...2 { #expect(model.snapshot.text(0, p) == "", "paragraph \(p) came back after the failure") }
        }
    }

    @Test("a note or another translation from the new engine replaces that row's kept text, for good; the others stay")
    func answerReplacesThatKeptRow() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = try await Self.reopenedFarAway(rig)
            try #require(model.snapshot.text(0, 0) == "[en-de]c0p0", "precondition: kept")

            model.receive(TranslationUpdate(
                translations: [0: ["Y0", "", "T2"]], notes: [0: [1: .original("fr"), 2: .translatedFrom(.french)]]))
            #expect(model.snapshot.text(0, 0) == "Y0", "another translation did not replace the kept one")
            #expect(model.snapshot.note(0, 1) == .original("fr"))
            #expect(model.snapshot.column(0, 1, original: "c0p1") == .text("c0p1", note: .original("fr"), download: nil))
            #expect(model.snapshot.text(0, 2) == "T2")
            #expect(model.snapshot.note(0, 2) == .translatedFrom(.french))

            // The engine has answered for them: an empty state shows their placeholder, not the kept text.
            model.receive(TranslationUpdate())
            for p in 0...2 {
                #expect(model.snapshot.column(0, p, original: "c0p\(p)") == .placeholder, "paragraph \(p)")
            }
        }
    }

    @Test("rows that showed a final state at the close are kept with their notes (shown as they are too); placeholder rows show it")
    func finalRowsKept() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let atClose = TranslationUpdate(
                translations: [0: ["a0", "a1", "a2", "", "", ""]],
                notes: [0: [1: .translatedFrom(.french), 4: .needsModel(.german, .bergamot), 5: .original("fr")]])
            let model = try await Self.reopenedFarAway(rig, atClose: atClose)

            #expect(model.snapshot.text(0, 0) == "a0")
            #expect(model.snapshot.column(0, 1, original: "c0p1") == .text("a1", note: .translatedFrom(.french), download: nil))
            #expect(model.snapshot.column(0, 3, original: "c0p3") == .placeholder, "an untranslated row was kept")
            #expect(model.snapshot.column(0, 4, original: "c0p4") == .text("c0p4", note: .needsModel(.german, .bergamot), download: nil),
                    "a row with its download button flashed")
            #expect(model.snapshot.column(0, 5, original: "c0p5") == .text("c0p5", note: .original("fr"), download: nil),
                    "a row shown as it is flashed")

            // The engine's note gives way like a text does.
            model.receive(TranslationUpdate(notes: [0: [5: .translatedFrom(.french)]]))
            #expect(model.snapshot.note(0, 5) == .translatedFrom(.french))
        }
    }

    @Test("a kept download button downloads for the engine its note names, as the real one does")
    func keptDownloadButtonActsAsTheRealOne() async throws {
        try await withTranslationRig(preferences: Self.preferences(.french)) { rig in
            // A note for System while the reader uses Offline HQ: the tap must go to System's sheet.
            let atClose = TranslationUpdate(
                translations: [0: ["a0", "", ""]], notes: [0: [1: .needsModel(.german, .system)]])
            let model = try await Self.reopenedFarAway(rig, atClose: atClose, target: .french)
            try #require(model.snapshot.note(0, 1) == .needsModel(.german, .system), "precondition: the button is kept")
            try #require(model.provider == .bergamot)

            model.download(.german)
            #expect(model.systemDownloadRequest == SystemDownloadRequest(source: .german, target: .french),
                    "the kept button downloaded for another engine")
            #expect(!rig.log.all.contains { $0.hasPrefix("fetch model.deen") }, "an Offline HQ pack was fetched")
        }
    }

    @Test("a language change after the reopen drops the rows the engine never reached")
    func resetAfterReopenDropsFarRows() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = try await Self.reopenedFarAway(rig)
            try #require(model.snapshot.text(0, 0) == "[en-de]c0p0", "precondition: kept")

            model.setTargetLanguage(.french)
            // The kept rows go in the change's own call; this waits for the reset's answer to show.
            await eventually { model.snapshot.text(2, 22) == "[en-fr]c2p22" }

            for p in 0...2 {
                #expect(model.snapshot.column(0, p, original: "c0p\(p)") == .placeholder, "paragraph \(p) kept under another target")
            }
        }
    }

    @Test("a second close and return keeps what the second close showed, nothing of the first")
    func secondReturnKeepsTheSecondClose() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = try await Self.reopenedFarAway(rig)
            let book = TranslationBooks.numbered(10, 10, 30)
            model.receive(TranslationUpdate(translations: [0: ["X0", "", ""]], notes: [0: [1: .original("fr")]]))
            try #require(model.snapshot.text(0, 2) == "[en-de]c0p2", "precondition: paragraph 2 still kept")

            model.close()
            await model.bookLoaded(book, at: .START)
            // What is kept is decided at the close; this waits for the reopen's reset to be answered.
            await eventually { model.snapshot.text(2, 22) == "[en-de]c2p22" }

            #expect(model.snapshot.text(0, 0) == "X0", "what the second close showed was not kept")
            #expect(model.snapshot.column(0, 1, original: "c0p1") == .text("c0p1", note: .original("fr"), download: nil),
                    "the first close's text came back")
            #expect(model.snapshot.text(0, 2) == "[en-de]c0p2", "a row the second close showed was not kept")
        }
    }

    @Test("a language, translator or key change while it reopens drops the kept rows", arguments: ["target", "source", "translator", "key"])
    func resetWhileReopeningDropsKeptRows(change: String) async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10, 10, 30)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 2) == "[en-de]c0p2" }
            await settle()
            model.close()
            model.visibleRange(Self.at(2, 20), Self.at(2, 22))
            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await Self.heldReopen(model, book, detector: detector, gate: gate)
            try #require(model.snapshot.text(0, 0) == "[en-de]c0p0", "precondition: the snapshot is kept while it reopens")

            switch change {
            case "target": model.setTargetLanguage(.french)
            case "source": model.setSourceLanguage(.german)
            case "translator":
                await model.configureProvider(.deepl, key: "k", secondary: nil)
                await eventually { model.provider == .deepl }
            default: await model.configureProvider(.bergamot, key: nil, secondary: nil)  // the same, its key saved again
            }
            // The reset has been sent: from here on nothing kept may show.
            let published = Published(model)
            gate.open()
            await reopen.value
            // The kept rows went in the change's reset; this waits for the open's answer to show.
            await eventually { model.snapshot.text(2, 22) != "" }

            for p in 0...2 {
                #expect(model.snapshot.column(0, p, original: "c0p\(p)") == .placeholder, "paragraph \(p) kept after the \(change) change")
            }
            try #require(!published.all.isEmpty, "precondition: the open published")
            #expect(!published.all.contains { $0.text(0, 0) == "[en-de]c0p0" }, "the kept text showed after the \(change) change")
        }
    }

    @Test("a return after the target or the translator changed shows no kept text at any time after the change is known", arguments: ["target", "translator"])
    func noKeptTextAfterAChangedPair(change: String) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(10)
            let model = await rig.opened(book)
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 2) == "[en-de]c0p2" }
            await settle()
            model.close()
            if change == "target" {
                rig.preferences.setTargetLanguage(.french)
            } else {
                await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            }
            let published = Published(model)

            await model.bookLoaded(book, at: .START)
            let expected = change == "target" ? "[en-fr]c0p2" : "[DEEPL] c0p2"
            // The old pair's rows went when the change was known (the reopen, or the settings' value);
            // this waits for the new pair's text.
            await eventually { model.snapshot.text(0, 2) == expected }

            try #require(model.snapshot.text(0, 2) == expected, "precondition: the new pair translates")
            // The target is known when the return begins: never shown. The translator once the
            // settings' first value has arrived (before that the kept snapshot may show, D10).
            let after = zip(published.all, published.providers).filter { change == "target" || $0.1 == .deepl }.map(\.0)
            try #require(!after.isEmpty, "precondition: snapshots after the change")
            #expect(!after.contains { $0.text(0, 2).hasPrefix("[en-de]") }, "the old pair's text was shown")
        }
    }

    @Test("the banner rule is fresh after a reopen: the background before the close is forgotten; a background told at the reopen's start is heard")
    func ruleFreshAfterReopen() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let book = TranslationBooks.numbered(3)
            let failure = TranslationState.transientError("Translation failed")
            let model = await rig.opened(book)
            model.backgrounded()
            model.close()
            await model.bookLoaded(book, at: .START)
            model.receive(TranslationUpdate(state: failure))
            #expect(Self.failed(model.banner) == "Translation failed", "the earlier life's background flag hid the failure")

            model.close()
            let reopen = Task.immediate { await model.bookLoaded(book, at: .START) }
            model.backgrounded()  // what the view model does on a return in the background
            await reopen.value
            model.receive(TranslationUpdate(state: failure))
            #expect(model.banner == .none, "a background told at the reopen's start was lost")
        }
    }

    @Test("a download cancelled at the close is not resumed by the reopen, nor by the return to the foreground")
    func cancelledDownloadNotResumed() async throws {
        let tail = " — long enough to be told apart from a short reply or a name, by some margin."
        let book = Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "C", paragraphs: ["An English paragraph" + tail, "ger_ Ein Brief" + tail])],
            filePath: "book")
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: Self.preferences(.french)) { rig in
            let model = await rig.opened(book)
            model.visibleRange(.START, Self.at(0, 1))
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .bergamot) }
            let gate = AsyncGate()
            rig.fetcher.hold = gate
            model.download(.german)
            await eventually { rig.log.all.contains { $0.hasPrefix("chunk model.deen") } }
            @MainActor func deenFetches() -> Int { rig.modelFetches.filter { $0.contains("deen") }.count }
            let fetches = deenFetches()

            model.close()
            rig.fetcher.hold = nil
            gate.open()
            await model.bookLoaded(book, at: .START)
            model.backgrounded()
            model.foregrounded()
            // A start by the return is made in `foregrounded` itself (`downloads` turns `.running` in
            // the call).
            #expect(model.snapshot.downloads[.german] == nil, "the return started the cancelled download")
            // No signal: the close only asks the download's job to stop; the job ends later in its own
            // task, where a cancel taken for a cut or a failure would show (seam: the model's download
            // jobs, or a count of those that ended).
            await settle()

            #expect(deenFetches() == fetches, "the cancelled download started again by itself")
            #expect(model.snapshot.downloads[.german] == nil, "the cancelled download still shows: \(model.snapshot.downloads)")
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

/// The reader follows the translator chosen (Plan 2C Task 7): Kotlin `ReaderViewModelTest`'s
/// translator cases over the real settings, the online engines' debug transport ("[DEEPL] c0p0")
/// and the debug System engine (English, German, Russian; nothing installed until a test says so).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReaderTranslatorTests {
    private typealias Banner = ReaderTranslationModel.Banner

    private static func preferences(_ target: Language = .german) -> FakeReadingPreferences {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(target)
        return preferences
    }

    private static func at(_ chapter: Int, _ paragraph: Int) -> ReadingPosition {
        ReadingPosition(chapter: chapter, paragraph: paragraph)
    }

    /// `(0...4)` of chapter 0 all read `prefix` + "c0p<n>".
    private static func screen(_ model: ReaderTranslationModel, _ prefix: String, _ range: ClosedRange<Int> = 0...4) -> Bool {
        range.allSatisfy { model.snapshot.text(0, $0) == "\(prefix)c0p\($0)" }
    }

    private static let enDeNeedsDownload = Banner.needsDownload(
        message: "System translation needs the English and German languages — tap Download")
    private static let deeplNotSet = Banner.failed(
        message: "DeepL API key isn't set — tap Switch translator to add it", short: "DeepL API key isn't set",
        persistent: true)
    private static let needsEnDe = TranslationState.needsDownload(source: .english, target: .german, provider: .system)

    // MARK: - Kotlin ReaderViewModelTest

    /// DeepL is current and on screen with a stale key. Saving a new one must re-plan the screen only
    /// once it is stored; the cache is emptied first, so a re-plan is a request DeepL sees.
    @Test("saving a key retranslates the screen only after the key is stored")
    func savingAKeyRetranslatesOnlyAfterStored() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let base = await rig.composition.settings
            await base.saveKey(.deepl, key: "old", secondary: nil)
            let settings = HeldSettings(base)
            let model = await rig.opened(TranslationBooks.numbered(20), settings: settings)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { Self.screen(model, "[DEEPL] ") }
            await eventually { model.snapshot.text(0, 12) == "[DEEPL] c0p12" }  // the look-ahead too
            await settle(.milliseconds(100))
            await rig.composition.cache.clearAll()
            @MainActor func counts() -> [Int] {
                let sent = rig.transport.deeplRequests
                return (0...4).map { p in sent.count { $0.text == "c0p\(p)" } }
            }
            let before = counts()
            #expect(before == [1, 1, 1, 1, 1], "precondition")
            let sentBefore = rig.transport.deeplRequests.count
            let gate = AsyncGate()
            settings.gate = gate

            let save = Task { await model.configureProvider(.deepl, key: "k", secondary: nil) }
            // The save has reached the held write: whatever the model sends before the key is stored is
            // in its one engine call queue by now. Marker behind it on that queue: paragraph 19 (past the
            // look-ahead; the cache is empty). Calls reach the engine in order and a viewport cancels no
            // segment, so the 0…4 segment of an invalidate sent before the marker asks DeepL before 19.
            await eventually { settings.arrivals == 1 }
            model.visibleRange(Self.at(0, 19), Self.at(0, 19))
            await eventually { model.snapshot.text(0, 19) == "[DEEPL] c0p19" }
            #expect(counts() == before, "re-requested with DeepL before the key was stored")
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))  // the screen again (translated: no work)

            gate.open()
            await save.value
            await eventually { zip(counts(), before).allSatisfy { $0 > $1 } }
            // Every request after the save went with the stored key, except the marker's own (19 and its
            // look-behind 15…18, sent before the save with the old one, and never asked again).
            let marker = Set((15...19).map { "c0p\($0)" })
            #expect(rig.transport.deeplRequests.dropFirst(sentBefore).filter { !marker.contains($0.text) }.allSatisfy { $0.key == "k" })
            #expect(model.snapshot.text(0, 0) == "[DEEPL] c0p0")
        }
    }

    /// Quick Translate is current; DeepL has a stale key. Nothing may reach DeepL until the save (key,
    /// then selection) has returned: a re-plan before it would send the stale key.
    @Test("saving a key for a new provider sends nothing to it until the key is stored")
    func savingAKeyForANewProviderSendsNothingUntilStored() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let base = await rig.composition.settings
            await base.saveKey(.deepl, key: "old", secondary: nil)
            await base.select(.quickTranslate)
            let settings = HeldSettings(base)
            let model = await rig.opened(TranslationBooks.numbered(20), settings: settings)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { Self.screen(model, "[QUICK_TRANSLATE] ") }
            let gate = AsyncGate()
            settings.gate = gate

            let save = Task { await model.configureProvider(.deepl, key: "k", secondary: nil) }
            // The save has reached the held write; marker behind it on the model's engine call queue:
            // paragraph 19 (past the look-ahead), translated by whichever provider the engine runs. A
            // switch to DeepL sent before it would have translated it, or the screen, with DeepL.
            await eventually { settings.arrivals == 1 }
            model.visibleRange(Self.at(0, 19), Self.at(0, 19))
            await eventually { model.snapshot.text(0, 19) != "" }
            #expect(rig.transport.deeplRequests.isEmpty, "sent to DeepL before its key was stored")
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))  // the screen again (translated: no work)

            gate.open()
            await save.value
            await eventually { Self.screen(model, "[DEEPL] ") }
            #expect(rig.transport.deeplRequests.allSatisfy { $0.key == "k" })
        }
    }

    /// Kotlin: "… switches to ML Kit and retranslates". iOS keeps no stored choice when the current
    /// key is cleared ("Differs" 8): Offline HQ serves.
    @Test("clearing the current provider's key switches to Offline HQ and retranslates")
    func clearingTheCurrentKeySwitchesToOfflineHQ() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let model = await rig.opened(TranslationBooks.numbered(20))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { Self.screen(model, "[DEEPL] ") }

            await model.clearProvider(.deepl)

            await eventually { model.provider == .bergamot }
            await eventually { Self.screen(model, "[en-de]") }
        }
    }

    @Test("selecting a provider reaches the engine")
    func selectingAProviderReachesTheEngine() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let base = await rig.composition.settings
            await base.saveKey(.azure, key: "k", secondary: nil)
            await base.select(.quickTranslate)
            let model = await rig.opened(TranslationBooks.numbered(20))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { Self.screen(model, "[QUICK_TRANSLATE] ") }

            await model.selectProvider(.azure)

            await eventually { Self.screen(model, "[AZURE] ") }
            #expect(model.provider == .azure)
        }
    }

    /// Kotlin `ReaderViewModelTest` "whole-chapter reaches the engine" (left out of 2B: no key
    /// provider then). The look-ahead alone ends at paragraph 10.
    @Test("whole-chapter reaches the engine")
    func wholeChapterReachesTheEngine() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.saveKey(.deepl, key: "k", secondary: nil)
            let model = await rig.opened(TranslationBooks.numbered(30))
            model.visibleRange(Self.at(0, 0), Self.at(0, 2))
            await eventually { model.snapshot.text(0, 10) == "[DEEPL] c0p10" }

            model.fillChapter()

            await eventually { Self.screen(model, "[DEEPL] ", 0...29) }
        }
    }

    /// Offline HQ is the model's provider only until the settings' first value: a book never starts
    /// with it (a pack download nobody chose) while the settings are still being read.
    @Test("the book opens with the chosen translator once the settings are read, never with Offline HQ before")
    func bookWaitsForTheSettings() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let base = await rig.composition.settings
            await base.saveKey(.deepl, key: "k", secondary: nil)
            let settings = HeldSettings(base)
            let gate = AsyncGate()
            settings.updatesGate = gate
            let model = rig.model(settings: settings)
            #expect(model.provider == .bergamot)

            let load = Task { await model.bookLoaded(TranslationBooks.numbered(5), at: .START) }
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            // No signal: nothing tells the test that the open is waiting for the settings' first value
            // (the language detection before it runs off the main actor), and an engine opened by
            // mistake would start its download later (seam: where an open waits, as a probe).
            await settle()
            #expect(rig.log.all.isEmpty, "Offline HQ started before the settings were read: \(rig.log.all)")
            #expect(model.config == nil)

            gate.open()
            await load.value
            #expect(model.provider == .deepl)
            await eventually { Self.screen(model, "[DEEPL] ") }
            #expect(rig.log.all.isEmpty)
        }
    }

    // MARK: - The provider changes under running work (Review Focus 2)

    @Test("a provider picked mid-segment: nothing the old provider translated is shown afterwards")
    func providerPickedMidSegment() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let base = await rig.composition.settings
            await base.saveKey(.azure, key: "k", secondary: nil)
            await base.select(.quickTranslate)
            let model = await rig.opened(TranslationBooks.numbered(20))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.snapshot.text(0, 12) == "[QUICK_TRANSLATE] c0p12" }
            await settle(.milliseconds(100))
            let gate = AsyncGate()
            rig.transport.hold("translate.googleapis.com", at: gate)
            model.visibleRange(Self.at(0, 15), Self.at(0, 19))
            await eventually { rig.transport.sent.contains { $0.url?.query()?.contains("q=c0p15") == true } }
            var seen: [TranslationSnapshot] = []
            model.didPublish = { seen.append($0) }
            // What the list shows in the turn the new provider is taken, before the engine answers.
            var atSwitch: [(shown: TranslationSnapshot, lastPublished: TranslationSnapshot?)] = []
            model.didChangeProvider = { [weak model] _ in if let model { atSwitch.append((model.snapshot, seen.last)) } }

            await model.selectProvider(.azure)
            await eventually { model.provider == .azure }
            #expect(atSwitch.count == 1)
            #expect(atSwitch.allSatisfy { $0.shown.translations.isEmpty }, "the old provider's text shown with the new one")
            #expect(atSwitch.allSatisfy { $0.lastPublished?.translations.isEmpty == true },
                    "the switch published no emptied snapshot")
            gate.open()  // Quick Translate's answer for c0p15 arrives late

            await eventually { Self.screen(model, "[AZURE] ", 15...19) }
            // No signal: the late answer is the cancelled Quick Translate segment's, a task the engine
            // no longer tracks; nothing orders what it hands the engine against this check (seam: the
            // engine's count of segment tasks still running).
            await settle(.milliseconds(100))
            let leaked = (seen + [model.snapshot]).flatMap { $0.translations.values.flatMap { $0 } }
                .filter { $0.hasPrefix("[QUICK_TRANSLATE]") }
            #expect(leaked.isEmpty, "the old provider's text after the change: \(Set(leaked))")
        }
    }

    @Test("System falling back says who really answered; the notice lives until the next discard")
    func systemFallbackNotice() async throws {
        try await withTranslationRig(preferences: Self.preferences(.french)) { rig in
            await rig.composition.settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(5))
            #expect(model.provider == .system)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))

            await eventually { Self.screen(model, "[en-fr]") }
            let fallback = "System (Apple) doesn't support EN→FR — translated by Offline HQ"
            #expect(model.notice == fallback)

            // Another translator: the notice goes in the turn the switch is taken.
            var noticeAtSwitch: [String?] = []
            model.didChangeProvider = { [weak model] _ in noticeAtSwitch.append(model?.notice) }
            await model.selectProvider(.quickTranslate)
            await eventually { model.provider == .quickTranslate }
            #expect(noticeAtSwitch == [nil], "the old provider's notice outlived the switch")
            await eventually { Self.screen(model, "[QUICK_TRANSLATE] ") }
            #expect(model.notice == nil)
            model.didChangeProvider = nil
            await model.selectProvider(.system)
            await eventually { model.notice == fallback }

            model.setTargetLanguage(.german)  // a pair System takes: its notice goes with the old text
            #expect(model.notice == nil, "the old pair's notice outlived the change")
            // The needs-download banner comes from the engine's states after the reset; a notice the
            // reset failed to drop would be in them.
            await eventually { model.banner == Self.enDeNeedsDownload }
            #expect(model.notice == nil)
        }
    }

    @Test("the fallback notice, for both reasons, verbatim with the codes upper-cased")
    func fallbackNoticeText() {
        #expect(ReaderTranslationModel.fallbackNoticeText(
            requested: .deepl, servedBy: .bergamot, reason: .unsupportedPair, source: .english, target: .hindi)
            == "DeepL doesn't support EN→HI — translated by Offline HQ")
        #expect(ReaderTranslationModel.fallbackNoticeText(
            requested: .system, servedBy: .bergamot, reason: .engineUnavailable, source: .english, target: .german)
            == "System (Apple) isn't available on this device — translated by Offline HQ")
    }

    // MARK: - Not configured, System's languages

    @Test("a key provider without its key: the persistent banner with its short text; Retry gives it again, nothing is translated")
    func notConfiguredProvider() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.select(.deepl)
            let model = await rig.opened(TranslationBooks.numbered(5))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.banner == Self.deeplNotSet }
            model.visibleRange(Self.at(0, 1), Self.at(0, 4))  // a scroll does not clear it
            // No signal: the engine is stopped by the persistent failure, so no marker sent after the
            // scroll has an effect, and a relaunch would end in an equal state the snapshots do not
            // repeat (seam: a count of the segments the engine has launched).
            await settle(.milliseconds(100))
            #expect(model.banner == Self.deeplNotSet)

            var writes: [Banner] = []
            model.onBannerChange = { _, new in writes.append(new) }
            model.retry()

            // The relaunch's end: the rule writes the same failure once more (Retry makes the next state
            // count); anything the relaunch showed or sent comes before that write.
            await eventually { !writes.isEmpty }
            #expect(writes == [Self.deeplNotSet], "\(writes)")
            #expect(model.banner == Self.deeplNotSet)
            #expect(model.snapshot.translations.values.allSatisfy { $0.allSatisfy(\.isEmpty) })
            #expect(rig.transport.sent.isEmpty)
        }
    }

    /// Final review M3: a reset (a target A → B → A, System → another → System) clears the banner's
    /// pair, and the new subscription's first value can already be the same `.needsDownload` as the
    /// last one seen (the engine checked before the model followed it). That value must still ask
    /// the system about its pair, which gives the banner its pair back; else Download does nothing.
    @Test("after a reset, the same needs-download state as before asks about its pair again")
    func resetThenTheSameNeedsDownload() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let model = rig.model()
            model.receive(TranslationUpdate(state: Self.needsEnDe))
            await eventually { model.banner == Self.enDeNeedsDownload }
            let statuses = rig.system.statusCalls(.english, .german)

            model.setTargetLanguage(.french)  // a reset: the banner's pair is forgotten
            model.receive(TranslationUpdate(state: Self.needsEnDe))  // the same state, first after it

            await eventually { rig.system.statusCalls(.english, .german) == statuses + 1 }
        }
    }

    @Test("System without its languages: the needs-download banner; the sheet done and the pair installed, the book translates with no second tap")
    func systemNeedsDownloadThenInstalled() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(5))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.banner == Self.enDeNeedsDownload }
            #expect(model.snapshot.translations.values.allSatisfy { $0.allSatisfy(\.isEmpty) })

            model.downloadSystemLanguages()
            #expect(model.systemDownloadRequest == SystemDownloadRequest(source: .english, target: .german))
            rig.system.downloads.markInstalled(source: .english, target: .german)  // iOS's sheet
            await model.systemDownloadFinished(.english, .german)

            #expect(model.systemDownloadRequest == nil)
            await eventually { Self.screen(model, "[SYSTEM] ") }
            await eventually { model.banner == .none }
        }
    }

    private static let enDeWaiting = Banner.needsDownload(
        message: "The English and German languages aren't downloaded yet. If iOS is downloading them, "
            + "translation starts by itself when they are ready; if not, tap Download.", waiting: true)

    /// System chosen, its en→de card shown, iOS's sheet closed with the languages still missing.
    private static func waiting(_ rig: TranslationRig, _ clock: TestClock) async -> ReaderTranslationModel {
        await rig.composition.settings.select(.system)
        let model = await rig.opened(TranslationBooks.numbered(5), clock: clock)
        model.visibleRange(at(0, 0), at(0, 4))
        await eventually { model.banner == enDeNeedsDownload }
        model.downloadSystemLanguages()
        await model.systemDownloadFinished(.english, .german)
        return model
    }

    @Test("the sheet done with the languages still missing: the banner says so, the system is asked every 5 s, and the book translates once they are here")
    func systemDownloadGoesOn() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let clock = TestClock()
            let model = await Self.waiting(rig, clock)
            #expect(model.systemDownloadRequest == nil)
            #expect(model.banner == Self.enDeWaiting)
            let retries = model.engineRetries

            for _ in 0..<3 {
                await eventually { clock.sleeperCount == 1 }
                let statuses = rig.system.statusCalls(.english, .german)
                clock.advance(by: .milliseconds(4999))
                #expect(clock.sleeperCount == 1, "asked before 5 s")
                clock.advance(by: .milliseconds(1))
                await eventually { rig.system.statusCalls(.english, .german) == statuses + 1 }
            }
            #expect(model.banner == Self.enDeWaiting)
            #expect(model.engineRetries == retries, "the engine asked while the languages are missing")
            #expect(model.systemDownloadRequest == nil, "a download without a tap")

            rig.system.downloads.markInstalled(source: .english, target: .german)
            await eventually { clock.sleeperCount == 1 }
            clock.advance(by: .seconds(5))
            await eventually { Self.screen(model, "[SYSTEM] ") }
            await eventually { model.banner == .none }
            #expect(clock.sleeperCount == 0, "the wait outlived its pair")
        }
    }

    @Test("no wait survives the close, a change of language or of translator", arguments: ["close", "target", "provider"])
    func systemWaitEnds(change: String) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let clock = TestClock()
            let model = await Self.waiting(rig, clock)
            await eventually { clock.sleeperCount == 1 }
            #expect(clock.sleeperCount == 1, "precondition: a wait")
            let statuses = rig.system.statusCalls(.english, .german)

            switch change {
            case "close": model.close()
            case "target": model.setTargetLanguage(.russian)
            default:
                await model.selectProvider(.quickTranslate)
                await eventually { model.provider == .quickTranslate }
            }

            await eventually { clock.sleeperCount == 0 }
            #expect(clock.sleeperCount == 0, "the wait goes on after: \(change)")
            clock.advance(by: .seconds(60))
            #expect(rig.system.statusCalls(.english, .german) == statuses)
        }
    }

    @Test("the wait stops while the app is not active; the return asks at once")
    func systemWaitPauses() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let clock = TestClock()
            let model = await Self.waiting(rig, clock)
            await eventually { clock.sleeperCount == 1 }
            #expect(clock.sleeperCount == 1, "precondition: a wait")
            let statuses = rig.system.statusCalls(.english, .german)

            model.resignedActive()
            await eventually { clock.sleeperCount == 0 }
            #expect(clock.sleeperCount == 0)

            rig.system.downloads.markInstalled(source: .english, target: .german)
            model.foregrounded()
            await eventually { rig.system.statusCalls(.english, .german) > statuses }
            await eventually { Self.screen(model, "[SYSTEM] ") }
            #expect(Self.screen(model, "[SYSTEM] "), "the return waited for the interval")
        }
    }

    @Test("Download again while waiting: nothing is asked under iOS's sheet; its close starts the wait again")
    func systemWaitHoldsUnderTheSheet() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let clock = TestClock()
            let model = await Self.waiting(rig, clock)
            await eventually { clock.sleeperCount == 1 }
            let statuses = rig.system.statusCalls(.english, .german)

            model.downloadSystemLanguages()
            #expect(model.systemDownloadRequest == SystemDownloadRequest(source: .english, target: .german))
            await eventually { clock.sleeperCount == 0 }
            #expect(clock.sleeperCount == 0, "a wait goes on under the sheet")
            #expect(rig.system.statusCalls(.english, .german) == statuses)

            await model.systemDownloadFinished(.english, .german)
            await eventually { clock.sleeperCount == 1 }
            #expect(clock.sleeperCount == 1)
            #expect(model.banner == Self.enDeWaiting)
        }
    }

    @Test("a sheet for a language left meanwhile starts no wait")
    func systemSheetOfAnotherTarget() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let clock = TestClock()
            await rig.composition.settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(5), clock: clock)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.banner == Self.enDeNeedsDownload }
            model.downloadSystemLanguages()
            model.setTargetLanguage(.russian)

            await model.systemDownloadFinished(.english, .german)
            let statuses = rig.system.statusCalls(.english, .german)

            // The marker: a wait for the new pair asks about every pair waited for, in the order they came.
            await model.systemDownloadFinished(.english, .russian)
            await eventually { clock.sleeperCount == 1 }
            let marker = rig.system.statusCalls(.english, .russian)
            clock.advance(by: .seconds(5))
            await eventually { rig.system.statusCalls(.english, .russian) > marker }
            #expect(rig.system.statusCalls(.english, .russian) > marker)
            #expect(rig.system.statusCalls(.english, .german) == statuses, "the pair left is waited for")
        }
    }

    /// Review I-1, 2026-12-31: a download approved before a look at the Library never started the
    /// translation by itself.
    @Test("closed while waiting (a tab switch), then opened again: nothing is asked in between; the banner still says waiting, and the book translates by itself")
    func systemWaitOverATabSwitch() async throws {
        let detector = HeldDetector()
        try await withTranslationRig(detector: detector, preferences: Self.preferences()) { rig in
            let clock = TestClock()
            let book = TranslationBooks.numbered(5)
            let model = await Self.waiting(rig, clock)
            await eventually { clock.sleeperCount == 1 }
            model.close()
            await eventually { clock.sleeperCount == 0 }
            #expect(clock.sleeperCount == 0)
            let statuses = rig.system.statusCalls(.english, .german)
            clock.advance(by: .seconds(60))

            // A return left again before the book opened changes nothing.
            let gate = AsyncGate()
            defer { gate.open() }
            let aborted = await ReaderTranslationModelTests.heldReopen(model, book, detector: detector, gate: gate)
            model.close()
            gate.open()
            await aborted.value
            detector.hold = nil
            #expect(rig.system.statusCalls(.english, .german) == statuses, "asked while the reader is hidden")

            await model.bookLoaded(book, at: .START)
            await eventually { model.banner == Self.enDeWaiting }
            #expect(model.banner == Self.enDeWaiting)
            await eventually { clock.sleeperCount == 1 }
            #expect(clock.sleeperCount == 1, "the wait did not go on")
            #expect(model.systemDownloadRequest == nil, "a download without a tap")

            rig.system.downloads.markInstalled(source: .english, target: .german)
            clock.advance(by: .seconds(5))
            await eventually { Self.screen(model, "[SYSTEM] ") }
            #expect(Self.screen(model, "[SYSTEM] "))
        }
    }

    @Test("opened again with another target or translator: the pairs waited for are forgotten", arguments: ["target", "provider"])
    func systemWaitForgottenByAChangeWhileClosed(change: String) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let clock = TestClock()
            let model = await Self.waiting(rig, clock)
            await eventually { clock.sleeperCount == 1 }
            model.close()
            let statuses = rig.system.statusCalls(.english, .german)
            if change == "target" {
                rig.preferences.setTargetLanguage(.russian)
            } else {
                await rig.composition.settings.select(.quickTranslate)
            }

            await model.bookLoaded(TranslationBooks.numbered(5), at: .START)
            if change == "target" {
                // The marker: a wait for the new pair asks about every pair waited for.
                await model.systemDownloadFinished(.english, .russian)
                await eventually { clock.sleeperCount == 1 }
                let marker = rig.system.statusCalls(.english, .russian)
                clock.advance(by: .seconds(5))
                await eventually { rig.system.statusCalls(.english, .russian) > marker }
                #expect(rig.system.statusCalls(.english, .russian) > marker)
            } else {
                // The marker: the book translated (a pair handed back is asked about at the open, before it).
                await eventually { Self.screen(model, "[QUICK_TRANSLATE] ") }
                #expect(Self.screen(model, "[QUICK_TRANSLATE] "))
                #expect(clock.sleeperCount == 0)
            }
            #expect(rig.system.statusCalls(.english, .german) == statuses, "\(change)")
        }
    }

    @Test("a sheet for a paragraph's language, asked for and closed while the model reopens: its wait goes on after the open")
    func systemSheetWhileReopening() async throws {
        let detector = HeldDetector(book: "en")
        let tail = " — long enough to be told apart from a short reply or a name, by some margin."
        let book = Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "C", paragraphs: ["An English paragraph" + tail, "ger_ Ein Brief" + tail])],
            filePath: "book")
        try await withTranslationRig(detector: detector, preferences: Self.preferences(.russian)) { rig in
            let clock = TestClock()
            await rig.composition.settings.select(.system)
            rig.system.downloads.markInstalled(source: .english, target: .russian)
            let model = await rig.opened(book, clock: clock)
            model.visibleRange(.START, Self.at(0, 1))
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .system) }
            model.close()
            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await ReaderTranslationModelTests.heldReopen(model, book, detector: detector, gate: gate)
            model.download(.german)
            await model.systemDownloadFinished(.german, .russian)
            #expect(model.snapshot.downloads[.german] == .waiting)
            gate.open()
            await reopen.value

            await eventually { clock.sleeperCount == 1 }
            #expect(clock.sleeperCount == 1, "nothing asks for the button that says it waits")
            #expect(model.snapshot.downloads[.german] == .waiting)
        }
    }

    @Test("iOS's sheet asked for while the model reopens: the pairs handed back are not asked about under it")
    func systemSheetOpenAtTheReopen() async throws {
        let detector = HeldDetector(book: "en")
        let tail = " — long enough to be told apart from a short reply or a name, by some margin."
        let book = Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "C", paragraphs: ["An English paragraph" + tail, "ger_ Ein Brief" + tail])],
            filePath: "book")
        try await withTranslationRig(detector: detector, preferences: Self.preferences(.russian)) { rig in
            let clock = TestClock()
            await rig.composition.settings.select(.system)
            rig.system.downloads.markInstalled(source: .english, target: .russian)
            let model = await rig.opened(book, clock: clock)
            model.visibleRange(.START, Self.at(0, 1))
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .system) }
            model.download(.german)
            await model.systemDownloadFinished(.german, .russian)
            model.close()
            let gate = AsyncGate()
            defer { gate.open() }
            let reopen = await ReaderTranslationModelTests.heldReopen(model, book, detector: detector, gate: gate)
            model.download(.german)
            let statuses = rig.system.statusCalls(.german, .russian)
            gate.open()
            await reopen.value
            #expect(model.snapshot.downloads[.german] == .waiting)
            await eventually { model.snapshot.text(0, 0).hasPrefix("[SYSTEM] ") }
            #expect(clock.sleeperCount == 0)
            #expect(rig.system.statusCalls(.german, .russian) == statuses, "asked under the sheet")

            await model.systemDownloadFinished(.german, .russian)
            await eventually { clock.sleeperCount == 1 }
            #expect(clock.sleeperCount == 1)
        }
    }

    /// The user's device, 2026-12-31: Retry failed again within a few milliseconds and nothing moved.
    @Test("a Retry that fails at once is seen: Translating… for 0.8 s, then the answer")
    func retryIsSeen() async throws {
        try await withTranslationRig { rig in
            let clock = TestClock()
            let model = rig.model(clock: clock)
            let failure = TranslationState.error(message: "M", persistent: false, short: "S")
            let shown = Banner.failed(message: "M", short: "S", persistent: false)
            model.receive(TranslationUpdate(state: failure))
            #expect(model.banner == shown)

            model.retry()
            model.receive(TranslationUpdate(state: failure))
            #expect(model.banner == .translating(0))
            await eventually { clock.sleeperCount == 1 }
            clock.advance(by: .milliseconds(799))
            #expect(clock.sleeperCount == 1)
            clock.advance(by: .milliseconds(1))
            await eventually { model.banner == shown }
            #expect(model.banner == shown)

            model.retry()
            await eventually { clock.sleeperCount == 1 }
            model.close()
            await eventually { clock.sleeperCount == 0 }
            #expect(clock.sleeperCount == 0, "the retry's timer outlived the close")
        }
    }

    /// Review Focus 4, ruling T7-a: the device lists both languages but cannot translate the pair.
    @Test("a listed pair the device cannot translate is a persistent failure, never the download banner")
    func systemPairUnsupported() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.select(.system)
            rig.system.unsupported = true
            let model = await rig.opened(TranslationBooks.numbered(5))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))

            let unsupported = Banner.failed(
                message: "System (Apple) doesn't support EN→DE on this device — tap Switch translator",
                short: "System (Apple) doesn't support EN→DE", persistent: true)
            await eventually { model.banner == unsupported }
            model.downloadSystemLanguages()
            #expect(model.systemDownloadRequest == nil, "a sheet that could never succeed")

            var writes: [Banner] = []
            model.onBannerChange = { _, new in writes.append(new) }
            model.retry()
            // Seen to run ("Translating…", written once more by the relaunch when the model catches it),
            // then the System check's answer.
            await eventually { model.banner == unsupported }
            #expect(writes.first == .translating(0) && writes.last == unsupported, "\(writes)")
            #expect(writes.count { $0 == unsupported } == 1, "\(writes)")
            #expect(model.banner == unsupported)
        }
    }

    /// The languages are here, but the system is silent (its first use after a start).
    @Test("a system that does not answer took too long: no \"doesn't support\", no download; a Retry or its late answer translates the open book",
          arguments: [true, false])
    func systemSilent(retry: Bool) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let clock = TestClock()
            await rig.composition.settings.select(.system)
            rig.system.downloads.markInstalled(source: .english, target: .german)
            rig.system.silent = true
            let model = await rig.opened(TranslationBooks.numbered(5), clock: clock)
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            let tookTooLong = Banner.failed(
                message: "System translation took too long to answer. Retry, or tap Switch translator.",
                short: "System translation took too long", persistent: false)
            await eventually { model.banner == tookTooLong }
            model.downloadSystemLanguages()
            #expect(model.systemDownloadRequest == nil, "a download offered for languages that are here")

            // Still silent: asked again after 5 s, with nothing new to say.
            await eventually { clock.sleeperCount == 1 }
            let statuses = rig.system.statusCalls(.english, .german)
            clock.advance(by: .seconds(5))
            await eventually { rig.system.statusCalls(.english, .german) == statuses + 1 }
            await eventually { clock.sleeperCount == 1 }
            #expect(model.banner == tookTooLong)

            rig.system.silent = false
            if retry {
                model.retry()
                #expect(model.banner == .translating(0), "the Retry is not seen")
            } else {
                clock.advance(by: .seconds(5))
            }
            await eventually { Self.screen(model, "[SYSTEM] ") }
            await eventually { model.banner == .none }
        }
    }

    /// R-C through both of the model's doors: the engine answers a relaunch with `.translating(0)`
    /// before the same persistent failure; the banner never shows it.
    @Test("Retry or a chapter fill on a persistent banner: the relaunch's .translating(0) never reaches the banner", arguments: [false, true])
    func relaunchKeepsThePersistentBanner(fill: Bool) async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.select(.deepl)
            let model = await rig.opened(TranslationBooks.numbered(5))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.banner == Self.deeplNotSet }
            await settle(.milliseconds(100))
            #expect(model.canFillChapter, "precondition: a key provider with the translation shown")
            var writes: [Banner] = []
            model.onBannerChange = { _, new in writes.append(new) }
            let retries = model.engineRetries

            if fill { model.fillChapter() } else { model.retry() }

            // The relaunch's last answer is the same failure, written once more; the engine then stops
            // again. A blink would have been written before it.
            await eventually { writes.contains(Self.deeplNotSet) }
            #expect(!writes.contains(.translating(0)), "the relaunch blinked: \(writes)")
            #expect(writes.allSatisfy { $0 == Self.deeplNotSet }, "\(writes)")
            #expect(model.engineRetries == retries + (fill ? 0 : 1))
        }
    }

    /// The System check runs here, its answer goes to the rule, which drops it when the engine has
    /// moved on meanwhile.
    @Test("a System check answered after the engine moved on is dropped")
    func staleSystemCheckDropped() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            let gate = AsyncGate()
            rig.system.statusHold = gate
            model.receive(TranslationUpdate(state: Self.needsEnDe))
            await eventually { rig.system.statusCalls(.english, .german) == 1 }

            model.receive(TranslationUpdate(state: .translating(30)))
            gate.open()
            // The held answer has returned; its task's hop to the main actor comes next (FIFO).
            await eventually { rig.system.statusAnswers == 1 }
            for _ in 0..<20 { await Task.yield() }

            #expect(model.banner == .translating(30))
            rig.system.statusHold = nil
            model.receive(TranslationUpdate(state: Self.needsEnDe))
            await eventually { model.banner == Self.enDeNeedsDownload }
        }
    }

    /// D6, D8: every write reaches the listener, an equal one and the close's included; a closed
    /// model's Retry does nothing.
    @Test("the banner listener hears every write, an equal one and the close's; Retry after the close does nothing")
    func listenerHearsEveryWrite() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            let failure = TranslationState.transientError("Translation failed")
            let shown = Banner.failed(message: "Translation failed", short: "Translation failed", persistent: false)
            model.receive(TranslationUpdate(state: failure))
            var writes: [(old: Banner, new: Banner)] = []
            model.onBannerChange = { writes.append(($0, $1)) }

            model.fillChapter()  // no engine open: nothing
            model.setTargetLanguage(.french)  // a reset: the next state counts though equal
            model.receive(TranslationUpdate(state: failure))  // the same answer again
            #expect(writes.map(\.new) == [shown] && writes.map(\.old) == [shown], "\(writes)")

            model.close()
            #expect(writes.count == 2 && writes.last?.old == shown && writes.last?.new == Banner.none, "\(writes)")
            let retries = model.engineRetries
            model.retry()
            #expect(model.engineRetries == retries, "a closed model counted a retry")
            #expect(writes.count == 2)
        }
    }

    // MARK: - The picker's side

    @Test("Translate the rest of this chapter only for a key provider with the translation shown")
    func canFillChapter() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let settings = await rig.composition.settings
            let model = await rig.opened(TranslationBooks.numbered(3))
            #expect(model.provider == .bergamot)
            #expect(!model.canFillChapter)

            await model.selectProvider(.quickTranslate)
            await eventually { model.provider == .quickTranslate }
            #expect(!model.canFillChapter)

            await settings.saveKey(.deepl, key: "k", secondary: nil)
            await eventually { model.provider == .deepl }
            #expect(model.canFillChapter)

            rig.live.update { var a = $0; a.showTranslation = false; return a }
            await eventually { !model.snapshot.shown }
            #expect(!model.canFillChapter)
        }
    }

    @Test("closing the model ends its subscription to the settings and any pending System request")
    func closeEndsTheConfigSubscription() async throws {
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            let settings = await rig.composition.settings
            await settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(5))
            model.visibleRange(Self.at(0, 0), Self.at(0, 4))
            await eventually { model.banner == Self.enDeNeedsDownload }
            model.downloadSystemLanguages()
            #expect(model.systemDownloadRequest != nil)
            #expect(!model.configFollowEnded)
            let retries = model.engineRetries

            model.close()

            #expect(model.systemDownloadRequest == nil)
            await eventually { model.configFollowEnded }
            await settings.select(.quickTranslate)
            rig.system.downloads.markInstalled(source: .english, target: .german)
            // The settings' follower has ended (`configFollowEnded`): no value can reach the model now;
            // a closed model's `systemDownloadFinished` decides in the call.
            await model.systemDownloadFinished(.english, .german)
            #expect(model.provider == .system, "a closed model followed the settings")
            #expect(model.engineRetries == retries, "a closed model asked the engine")
        }
    }
}
#endif
