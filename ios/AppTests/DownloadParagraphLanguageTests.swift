#if DEBUG
import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// "Download and translate" on a paragraph in another language (Kotlin `DownloadParagraphLanguageTest`):
/// the German paragraph of an English book read into French shows as it is with a button until
/// the reader asks; the button downloads the pack — only then — and the paragraph is translated.
/// Packs: en→fr (the book's pair) and de→en (the missing leg of de→fr, a pivot); en→it has none.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DownloadParagraphLanguageTests {
    private static let tail = " — long enough to be told apart from a short reply or a name, by some margin."
    private static let german = "ger_ Ein Brief" + tail
    private static let italian = "ita_ Una lettera" + tail
    private static func book(_ other: String) -> Book {
        Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "C", paragraphs: ["An English paragraph" + tail, other])],
            filePath: "book")
    }

    private func preferences(_ target: Language) -> FakeReadingPreferences {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(target)
        return preferences
    }

    /// The model reading `other`'s book with both paragraphs on screen.
    private func open(_ rig: TranslationRig, _ other: String) async -> ReaderTranslationModel {
        let model = await rig.opened(Self.book(other))
        model.visibleRange(.START, ReadingPosition(chapter: 0, paragraph: 1))
        return model
    }

    @Test("the button downloads the model and the paragraph is translated")
    func buttonDownloadsAndTranslates() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.french)) { rig in
            let model = await open(rig, Self.german)
            await eventually { model.snapshot.note(0, 1) != nil }
            #expect(model.snapshot.note(0, 1) == .needsModel(.german, .bergamot))
            #expect(!rig.composition.offlineHQ.store.isInstalled(TestPacks.deEn), "nothing is downloaded before the reader asks")
            #expect(!rig.log.all.contains { $0.hasPrefix("fetch model.deen") })

            model.download(.german)

            await eventually { model.snapshot.text(0, 1).hasPrefix("[en-fr][de-en]") }
            #expect(model.snapshot.note(0, 1) == .translatedFrom(.german))
            #expect(model.snapshot.downloads.isEmpty)
        }
    }

    @Test("a new target language forgets downloads made for the old one")
    func newTargetForgetsDownloads() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.german)) { rig in
            let model = await open(rig, Self.italian)
            await eventually { model.snapshot.note(0, 1) != nil }
            model.download(.italian)
            await eventually { model.snapshot.downloads[.italian] == .failed }

            model.setTargetLanguage(.french)

            #expect(model.snapshot.downloads.isEmpty)
        }
    }

    @Test("the book's language chosen by the reader is not overridden paragraph by paragraph")
    func chosenLanguageNotOverridden() async throws {
        // Detected (wrongly) as Italian, every paragraph too; the reader says it is German.
        try await withTranslationRig(detector: MarkerDetector(always: "it"), preferences: preferences(.english)) { rig in
            let model = await rig.opened(Self.book(Self.german))
            model.setSourceLanguage(.german)
            model.visibleRange(.START, ReadingPosition(chapter: 0, paragraph: 1))

            await eventually { (0...1).allSatisfy { !model.snapshot.text(0, $0).isEmpty } }
            #expect((0...1).allSatisfy { model.snapshot.text(0, $0).hasPrefix("[de-en]") })
            #expect(model.snapshot.notes[0, default: [:]].isEmpty)
        }
    }

    @Test("a failed download says so and leaves the paragraph as it is")
    func failedDownloadLeavesParagraph() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.german)) { rig in
            let model = await open(rig, Self.italian)
            await eventually { model.snapshot.note(0, 1) != nil }

            model.download(.italian)

            await eventually { model.snapshot.downloads[.italian] == .failed }
            #expect(model.snapshot.column(0, 1, original: Self.italian)
                == .text(Self.italian, note: .needsModel(.italian, .bergamot), download: .failed))
            #expect(model.banner == .none, "a paragraph's download failure is its button's, not the banner's")
        }
    }

    // MARK: - The engine the note names (Plan 2C Task 7)

    /// The download is Offline HQ's own (`provider: .bergamot`): the pack is fetched while the
    /// paragraph waits, its button saying so.
    @Test("an Offline HQ note's button downloads Offline HQ's pack while the paragraph waits")
    func offlineHQNoteDownloadsItsPack() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.french)) { rig in
            let model = await open(rig, Self.german)
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .bergamot) }
            let gate = AsyncGate()
            rig.fetcher.hold = gate

            model.download(.german)

            await eventually { rig.log.all.contains("chunk model.deen.intgemm.alphas.bin.gz") }
            #expect(model.snapshot.note(0, 1) == .needsModel(.german, .bergamot))
            #expect(model.snapshot.downloads[.german] != nil)
            gate.open()
            await eventually { model.snapshot.note(0, 1) == .translatedFrom(.german) }
        }
    }

    /// System chosen, but it lacks French: Offline HQ translates (the notice says so) and the
    /// German paragraph's note is Offline HQ's — its pack is what the button downloads.
    @Test("with System falling back to Offline HQ, the button downloads Offline HQ's pack, not System's languages")
    func fallbackNoteIsOfflineHQs() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.french)) { rig in
            await rig.composition.settings.select(.system)
            let model = await open(rig, Self.german)
            await eventually { model.snapshot.note(0, 1) != nil }
            #expect(model.provider == .system)
            #expect(model.snapshot.note(0, 1) == .needsModel(.german, .bergamot))

            model.download(.german)

            #expect(model.systemDownloadRequest == nil)
            await eventually { model.snapshot.note(0, 1) == .translatedFrom(.german) }
            #expect(model.snapshot.text(0, 1).hasPrefix("[en-fr][de-en]"))
        }
    }

    /// "Differs" 2: System's languages are downloaded by iOS's own sheet only.
    @Test("a System note's button asks for iOS's sheet; the sheet done, the paragraph is translated with no second tap")
    func systemNoteAsksForTheSheet() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.russian)) { rig in
            await rig.composition.settings.select(.system)
            rig.system.downloads.markInstalled(source: .english, target: .russian)
            let model = await open(rig, Self.german)
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .system) }
            #expect(model.snapshot.text(0, 0).hasPrefix("[SYSTEM] "))

            model.download(.german)

            #expect(model.systemDownloadRequest == SystemDownloadRequest(source: .german, target: .russian))
            #expect(model.snapshot.downloads.isEmpty, "the app downloads nothing for System")

            rig.system.downloads.markInstalled(source: .german, target: .russian)  // iOS's sheet
            await rig.closeSheet(model)

            await eventually { model.snapshot.note(0, 1) == .translatedFrom(.german) }
            #expect(model.snapshot.text(0, 1) == "[SYSTEM] " + Self.german)
            #expect(model.systemDownloadRequest == nil)
        }
    }

    /// Ruling T7-a for a paragraph: its sheet could never succeed, so nothing is offered any more.
    @Test("a System note's pair the device lists but cannot translate: after the sheet the paragraph is shown as it is, without a button")
    func systemNotePairUnsupported() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.russian)) { rig in
            await rig.composition.settings.select(.system)
            rig.system.downloads.markInstalled(source: .english, target: .russian)
            let model = await open(rig, Self.german)
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .system) }

            model.download(.german)
            rig.system.pairAnswers = [LanguagePair(.german, .russian): .unsupported]
            await rig.closeSheet(model)

            await eventually { model.snapshot.note(0, 1) == .original("de") }
            #expect(model.snapshot.downloads[.german] == nil, "a retry offered for a download that cannot succeed")
            #expect(model.snapshot.text(0, 1) == Self.german)
        }
    }

    @Test("a paragraph's own System pair without an answer: took too long, no button; the late answer flags the paragraph without a tap")
    func systemParagraphSilent() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.russian)) { rig in
            await rig.composition.settings.select(.system)
            rig.system.downloads.markInstalled(source: .english, target: .russian)
            rig.system.pairAnswers = [LanguagePair(.german, .russian): .noAnswer]
            let model = await open(rig, Self.german)
            await eventually { if case .failed = model.banner { true } else { false } }
            #expect(model.banner == .failed(
                message: "System translation took too long to answer. Retry, or tap Switch translator.",
                short: "System translation took too long", persistent: false))
            #expect(model.snapshot.note(0, 1) == nil && model.snapshot.text(0, 0).hasPrefix("[SYSTEM] "))

            rig.system.pairAnswers = [:]
            await rig.systemTime()
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .system) }
            #expect(model.snapshot.note(0, 1) == .needsModel(.german, .system))
            await eventually { model.banner == .none }
            #expect(model.banner == .none)
        }
    }

    @Test("System's sheet closed with a paragraph's language still missing: its button says so and the paragraph is translated once the language is here")
    func systemParagraphWaits() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.russian)) { rig in
            await rig.composition.settings.select(.system)
            rig.system.downloads.markInstalled(source: .english, target: .russian)
            let model = await open(rig, Self.german)
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .system) }

            model.download(.german)
            await rig.closeSheet(model)
            await eventually { model.snapshot.downloads[.german] == .waiting }
            #expect(model.banner == .none)

            rig.system.downloads.markInstalled(source: .german, target: .russian)
            await rig.systemTime()
            await eventually { model.snapshot.note(0, 1) == .translatedFrom(.german) }
            #expect(model.snapshot.note(0, 1) == .translatedFrom(.german))
            #expect(model.snapshot.downloads[.german] == nil)
        }
    }

    /// Spec D8, D10: the button says what is waited for, and the wait is the pair's.
    @Test("a paragraph waited for, another source language and back: no button in between, then it waits at once")
    func sourceChangeKeepsTheParagraphsWait() async throws {
        try await withTranslationRig(detector: MarkerDetector(book: "en"), preferences: preferences(.russian)) { rig in
            await rig.composition.settings.select(.system)
            rig.system.downloads.markInstalled(source: .english, target: .russian)
            let model = await open(rig, Self.german)
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .system) }
            model.download(.german)
            await rig.closeSheet(model)
            await eventually { model.snapshot.downloads[.german] == .waiting }

            model.setSourceLanguage(.french)
            #expect(model.snapshot.downloads.isEmpty)
            var buttons: [LanguageDownload?] = []
            model.didPublish = { if $0.note(0, 1) == .needsModel(.german, .system) { buttons.append($0.downloads[.german]) } }
            model.setSourceLanguage(nil)
            await eventually { model.snapshot.note(0, 1) == .needsModel(.german, .system) }
            #expect(!buttons.isEmpty && buttons.allSatisfy { $0 == .waiting }, "\(buttons)")
        }
    }

    // MARK: - The sheet's host

    @MainActor @Observable
    final class RequestBox {
        var request: SystemDownloadRequest?
        var installed: [SystemDownloadRequest] = []
    }

    /// The debug form (`-debugTranslators`): no sheet, the pair "installed", then the request let go.
    @Test("the host runs each request once and lets it go")
    func hostFinishesOnce() async throws {
        let box = RequestBox()
        let host = UIHostingController(rootView: Color.clear.modifier(SystemLanguageDownload(
            request: Binding(get: { box.request }, set: { box.request = $0 }),
            debugInstall: { box.installed.append($0) })))
        try await HostedTree.host(host, key: true) { _ in
            let first = SystemDownloadRequest(source: .english, target: .german)
            let second = SystemDownloadRequest(source: .german, target: .russian)

            box.request = first
            await eventually { box.request == nil }
            // No signal: a second run would come from SwiftUI running the modifier's change handler
            // again on a later update of the hosted view; nothing says no update is pending (seam: a
            // count of the requests the modifier has handled).
            await settle(.milliseconds(100))
            #expect(box.installed == [first])

            box.request = second
            await eventually { box.request == nil }
            // No signal: as above (seam: the modifier's handled-request count).
            await settle(.milliseconds(100))
            #expect(box.installed == [first, second])
        }
    }
}
#endif
