import Foundation
import Testing
@testable import MirrolitCore

/// `TranslateMixedParagraphsTest.kt`, every case under its Kotlin name. A paragraph in another
/// language than the book's (2026-11-04): translated from its own language when the engine can,
/// shown as it is when it is already in the target language or in one that can't be translated,
/// and flagged — not silently downloaded for — when an on-device model is missing.
@Suite struct TranslateMixedParagraphsTests {
    private func para(_ code: String) -> String {
        "\(code): a paragraph long enough to be told apart from a short reply or a name."
    }

    private func useCase(_ repo: ScriptedTranslationRepository) -> TranslateTextUseCase {
        TranslateTextUseCase(repository: repo, paragraphLanguage: ParagraphLanguage(detector: ByPrefixDetector()), sleep: { _ in })
    }

    private func partials(
        _ repo: ScriptedTranslationRepository, _ provider: TranslationProvider, _ codes: [String], detect: Bool = true
    ) async -> [(index: Int, text: String, note: ParagraphNote?)] {
        await collect(useCase(repo)(
            paragraphs: codes.map(para), sourceLanguage: .english, targetLanguage: .russian, provider: provider,
            detectParagraphs: detect
        )).compactMap(\.partial).sorted { $0.index < $1.index }
    }

    /// `"<code> <source>"` for each translate call: which paragraph went in from which language.
    private func sources(_ repo: ScriptedTranslationRepository) -> [String] {
        zip(repo.calls, repo.sources).map { "\($0.0.prefix(2)) \($0.1.code)" }
    }

    @Test("a German paragraph in an English book is translated from German")
    func germanFromGerman() async {
        let repo = ScriptedTranslationRepository()
        let out = await partials(repo, .bergamot, ["en", "de", "en"])

        #expect(sources(repo) == ["en en", "de de", "en en"])
        #expect(out.map(\.note) == [nil, .translatedFrom(.german), nil])
    }

    @Test("a paragraph already in the target language, or untranslatable, is shown as it is")
    func shownAsItIs() async {
        let repo = ScriptedTranslationRepository()
        let out = await partials(repo, .bergamot, ["ru", "la"])

        #expect(repo.calls.isEmpty)
        #expect(out.map(\.text) == [para("ru"), para("la")])
        #expect(out.map(\.note) == [.original("ru"), .original("la")])
    }

    @Test("without the on-device model the paragraph is flagged and nothing is downloaded")
    func needsModel() async {
        let repo = ScriptedTranslationRepository(ready: { $0 != .german })
        let out = await partials(repo, .bergamot, ["de"])

        #expect(out.map(\.note) == [.needsModel(.german, .bergamot)])
        #expect(out.map(\.text) == [para("de")])
        #expect(repo.preparedSources == [.english], "only the book's own pair is prepared")
        #expect(repo.calls.isEmpty)
    }

    @Test("without per-paragraph detection (the word popup) everything is the book's language")
    func noDetection() async {
        let repo = ScriptedTranslationRepository()
        let out = await partials(repo, .bergamot, ["ru", "de"], detect: false)

        #expect(sources(repo) == ["ru en", "de en"])
        #expect(out.map(\.note) == [nil, nil])
    }

    @Test("a paragraph the chosen engine can't translate from its language is shown as it is, never by another engine")
    func unsupportedSourceKept() async {
        let repo = ScriptedTranslationRepository(resolution: { p, source in
            source == .german ? .fallback(requested: p, servedBy: .bergamot, reason: .unsupportedPair) : .ready(p)
        })
        let out = await partials(repo, .deepl, ["de"])

        #expect(out.map(\.note) == [.original("de")])
        #expect(out.map(\.text) == [para("de")])
        #expect(repo.calls.isEmpty)
    }

    @Test("a paragraph whose pair System turns out not to translate is shown as it is; the book goes on")
    func systemPairUnsupportedKept() async {
        let repo = ScriptedTranslationRepository(
            failOn: [para("de")], error: { _ in SystemTranslationUnavailableError(.pairUnsupported(.german, .russian)) })
        let out = await partials(repo, .system, ["en", "de", "en"])

        #expect(out.map(\.note) == [nil, .original("de"), nil])
        #expect(out.map(\.text)[1] == para("de"))
    }

    @Test("a paragraph's own System pair: missing is flagged, unsupported is shown as it is, and the book goes on",
          arguments: [(PairReadiness.missing, ParagraphNote.needsModel(.german, .system)), (.unsupported, .original("de"))])
    func systemPairNotReady(_ answer: PairReadiness, _ note: ParagraphNote) async {
        let repo = ScriptedTranslationRepository(readiness: { $0 == .german ? answer : .installed })
        let out = await partials(repo, .system, ["en", "de", "en"])

        #expect(out.map(\.note) == [nil, note, nil])
        #expect(out.map(\.text)[1] == para("de"))
        #expect(sources(repo) == ["en en", "en en"], "the paragraph was asked of the engine")
    }

    @Test("a paragraph's own System pair without an answer ends the segment as a timed-out translation does, naming the pair")
    func systemPairSilent() async {
        let repo = ScriptedTranslationRepository(readiness: { $0 == .german ? .noAnswer : .installed })
        let states = await collect(useCase(repo)(
            paragraphs: ["en", "de", "en"].map(para), sourceLanguage: .english, targetLanguage: .russian, provider: .system))

        #expect(states == [
            .partial(index: 0, text: "t:\(para("en"))", note: nil),
            .error(message: "System translation took too long to answer. Retry, or tap Switch translator.", persistent: false,
                   short: "System translation took too long", systemPair: LanguagePair(.german, .russian)),
        ])
        #expect(sources(repo) == ["en en"])
    }

    @Test("an online engine translates another language without asking about models")
    func onlineOtherLanguage() async {
        let repo = ScriptedTranslationRepository(ready: { _ in false })
        let out = await partials(repo, .deepl, ["de"])

        #expect(sources(repo) == ["de de"])
        #expect(out.map(\.note) == [.translatedFrom(.german)])
    }
}
