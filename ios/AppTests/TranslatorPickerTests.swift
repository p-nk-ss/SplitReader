import MirrolitCore
import MirrolitCoreTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The translator picker (`TranslatorPickerDialog`, notes §6.2; Kotlin `TranslatorPickerRatingTest`):
/// its sections and rows, the usage line, what each tap does, and the reader's wiring (System listed
/// by the pair, the rows following the settings while open).
@MainActor
struct TranslatorPickerTests {
    private static let palette = ReaderPalette.of(.PAPER)

    private static func state(
        current: TranslationProvider = .bergamot, configured: Set<TranslationProvider> = [],
        usage: [TranslationProvider: TranslationUsage] = [:]
    ) -> TranslatorConfigState {
        var configs: [TranslationProvider: ProviderConfig] = [:]
        for p in TranslationProvider.allCases { configs[p] = ProviderConfig(configured: configured.contains(p)) }
        return TranslatorConfigState(current: current, configs: configs, usage: usage)
    }

    private static func content(
        _ state: TranslatorConfigState = state(), system: Bool = true, hasPair: Bool = true, fill: Bool = false
    ) -> TranslatorPickerContent {
        TranslatorPickerContent.make(state, systemSupportsPair: system, hasPair: hasPair, canFillChapter: fill)
    }

    /// The row of `p`; a missing row fails the test (it does not crash the run).
    private static func row(_ p: TranslationProvider, in content: TranslatorPickerContent) throws -> TranslatorPickerContent.Row {
        try #require((content.free + content.advanced).first { $0.provider == p }, "no row for \(p)")
    }

    @Test("two sections in Android's order, System after Offline HQ; the section titles verbatim")
    func sectionsAndOrder() throws {
        let content = Self.content()
        #expect(content.free.map(\.provider) == [.bergamot, .system, .quickTranslate])
        #expect(content.advanced.map(\.provider) == [.googleCloud, .deepl, .azure])
        #expect(TranslatorPickerContent.freeSection == "FREE, NO SETUP")
        #expect(TranslatorPickerContent.advancedSection == "ADVANCED (OWN API KEY)")
        #expect(TranslatorPickerContent.eyebrow == "Translator")
        #expect(TranslatorPickerContent.title == "Choose provider")
        #expect(try Self.row(.deepl, in: Self.content(Self.state(current: .deepl))).selected)
        #expect((content.free + content.advanced).filter(\.selected).map(\.provider) == [.bergamot])
    }

    @Test("System is listed only when the device supports the pair; Offline HQ always is")
    func systemByPair() throws {
        #expect(!Self.content(system: false).free.map(\.provider).contains(.system))
        #expect(Self.content(system: false).free.map(\.provider) == [.bergamot, .quickTranslate])
        #expect(Self.content(system: true).free.map(\.provider).contains(.system))
        // Offline HQ listed even when its engine reports itself not configured.
        let broken = TranslatorConfigState(
            current: .quickTranslate, configs: [.bergamot: ProviderConfig(configured: false)])
        #expect(Self.content(broken, system: false).free.first?.provider == .bergamot)
    }

    @Test("the current translator is always listed and selected: System current without the pair says it is not available")
    func systemCurrentWithoutPair() throws {
        let current = Self.state(current: .system)
        // Current and unsupported: listed, selected, with the note.
        let unsupported = Self.content(current, system: false)
        #expect(unsupported.free.map(\.provider) == [.bergamot, .system, .quickTranslate])
        #expect(try Self.row(.system, in: unsupported).selected)
        #expect(try Self.row(.system, in: unsupported).note == "Not available for this book's languages")
        // Not current and unsupported: absent (systemByPair).
        // Current and supported: listed without the note.
        #expect(try Self.row(.system, in: Self.content(current, system: true)).note == nil)
        // Not current and supported: listed without the note.
        #expect(try Self.row(.system, in: Self.content(Self.state(current: .bergamot), system: true)).note == nil)
        // Settings (no pair): listed, no note.
        let settings = Self.content(current, system: false, hasPair: false)
        #expect(settings.free.map(\.provider) == [.bergamot, .system, .quickTranslate])
        #expect(try Self.row(.system, in: settings).note == nil)
        // The note is System's only: Quick Translate keeps its own.
        #expect(try Self.row(.quickTranslate, in: unsupported).note
            == "Unofficial endpoint — may be rate-limited or break without notice.")
    }

    /// Kotlin `TranslatorPickerRatingTest` (with System there are two rated rows; System has none).
    @Test
    func `free translators show their overall rating, paid ones none`() throws {
        let content = Self.content()
        let labels = (content.free + content.advanced).compactMap { row in
            row.stars.flatMap { _ in TranslatorPickerContent.ratingLabel(row.provider) }
        }
        #expect(labels == ["Offline HQ: our rating 2.5 of 5", "Quick Translate (free, online): our rating 4 of 5"])
        #expect(try Self.row(.system, in: content).stars == nil)
        #expect(TranslatorPickerContent.ratingLabel(.system) == nil)
        #expect(TranslatorPickerContent.ratingLabel(.deepl) == nil)
        #expect((0..<5).map { TranslatorPickerContent.star($0, of: 2.5) } == [.full, .full, .half, .empty, .empty])
        #expect((0..<5).map { TranslatorPickerContent.star($0, of: 4) } == [.full, .full, .full, .full, .empty])
        #expect(TranslatorPickerContent.ourRating == "OUR RATING")
    }

    @Test("a key provider says whether its key is stored; a free one says nothing; Quick Translate keeps its note")
    func keyLines() throws {
        let content = Self.content(Self.state(configured: [.deepl]))
        #expect(try Self.row(.deepl, in: content).keyLine == "KEY CONFIGURED")
        #expect(try Self.row(.googleCloud, in: content).keyLine == "TAP TO ADD API KEY")
        #expect(try Self.row(.azure, in: content).keyLine == "TAP TO ADD API KEY")
        #expect(content.free.allSatisfy { $0.keyLine == nil })
        // An unknown config is "no key".
        let empty = Self.content(TranslatorConfigState(current: .bergamot, configs: [:]))
        #expect(try Self.row(.deepl, in: empty).keyLine == "TAP TO ADD API KEY")
        #expect(try Self.row(.quickTranslate, in: content).note
            == "Unofficial endpoint — may be rate-limited or break without notice.")
        #expect(try Self.row(.bergamot, in: content).note == nil)
        #expect(content.advanced.allSatisfy { $0.hasKey })
        #expect(!content.free.contains { $0.hasKey })
    }

    @Test("the usage line and its tone at 0, 69, 70, 90 % of the limit, over it, and with no limit")
    func usageLines() throws {
        func line(_ used: Int64, _ limit: Int64?) -> TranslatorPickerContent.UsageLine {
            TranslatorPickerContent.usageLine(TranslationUsage(charactersThisMonth: used, monthlyLimit: limit))
        }
        #expect(line(0, 500_000) == .init(text: "0 / 500K THIS MONTH", tone: .normal))
        #expect(line(345_000, 500_000) == .init(text: "345K / 500K THIS MONTH", tone: .normal))
        #expect(line(349_999, 500_000).tone == .normal)
        #expect(line(350_000, 500_000) == .init(text: "350K / 500K THIS MONTH", tone: .warn))
        #expect(line(449_999, 500_000).tone == .warn)
        #expect(line(450_000, 500_000) == .init(text: "450K / 500K THIS MONTH", tone: .danger))
        #expect(line(2_500_000, 2_000_000) == .init(text: "2.5M / 2.0M THIS MONTH", tone: .danger))
        #expect(line(1_234, nil) == .init(text: "1K THIS MONTH", tone: .normal))
        #expect(line(9_000_000, nil).tone == .normal)
    }

    @Test("a row shows usage only for a provider that tracks it, once it counted something this month")
    func usageOnRows() throws {
        let usage: [TranslationProvider: TranslationUsage] = [
            .deepl: TranslationUsage(charactersThisMonth: 1_200, monthlyLimit: 500_000),
            .googleCloud: TranslationUsage(charactersThisMonth: 0, monthlyLimit: 500_000),
            .quickTranslate: TranslationUsage(charactersThisMonth: 5_000, monthlyLimit: nil),
        ]
        let content = Self.content(Self.state(usage: usage))
        #expect(try Self.row(.deepl, in: content).usage?.text == "1K / 500K THIS MONTH")
        #expect(try Self.row(.googleCloud, in: content).usage == nil)
        #expect(try Self.row(.quickTranslate, in: content).usage == nil)
        #expect(try Self.row(.azure, in: content).usage == nil)
    }

    @Test("formatChars at 999, 1,000, 999,999 and 1,000,000")
    func formatChars() throws {
        #expect(TranslatorPickerContent.formatChars(999) == "999")
        #expect(TranslatorPickerContent.formatChars(1_000) == "1K")
        #expect(TranslatorPickerContent.formatChars(999_999) == "999K")
        #expect(TranslatorPickerContent.formatChars(1_000_000) == "1.0M")
        #expect(TranslatorPickerContent.formatChars(0) == "0")
    }

    @Test("a tap on a key provider without a key opens the key sheet; with one, or on a free one, it selects")
    func tapDecisions() throws {
        let config = Self.state(configured: [.deepl])
        let content = Self.content(config)
        #expect(TranslatorPickerContent.tap(try Self.row(.googleCloud, in: content), config: config) == .openKeySheet)
        #expect(TranslatorPickerContent.tap(try Self.row(.deepl, in: content), config: config) == .select)
        for row in content.free {
            #expect(TranslatorPickerContent.tap(row, config: config) == .select)
        }
        // A row drawn with the key, the key cleared since (in Settings): the key sheet, never a select.
        let cleared = Self.state(configured: [])
        #expect(TranslatorPickerContent.tap(try Self.row(.deepl, in: content), config: cleared) == .openKeySheet)
        // And the other way: a key saved since the row was drawn.
        let drawnWithout = Self.content(cleared)
        #expect(TranslatorPickerContent.tap(try Self.row(.deepl, in: drawnWithout), config: config) == .select)
    }

    @Test("a select closes the picker; opening the key sheet does not; the pencil always opens the key sheet")
    func rowAndPencilActions() throws {
        let config = Self.state(configured: [.deepl])
        let content = Self.content(config)
        var selected: [TranslationProvider] = []
        var keySheets: [TranslationProvider] = []
        var dismissed = 0
        for p in [TranslationProvider.quickTranslate, .deepl, .azure] {
            TranslatorPickerActions.rowTapped(
                try Self.row(p, in: content), config: config, select: { selected.append($0) },
                openKeySheet: { keySheets.append($0) }, dismiss: { dismissed += 1 })
        }
        #expect(selected == [.quickTranslate, .deepl])
        #expect(keySheets == [.azure])
        #expect(dismissed == 2)

        keySheets = []
        for row in content.advanced {
            TranslatorPickerActions.pencilTapped(row, openKeySheet: { keySheets.append($0) })
        }
        #expect(keySheets == [.googleCloud, .deepl, .azure])
    }

    @Test("Save configures, then closes the key sheet and the picker; Clear closes only the key sheet")
    func keySheetActions() throws {
        var log: [String] = []
        TranslatorPickerActions.keySaved(
            .azure, key: "k", secondary: "westeurope",
            configure: { p, key, secondary in log.append("configure \(p.rawValue) \(key ?? "nil") \(secondary ?? "nil")") },
            closeKeySheet: { log.append("close key") }, dismiss: { log.append("dismiss") })
        #expect(log == ["configure AZURE k westeurope", "close key", "dismiss"])

        log = []
        TranslatorPickerActions.keyCleared(.deepl, clear: { log.append("clear \($0.rawValue)") }, closeKeySheet: { log.append("close key") })
        #expect(log == ["clear DEEPL", "close key"])

        log = []
        TranslatorPickerActions.fillChapter({ log.append("fill") }, dismiss: { log.append("dismiss") })
        #expect(log == ["fill", "dismiss"])
    }

    @Test("the fill bar only when the chapter can be filled")
    func fillBar() throws {
        #expect(Self.content(Self.state(current: .deepl, configured: [.deepl]), fill: true).showsFillChapter)
        #expect(!Self.content(Self.state(current: .deepl, configured: [.deepl]), fill: false).showsFillChapter)
        #expect(TranslatorPickerContent.fillChapter == "Translate the rest of this chapter")
    }

    @Test("the reset confirmation's text, verbatim")
    func resetTexts() throws {
        #expect(TranslatorPickerContent.resetCounter == "Reset counter")
        #expect(TranslatorPickerContent.resetMessage(.deepl)
            == "Reset the local character counter for DeepL? The provider's actual quota on its servers is not affected — this only resets the in-app estimate.")
        #expect(TranslatorPickerContent.reset == "Reset")
        #expect(TranslatorPickerContent.cancel == "Cancel")
    }

    // MARK: - The reader's picker

    @Test("the reader lists System for a pair the device supports, not for another, nor for an untranslatable book")
    func readerSystemSupportsPair() async throws {
        try await withTranslationRig(preferences: Self.preferences(.german)) { rig in
            let model = await rig.opened(TranslationBooks.numbered(3))
            #expect(model.systemSupportsPair)
            #expect(TranslatorPickerHost.content(model).free.map(\.provider) == [.bergamot, .system, .quickTranslate])
            model.setTargetLanguage(.french)  // the fake system lists English, German and Russian only
            #expect(!model.systemSupportsPair)
            #expect(TranslatorPickerHost.content(model).free.map(\.provider) == [.bergamot, .quickTranslate])
        }
        try await withTranslationRig(detector: MarkerDetector(always: "fi"), preferences: Self.preferences(.german)) { rig in
            let model = await rig.opened(TranslationBooks.numbered(3))
            #expect(!model.translatable)
            #expect(!model.systemSupportsPair)
        }
    }

    @Test("the open picker follows the settings: a key saved elsewhere, usage counted by the reading, a key cleared elsewhere")
    func readerPickerFollowsSettings() async throws {
        try await withTranslationRig(preferences: Self.preferences(.german)) { rig in
            let model = await rig.opened(TranslationBooks.numbered(3))
            #expect(try Self.row(.deepl, in: TranslatorPickerHost.content(model)).keyLine == "TAP TO ADD API KEY")
            #expect(!TranslatorPickerHost.content(model).showsFillChapter)
            // Settings (another screen) saves a key: the reader's open picker shows it.
            let settings = await rig.composition.settings
            await settings.saveKey(.deepl, key: "k:fx", secondary: nil)
            await eventually { TranslatorPickerHost.config(model).current == .deepl }
            #expect(try Self.row(.deepl, in: TranslatorPickerHost.content(model)).keyLine == "KEY CONFIGURED")
            #expect(try Self.row(.deepl, in: TranslatorPickerHost.content(model)).selected)
            #expect(try Self.row(.deepl, in: TranslatorPickerHost.content(model)).usage == nil)
            // DeepL translates the screen; the counter shows once the picker reads it again (opening it).
            model.visibleRange(ReadingPosition(chapter: 0, paragraph: 0), ReadingPosition(chapter: 0, paragraph: 2))
            await eventually { model.snapshot.text(0, 0) == "[DEEPL] c0p0" }
            #expect(TranslatorPickerHost.content(model).showsFillChapter)
            await model.refreshConfig()
            await eventually { (try? Self.row(.deepl, in: TranslatorPickerHost.content(model)))?.usage != nil }
            #expect(try Self.row(.deepl, in: TranslatorPickerHost.content(model)).usage?.text.hasSuffix(" / 500K THIS MONTH") == true)
            // Cleared elsewhere: the row drawn with the key now opens the key sheet.
            let drawn = try Self.row(.deepl, in: TranslatorPickerHost.content(model))
            await settings.clear(.deepl)
            await eventually { TranslatorPickerHost.config(model).configs[.deepl]?.configured == false }
            #expect(TranslatorPickerContent.tap(drawn, config: TranslatorPickerHost.config(model)) == .openKeySheet)
            #expect(try Self.row(.deepl, in: TranslatorPickerHost.content(model)).keyLine == "TAP TO ADD API KEY")
        }
    }

    private static func preferences(_ target: Language) -> FakeReadingPreferences {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(target)
        return preferences
    }

    // MARK: - Layout

    /// The row's lines measured as the app draws them, at `size` in a card `width` wide.
    private static func minimumRowHeight(
        _ row: TranslatorPickerContent.Row, width: CGFloat, size: DynamicTypeSize
    ) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        // The card's padding, the pencil (28) and its spacing (8) for a key provider.
        var inner = width - 2 * 14 - (row.hasKey ? 28 + 8 : 0)
        if row.selected { inner -= 8 + 18 }  // the check
        var height = 2 * 12 + Hosted.textHeight(
            row.provider.displayName, ChromeFonts.serifUIFont(15, weight: .medium, italic: false, traits: traits), width: inner)
        height += 2 + Hosted.textHeight(
            row.provider.description, ChromeFonts.serifUIFont(11, weight: .regular, italic: false, traits: traits), width: inner)
        if row.stars != nil {
            height += 2 + 2 + ceil(ChromeFonts.monoUIFont(10, weight: .regular, traits: traits).lineHeight)
        }
        if let note = row.note {
            height += 2 + 2 + Hosted.textHeight(note, ChromeFonts.monoUIFont(10, weight: .regular, traits: traits), kern: 0.3, width: inner)
        }
        if let keyLine = row.keyLine {
            height += 2 + 2 + Hosted.textHeight(keyLine, ChromeFonts.monoUIFont(11, weight: .regular, traits: traits), kern: 0.4, width: inner)
        }
        if let usage = row.usage {
            let usageWidth = width - 2 * 14 - 6 - 20
            height += 4 + Hosted.textHeight(usage.text, ChromeFonts.monoUIFont(11, weight: .regular, traits: traits), kern: 0.4, width: usageWidth)
        }
        return height
    }

    @Test("at the largest text size on the narrowest phone every row's lines wrap whole inside the screen",
          arguments: [CGFloat(320), 375])
    func rowsAtLargestSize(screen: CGFloat) throws {
        let usage: [TranslationProvider: TranslationUsage] = [
            .azure: TranslationUsage(charactersThisMonth: 1_950_000, monthlyLimit: 2_000_000),
        ]
        let content = Self.content(Self.state(current: .azure, configured: [.azure, .deepl], usage: usage))
        let width = screen - 2 * 24  // the sheet's padding
        // Precondition: the description needs several lines here, so a row cut to one line shows below.
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let font = ChromeFonts.serifUIFont(11, weight: .regular, italic: false, traits: traits)
        try #require(Hosted.textHeight(TranslationProvider.bergamot.description, font, width: width - 28) > 3 * font.lineHeight)
        for row in content.free + content.advanced {
            let measured = Hosted.size(
                TranslatorRowView(row: row, palette: Self.palette, onTap: {}, onPencil: {}, onReset: {}), width: width,
                dynamicType: .accessibility5)
            let least = Self.minimumRowHeight(row, width: width, size: .accessibility5)
            #expect(measured.width <= width + 0.5, "\(row.provider) at \(screen) pt")
            #expect(measured.height >= least - 1, "\(row.provider) at \(screen) pt: \(measured.height) < \(least)")
        }
    }

    @Test("the fill bar's text wraps whole at the largest text size on the narrowest phone")
    func fillBarAtLargestSize() throws {
        let width: CGFloat = 320 - 2 * 24
        let size = Hosted.size(TranslatorFillBar(palette: Self.palette, action: {}), width: width, dynamicType: .accessibility5)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(.accessibility5))
        let font = ChromeFonts.serifUIFont(14, weight: .medium, italic: false, traits: traits)
        let text = Hosted.textHeight(TranslatorPickerContent.fillChapter, font, width: width - 2 * 12)
        try #require(text > 1.5 * font.lineHeight)  // precondition: it needs two lines here, so one line would show
        #expect(size.width <= width)
        #expect(size.height >= text + 2 * 12 - 1)
    }
}
