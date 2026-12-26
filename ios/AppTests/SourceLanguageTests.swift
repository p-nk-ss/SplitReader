#if DEBUG
import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// Detecting the book's language (Kotlin `SourceLanguageTest`): a vote across the whole book, and a
/// language the translators lack is never "translated" as English. Paragraphs carry a marker
/// ("lat_", "spa_", …); `MarkerDetector` answers with the language most of a sample is marked with.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SourceLanguageTests {
    @Test("a Spanish book that opens with Latin epigraphs is Spanish")
    func spanishWithLatinEpigraphs() async throws {
        try await withTranslationRig { rig in
            let chapters = [[("lat_", 6), ("spa_", 30)]] + Array(repeating: [("spa_", 30)], count: 6)
            let model = await rig.opened(TranslationBooks.marked(chapters))
            #expect(model.source == .spanish)
            #expect(model.detection == .supported(.spanish))
        }
    }

    @Test("a Japanese book that opens with an English note is Japanese")
    func japaneseWithEnglishNote() async throws {
        try await withTranslationRig { rig in
            let chapters = [[("eng_", 6), ("jpn_", 30)]] + Array(repeating: [("jpn_", 30)], count: 6)
            let model = await rig.opened(TranslationBooks.marked(chapters))
            #expect(model.source == .japanese)
        }
    }

    /// Review Focus 4: a Finnish book is untranslatable, one column, the engine never opened.
    @Test("a book in a language the translators lack is not translated as English")
    func finnishIsNotTranslated() async throws {
        try await withTranslationRig { rig in
            let model = await rig.opened(TranslationBooks.marked(Array(repeating: [("fin_", 30)], count: 6)))
            model.visibleRange(ReadingPosition(chapter: 1, paragraph: 0), ReadingPosition(chapter: 1, paragraph: 9))
            // No signal: the engine is never opened here, so it ignores a viewport and nothing sent to
            // it has an effect the test could wait for (seam: a count of the calls the engine has handled).
            await settle()

            #expect(model.detection == .unsupported("fi"))
            #expect(model.source == nil)
            #expect(!model.translatable)
            #expect(!model.snapshot.shown, "one column")
            #expect(rig.bridge.translates == 0, "Finnish text was sent to the translator")
            #expect(rig.log.all.isEmpty, "the engine asked for a pack: \(rig.log.all)")
        }
    }
}

/// The reader's own choice of the book's language (Kotlin `ChosenSourceLanguageTest`): detection
/// can be wrong, and for a language the translators lack it is the only way to read it translated.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChosenSourceLanguageTests {
    private let finnish = Book(
        title: "T", author: "A",
        chapters: (0..<4).map { c in
            Chapter(index: c, title: "C\(c)", paragraphs: (0..<20).map { "fin_ paragraph \(c)-\($0) " + String(repeating: "words ", count: 18) })
        },
        filePath: "book")

    /// de→en has a pack; the default target (English) stays English for German.
    private func germanTranslations(_ model: ReaderTranslationModel) -> [String] {
        (0...5).map { model.snapshot.text(0, $0) }.filter { !$0.isEmpty }
    }

    @Test("a chosen language translates the book and is remembered for it")
    func chosenLanguageTranslatesAndIsRemembered() async throws {
        try await withTranslationRig { rig in
            let model = await rig.opened(finnish)
            #expect(!model.translatable)

            model.setSourceLanguage(.german)
            model.visibleRange(.START, ReadingPosition(chapter: 0, paragraph: 5))
            await eventually { germanTranslations(model).count == 6 }
            #expect(germanTranslations(model).allSatisfy { $0.hasPrefix("[de-en]") }, "\(germanTranslations(model))")
            #expect(model.snapshot.shown)

            // Opened again: the choice holds, without the reader picking it twice.
            let again = await rig.opened(finnish)
            #expect(again.chosenSource == .german)
            #expect(again.source == .german)
            #expect(again.translatable)
        }
    }

    @Test("going back to automatic stops translating a book in an unsupported language")
    func automaticAgainStops() async throws {
        try await withTranslationRig { rig in
            let model = await rig.opened(finnish)
            model.setSourceLanguage(.german)
            model.visibleRange(.START, ReadingPosition(chapter: 0, paragraph: 5))
            await eventually { germanTranslations(model).count == 6 }

            model.setSourceLanguage(nil)
            // Not before a rule: the closed engine's last segment settles before `before` is read (a late
            // translate fails the check, never passes it).
            await settle(.milliseconds(100))
            let before = rig.bridge.translates
            model.visibleRange(ReadingPosition(chapter: 1, paragraph: 0), ReadingPosition(chapter: 1, paragraph: 5))
            // No signal: the engine is closed and ignores what is sent; a translation it made would come
            // from a segment still running, which nothing reports (seam: the engine's running segments).
            await settle()

            #expect(!model.translatable)
            #expect(model.snapshot.translations.isEmpty, "old translations still shown")
            #expect(!model.snapshot.shown)
            #expect(rig.bridge.translates == before, "translated again after going back to automatic")
        }
    }

    /// Review Focus 2: picking what is already in use keeps the translations.
    @Test("choosing the language already in use translates nothing again")
    func sameLanguageKeepsTranslations() async throws {
        try await withTranslationRig { rig in
            let model = await rig.opened(finnish)
            model.setSourceLanguage(.german)
            model.visibleRange(.START, ReadingPosition(chapter: 0, paragraph: 5))
            await eventually { germanTranslations(model).count == 6 && !model.snapshot.text(0, 13).isEmpty }
            // Not before a rule: the look-ahead settles before `before` is read.
            await settle(.milliseconds(100))
            let before = rig.bridge.translates
            // The cache would serve a second pass without the library: the dropped translations are
            // what shows that the screen was asked again.
            var dropped = false
            model.didPublish = { snapshot in
                if (0...5).contains(where: { snapshot.text(0, $0).isEmpty }) { dropped = true }
            }

            // Decided in the call: a re-plan would send the engine a reset, which hides the translations
            // in the same call's publish (`dropped`).
            model.setSourceLanguage(.german)
            #expect(!dropped, "the same language dropped the translations and translated the screen again")
            #expect(model.chosenSource == .german)
            #expect(rig.bridge.translates == before)
            #expect(germanTranslations(model).count == 6)
        }
    }

    @Test("choosing the book's language as the target's switches the target")
    func sourceEqualToTargetSwitchesTarget() async throws {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(.german)
        try await withTranslationRig(preferences: preferences) { rig in
            let model = await rig.opened(finnish)
            model.setSourceLanguage(.german)
            #expect(model.target == .english)
            #expect(preferences.getTargetLanguage() == .english)
        }
    }
}
#endif
