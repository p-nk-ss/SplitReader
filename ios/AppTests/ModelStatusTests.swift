#if DEBUG
import Foundation
import MirrolitCore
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

    @Test("the picker's line, until it is given the provider, is Offline HQ's")
    func line() {
        #expect(ReaderTranslationModel.ModelStatus.notDownloaded.line == "OFFLINE HQ · NOT DOWNLOADED")
        #expect(ReaderTranslationModel.ModelStatus.downloaded.line == "OFFLINE HQ · DOWNLOADED")
        #expect(ReaderTranslationModel.ModelStatus.unknown.line == nil)
    }
}
#endif
