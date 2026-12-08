import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// Settings' translation sections as values (notes §6.5, `android-offline-hq.md` §7): the texts
/// verbatim, the pack rows and their ids, the picker Settings opens, the default-language grid, and
/// the rows at the largest text size on a narrow phone.
@MainActor
struct SettingsContentTests {
    private static let enDe = ModelPair(source: .english, target: .german)!
    private static let ukEn = ModelPair(source: .ukrainian, target: .english)!

    private static func content(
        target: Language = .english, config: TranslatorConfigState? = nil, packs: [InstalledPack] = [],
        deleting: Set<ModelPair> = [], cached: Int = 0
    ) -> SettingsContent {
        SettingsContent(target: target, config: config, packs: packs, deleting: deleting, cachedCount: cached)
    }

    @Test("the section texts, captions, dialog and About line verbatim")
    func texts() {
        #expect(SettingsContent.targetSection == "Default translation language")
        #expect(SettingsContent.translationSection == "Translation")
        #expect(SettingsContent.packsSection == "Language packs")
        #expect(SettingsContent.storageSection == "Storage")
        #expect(SettingsContent.translationCaption == "Manage providers, API keys, region and monthly usage.")
        #expect(SettingsContent.noPacks
            == "No Offline HQ packs downloaded yet. Choose “Offline HQ” as the translator and packs download as you read.")
        #expect(SettingsContent.storageCaption == "Clearing the cache frees space; translations will be re-fetched as you read.")
        #expect(SettingsContent.clearTitle == "Clear cache")
        #expect(SettingsContent.clearMessage(12) == "Delete all 12 cached translations? They will be re-fetched on demand.")
        #expect(SettingsContent.cachedLabel(5) == "Cached translations: 5")
        #expect(SettingsContent.aboutTranslation == "Offline HQ (Mozilla/Bergamot) · System (Apple)")
        #expect(LanguageGridSheet.eyebrow == "Translate into")
        #expect(LanguageGridSheet.title == "Default language")
    }

    @Test("no packs: no rows and no footer (the empty text shows)")
    func noPacks() {
        let content = Self.content()
        #expect(content.packRows.isEmpty)
        #expect(content.packsFooter == nil)
    }

    @Test("a row per pack with its ids and Delete; the footer sums them")
    func packRows() {
        let content = Self.content(packs: [
            InstalledPack(pair: Self.enDe, bytes: 31_400_000), InstalledPack(pair: Self.ukEn, bytes: 30_000_000),
        ], deleting: [Self.ukEn])
        #expect(content.packRows.map(\.label) == ["EN → DE · 31 MB", "UA → EN · 30 MB"])
        #expect(content.packRows.map(\.id) == ["settings_pack_en_de", "settings_pack_uk_en"])
        #expect(content.packRows.map(\.deleteID) == ["settings_pack_delete_en_de", "settings_pack_delete_uk_en"])
        #expect(content.packRows.map(\.action) == ["Delete", "Deleting…"])
        #expect(content.packsFooter == "Total 61 MB · Models by Mozilla (MPL-2.0)")
    }

    @Test("the target's and the translator's names; a dash before the settings' first value")
    func names() {
        #expect(Self.content(target: .ukrainian).targetName == "Українська")
        #expect(Self.content().translatorName == "—")
        #expect(Self.content(config: TranslatorConfigState(current: .system, configs: [:])).translatorName == "System (Apple)")
        #expect(Self.content(cached: 42).cacheLabel == "Cached translations: 42")
    }

    @Test("Settings' picker: no fill bar; System listed when the system lists languages, or when current, without the book note")
    func picker() throws {
        let bergamot = TranslatorConfigState(current: .bergamot, configs: [:])
        let without = SettingsContent.picker(bergamot, systemListed: false)
        #expect(!without.free.contains { $0.provider == .system })
        #expect(!without.showsFillChapter)
        let with = SettingsContent.picker(bergamot, systemListed: true)
        #expect(with.free.map(\.provider) == [.bergamot, .system, .quickTranslate])
        let current = SettingsContent.picker(TranslatorConfigState(current: .system, configs: [:]), systemListed: false)
        let system = try #require(current.free.first { $0.provider == .system })
        #expect(system.selected)
        #expect(system.note == nil)
    }

    @Test("the default-language grid marks the target; a tile sets it once, then the sheet closes")
    func languageGrid() throws {
        let tiles = LanguagePickerContent.grid(selected: .german)
        #expect(tiles.map(\.choice) == Language.allCases.map { $0 })
        #expect(tiles.filter(\.selected).map(\.choice) == [.german])
        var log: [String] = []
        let french = try #require(tiles.first { $0.choice == .french })
        LanguageGridSheet.pick(french, select: { log.append("select \($0.code)") }, dismiss: { log.append("dismiss") })
        #expect(log == ["select fr", "dismiss"])
    }

    @Test("at the largest text size on the narrowest phone a row's label wraps whole, inside the row",
          arguments: [CGFloat(320), 375])
    func rowsAtLargestSize(screen: CGFloat) throws {
        let width = screen - 2 * 16 - 2 * 20  // the inset-grouped form's margins and the cell's insets
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        let labels: [(String, String)] = [
            (TranslationProvider.quickTranslate.displayName, SettingsContent.change),
            ("EN → DE · 31 MB", SettingsContent.deleting),
            (SettingsContent.cachedLabel(123_456), SettingsContent.clear),
        ]
        // Precondition: the longest label needs several lines here, so a label cut to one line shows.
        try #require(Hosted.textHeight(labels[0].0, body, width: width) > 2 * body.lineHeight)
        for (label, action) in labels {
            let size = Hosted.size(
                SettingsActionRow(label: label, action: action, actionID: "a", onTap: {}), width: width,
                dynamicType: .accessibility5)
            let least = Hosted.textHeight(label, body, width: width)
            #expect(size.width <= width + 0.5, "\(label) at \(screen) pt")
            #expect(size.height >= least + body.lineHeight - 1, "\(label) at \(screen) pt: \(size.height) < \(least) + a line for the button")
        }
    }
}
