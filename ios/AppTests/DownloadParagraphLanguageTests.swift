#if DEBUG
import Foundation
import MirrolitCore
import Testing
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
}
#endif
