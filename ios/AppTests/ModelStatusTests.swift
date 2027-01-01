#if DEBUG
import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// The language picker's status line (Kotlin `ModelStatusTest`, Offline HQ only — "Differs" 9):
/// whether the pack for the reader's pair is here, asked without downloading anything. Unknown
/// (not asked yet, an untranslatable book, another pair since): no claim.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ModelStatusTests {
    private func preferences(_ target: Language) -> FakeReadingPreferences {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(target)
        return preferences
    }

    @Test("Offline HQ without its pack reads as not downloaded, and nothing is downloaded")
    func notDownloaded() async throws {
        // en→it has no pack anywhere: the book's own segment fails to download it.
        try await withTranslationRig(preferences: preferences(.italian)) { rig in
            let model = await rig.opened(TranslationBooks.numbered(3))
            await eventually { if case .failed = model.banner { true } else { false } }
            let before = rig.log.all

            await model.checkModel()

            #expect(model.modelStatus == .notDownloaded)
            #expect(rig.log.all == before, "checking downloads nothing")
        }
    }

    @Test("Offline HQ with its pack reads as downloaded")
    func downloaded() async throws {
        try await withTranslationRig(preferences: preferences(.german)) { rig in
            let model = await rig.opened(TranslationBooks.numbered(3))
            await eventually { !model.snapshot.text(0, 0).isEmpty }

            await model.checkModel()

            #expect(model.modelStatus == .downloaded)
        }
    }

    @Test("an online translator has no model to report")
    func onlineTranslatorNoClaim() async throws {
        try await withTranslationRig(preferences: preferences(.german)) { rig in
            await rig.composition.settings.select(.deepl)
            let model = await rig.opened(TranslationBooks.numbered(3))

            await model.checkModel()

            #expect(model.modelStatus == .unknown)
        }
    }

    @Test("an untranslatable book makes no claim")
    func untranslatableNoClaim() async throws {
        try await withTranslationRig(detector: MarkerDetector(fallback: nil)) { rig in
            let model = await rig.opened(TranslationBooks.numbered(3))
            await model.checkModel()
            #expect(model.modelStatus == .unknown)
        }
    }

    @Test("an answer about the pair before a target change makes no claim about the new one")
    func staleAnswerDropped() async throws {
        try await withTranslationRig(preferences: preferences(.german)) { rig in
            let model = await rig.opened(TranslationBooks.numbered(3))
            await eventually { !model.snapshot.text(0, 0).isEmpty }
            await model.checkModel()
            #expect(model.modelStatus == .downloaded)

            model.setTargetLanguage(.italian)
            #expect(model.modelStatus == .unknown)
        }
    }

    @Test("System without its languages reads as not downloaded, with them as downloaded")
    func systemLanguages() async throws {
        try await withTranslationRig(preferences: preferences(.german)) { rig in
            await rig.composition.settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(3))

            await model.checkModel()
            #expect(model.modelStatus == .notDownloaded)

            rig.system.downloads.markInstalled(source: .english, target: .german)
            await model.checkModel()
            #expect(model.modelStatus == .downloaded)
        }
    }

    @Test("the line claims what the system said: installed, missing; nothing for a pair it lacks or did not answer about",
          arguments: [(PairReadiness.installed, "SYSTEM · DOWNLOADED"), (.missing, "SYSTEM · NOT DOWNLOADED"),
                      (.unsupported, nil), (.noAnswer, nil)] as [(PairReadiness, String?)])
    func systemAnswers(_ answer: PairReadiness, _ line: String?) async throws {
        try await withTranslationRig(preferences: preferences(.german)) { rig in
            await rig.composition.settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(3))
            // A claim made before is taken back too.
            rig.system.answer = .missing
            await model.checkModel()
            try #require(model.modelStatus == .notDownloaded)

            rig.system.answer = answer
            await model.checkModel()
            let content = LanguagePickerContent(
                tab: .target, detection: model.detection, chosenSource: model.chosenSource, target: model.target,
                provider: model.answering, modelStatus: model.modelStatus, fallbackFrom: nil)
            #expect(content.statusLine == line)
        }
    }

    @Test("the strip names the on-device engine and its state; an online engine has none", arguments: TranslationProvider.allCases)
    func label(provider: TranslationProvider) {
        typealias Status = ReaderTranslationModel.ModelStatus
        let name: String? = switch provider {
        case .bergamot: "OFFLINE HQ"
        case .system: "SYSTEM"
        case .quickTranslate, .googleCloud, .deepl, .azure: nil
        }
        #expect(Status.downloaded.label(provider) == name.map { "\($0) · DOWNLOADED" })
        #expect(Status.notDownloaded.label(provider) == name.map { "\($0) · NOT DOWNLOADED" })
        #expect(Status.unknown.label(provider) == nil)
    }

    /// Question 5 (2026-12-11): after a fallback the line names the translator that answers, with a
    /// note of the one chosen.
    @Test("after a fallback the line names who answers, its state when known, and the one chosen")
    func fallbackLabel() {
        typealias Status = ReaderTranslationModel.ModelStatus
        #expect(Status.downloaded.label(.bergamot, fallbackFrom: .system) == "OFFLINE HQ · DOWNLOADED · FALLBACK FROM SYSTEM")
        #expect(Status.notDownloaded.label(.bergamot, fallbackFrom: .system)
            == "OFFLINE HQ · NOT DOWNLOADED · FALLBACK FROM SYSTEM")
        #expect(Status.unknown.label(.bergamot, fallbackFrom: .system) == "OFFLINE HQ · FALLBACK FROM SYSTEM")
        #expect(Status.downloaded.label(.bergamot, fallbackFrom: .deepl) == "OFFLINE HQ · DOWNLOADED · FALLBACK FROM DEEPL")
        #expect(Status.unknown.label(.bergamot, fallbackFrom: .googleCloud) == "OFFLINE HQ · FALLBACK FROM GOOGLE CLOUD")
        #expect(Status.unknown.label(.bergamot, fallbackFrom: .azure) == "OFFLINE HQ · FALLBACK FROM AZURE")
        #expect(Status.unknown.label(.bergamot, fallbackFrom: .quickTranslate) == "OFFLINE HQ · FALLBACK FROM QUICK TRANSLATE")
    }

    @Test("System chosen, Offline HQ answering: the model names Offline HQ, checks its pack, keeps System chosen")
    func systemFallback() async throws {
        // en→fr: System (the debug double) lacks French, so Offline HQ (its en→fr pack is here) answers.
        try await withTranslationRig(preferences: preferences(.french)) { rig in
            await rig.composition.settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(3))
            model.visibleRange(ReadingPosition(chapter: 0, paragraph: 0),
                               ReadingPosition(chapter: 0, paragraph: 2))
            await eventually { model.notice != nil && !model.snapshot.text(0, 0).isEmpty }

            #expect(model.fallback == ReaderTranslationModel.Fallback(requested: .system, servedBy: .bergamot))
            #expect(model.answering == .bergamot)
            #expect(model.provider == .system, "the choice stays System")
            let picker = TranslatorPickerHost.content(model)
            #expect((picker.free + picker.advanced).filter(\.selected).map(\.provider) == [.system],
                    "the translator picker keeps System selected")

            await model.checkModel()
            #expect(model.modelStatus == .downloaded, "Offline HQ's en→fr pack, not System's languages")
            let content = LanguagePickerContent(
                tab: .target, detection: model.detection, chosenSource: model.chosenSource, target: model.target,
                provider: model.answering, modelStatus: model.modelStatus, fallbackFrom: model.fallback?.requested)
            #expect(content.statusLine == "OFFLINE HQ · DOWNLOADED · FALLBACK FROM SYSTEM")

            // Without a fallback nothing changes: the chosen translator answers.
            await model.selectProvider(.quickTranslate)
            await eventually { model.provider == .quickTranslate }
            #expect(model.fallback == nil)
            #expect(model.answering == .quickTranslate)
        }
    }

    @Test("a state found before the fallback is not shown as the answering translator's")
    func statusDroppedWhenAnsweringChanges() async throws {
        try await withTranslationRig(preferences: preferences(.french)) { rig in
            await rig.composition.settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(3))
            rig.system.answer = .missing
            await model.checkModel()  // before any segment: System is asked
            #expect(model.fallback == nil)
            #expect(model.modelStatus == .notDownloaded)

            model.visibleRange(ReadingPosition(chapter: 0, paragraph: 0),
                               ReadingPosition(chapter: 0, paragraph: 2))
            await eventually { model.fallback != nil }
            #expect(model.modelStatus == .unknown, "System's answer is no claim about Offline HQ's pack")
        }
    }
}
#endif
