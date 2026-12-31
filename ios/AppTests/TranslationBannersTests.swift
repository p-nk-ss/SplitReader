import MirrolitCore
import MirrolitCoreTestSupport
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The banners over the top of the reader (`ReaderChrome.kt:344-556`, notes §2 and §5.5): their
/// texts for every state, which follow the bars, Retry, the VoiceOver announcement, and their
/// layout at the accessibility text sizes.
@MainActor
struct TranslationBannersTests {
    private typealias Banner = ReaderTranslationModel.Banner
    private static let palette = ReaderPalette.of(.PAPER)
    /// A failure Retry may cure, its short text the message.
    private static func transient(_ message: String) -> Banner {
        .failed(message: message, short: message, persistent: false)
    }
    /// The largest chrome text size.
    static let largest = DynamicTypeSize.accessibility5

    @Test("Preparing translation… without a percentage, and with one; no track")
    func preparingPill() {
        #expect(TranslationBannerText.pill(.preparing(nil)) == .init(label: "Preparing translation…", progress: nil))
        #expect(TranslationBannerText.pill(.preparing(42)) == .init(label: "Preparing translation… 42%", progress: nil))
        #expect(TranslationBannerText.pill(.preparing(0)) == .init(label: "Preparing translation… 0%", progress: nil))
    }

    @Test("Translating… at 0, Translating… N% with its track from 1 %")
    func translatingPill() {
        #expect(TranslationBannerText.pill(.translating(0)) == .init(label: "Translating…", progress: nil))
        #expect(TranslationBannerText.pill(.translating(1)) == .init(label: "Translating… 1%", progress: 1))
        #expect(TranslationBannerText.pill(.translating(37)) == .init(label: "Translating… 37%", progress: 37))
    }

    @Test("no banner and a failure draw no pill")
    func noPill() {
        #expect(TranslationBannerText.pill(.none) == nil)
        #expect(TranslationBannerText.pill(Self.transient("No network")) == nil)
    }

    @Test("a download at 0.126 reads Preparing translation… 12%")
    func percentFormatting() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            model.receive(TranslationUpdate(state: .downloadingModel(0.126)))
            #expect(Self.banners(model, bars: true).pill?.label == "Preparing translation… 12%")
        }
    }

    @Test("a failure: the full card with the bars, the compact pill without; Retry in each asks the model once")
    func errorBannerRetries() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            model.receive(TranslationUpdate(state: .transientError("No internet connection.")))
            #expect(TranslationBannerText.failedEyebrow == "TRANSLATION FAILED")
            #expect(TranslationBannerText.retry == "Retry")
            #expect(TranslationBannerText.failureValue("No internet connection.") == "Translation failed. No internet connection.")

            let shown = Self.banners(model, bars: true)
            #expect(shown.pill == nil)
            let card = try #require(shown.errorCard)
            #expect(card.card.message == "No internet connection.")
            #expect(shown.errorPill == nil)
            // Taken before the card's Retry: a Retry shows "Translating…" first.
            let hidden = Self.banners(model, bars: false)
            var before = model.engineRetries
            card.onAction(.retry)
            #expect(model.engineRetries == before + 1)
            #expect(model.banner == .translating(0))

            #expect(hidden.errorCard == nil)
            let pill = try #require(hidden.errorPill)
            #expect(pill.pill.label == "TRANSLATION FAILED")
            #expect(pill.pill.accessibilityValue == "Translation failed. No internet connection.")
            before = model.engineRetries
            pill.onTap()
            #expect(model.engineRetries == before + 1)
        }
    }

    /// The reader's banners for `model`, the other controls recorded in `taps`.
    private static func banners(
        _ model: ReaderTranslationModel, bars: Bool, paneShown: Bool = true, taps: Taps = Taps()
    ) -> TranslationBanners {
        TranslationBanners(
            translation: model, barsVisible: bars, paneShown: paneShown, palette: Self.palette,
            onSwitchTranslator: { taps.switched += 1 }, onShowBars: { taps.barsShown += 1 }, onChooseLanguage: {})
    }

    /// What the banners' callbacks were asked to do.
    private final class Taps {
        var retried = 0
        var switched = 0
        var downloaded = 0
        var barsShown = 0

        var all: [Int] { [retried, switched, downloaded, barsShown] }
    }

    /// Banners for `banner`, every callback recorded in `taps`.
    private static func banners(
        _ banner: Banner, bars: Bool, notice: String? = nil, paneShown: Bool = true, taps: Taps = Taps()
    ) -> TranslationBanners {
        TranslationBanners(
            banner: banner, translatable: true, detection: .supported(.english), notice: notice, barsVisible: bars,
            paneShown: paneShown, palette: Self.palette, onRetry: { taps.retried += 1 },
            onSwitchTranslator: { taps.switched += 1 }, onDownload: { taps.downloaded += 1 },
            onShowBars: { taps.barsShown += 1 }, onChooseLanguage: {})
    }

    private static let persistent = Banner.failed(
        message: "DeepL API key isn't set — tap Switch translator to add it", short: "DeepL API key isn't set",
        persistent: true)
    private static let needsDownload = Banner.needsDownload(
        message: "System translation needs the English and German languages — tap Download")

    @Test("the card: a failure has Retry then Switch translator, System's languages Download then Switch translator")
    func cardControls() {
        typealias Text = TranslationBannerText
        #expect(Text.switchTranslator == "Switch translator")
        #expect(Text.systemEyebrow == "SYSTEM TRANSLATION")
        #expect(Text.download == "Download")
        #expect(Text.card(Self.transient("No network"))
            == .init(eyebrow: "TRANSLATION FAILED", message: "No network", actions: [.retry, .switchTranslator]))
        #expect(Text.card(Self.persistent)
            == .init(
                eyebrow: "TRANSLATION FAILED", message: "DeepL API key isn't set — tap Switch translator to add it",
                actions: [.retry, .switchTranslator]))
        #expect(Text.card(Self.needsDownload)
            == .init(
                eyebrow: "SYSTEM TRANSLATION",
                message: "System translation needs the English and German languages — tap Download",
                actions: [.download, .switchTranslator]))
        for banner in [Banner.none, .preparing(nil), .preparing(40), .translating(0), .translating(50)] {
            #expect(Text.card(banner) == nil, "\(banner)")
            #expect(Text.compactPill(banner) == nil, "\(banner)")
        }
    }

    @Test("the pill keeps one action: Retry for a transient failure, the bars for a persistent one and for System's languages")
    func pillControls() {
        typealias Text = TranslationBannerText
        #expect(Text.notDownloadedPill == "LANGUAGES NOT DOWNLOADED")
        #expect(Text.compactPill(Self.transient("No network"))
            == .init(label: "TRANSLATION FAILED", chip: "Retry", chevron: false, action: .retry,
                     accessibilityValue: "Translation failed. No network"))
        // A persistent failure: its short text and a chevron, at every width (no chip that rarely fits).
        #expect(Text.compactPill(Self.persistent)
            == .init(label: "DeepL API key isn't set", chip: nil, chevron: true, action: .showBars,
                     accessibilityValue: "Translation failed. DeepL API key isn't set — tap Switch translator to add it"))
        #expect(Text.compactPill(Self.needsDownload)
            == .init(label: "LANGUAGES NOT DOWNLOADED", chip: nil, chevron: false, action: .showBars,
                     accessibilityValue: "System translation needs the English and German languages — tap Download"))
        // The retry identifier stays on the control that retries.
        #expect(TranslationErrorPill.control(.retry) == ("Retry", "translation_retry"))
        #expect(TranslationErrorPill.control(.showBars) == ("Show controls", "translation_show_bars"))
    }

    private static let waiting = Banner.needsDownload(
        message: TranslationBannerRule.waitingText(.init(.english, .ukrainian)), waiting: true)
    private static let systemFailure = Banner.failed(
        message: "System translation failed (internalError). Retry, or tap Switch translator.",
        short: "System translation failed (internalError)", persistent: false)

    @Test("without the bars: a failure with a short reason shows it beside Retry; languages waited for say so beside Download")
    func pillsThatSayWhy() throws {
        typealias Text = TranslationBannerText
        #expect(Text.compactPill(Self.systemFailure)
            == .init(label: "System translation failed (internalError)", chip: "Retry", chevron: false, action: .retry,
                     accessibilityValue: "Translation failed. System translation failed (internalError). Retry, or tap Switch translator.",
                     keepsLabel: true))
        let message = TranslationBannerRule.waitingText(.init(.english, .ukrainian))
        #expect(Text.compactPill(Self.waiting)
            == .init(label: "LANGUAGES NOT DOWNLOADED YET", chip: "Download", chevron: false, action: .download,
                     accessibilityValue: message, keepsLabel: true))
        #expect(Text.card(Self.waiting)
            == .init(eyebrow: "SYSTEM TRANSLATION", message: message, actions: [.download, .switchTranslator]))
        #expect(Text.announcement(from: Self.needsDownload, to: Self.waiting) == message)
        #expect(TranslationErrorPill.control(.download) == ("Download", "translation_system_download"))
        let taps = Taps()
        try #require(Self.banners(Self.waiting, bars: false, taps: taps).errorPill).onTap()
        #expect(taps.all == [0, 0, 1, 0])
    }

    /// "TRANSLATION FAILED" may give way to its chip; a reason may not.
    @Test("a pill that says why keeps its text beside the chip at every width and size, on one line",
          arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility5])
    func reasonPillKeepsItsText(size: DynamicTypeSize) {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let font = ChromeFonts.monoUIFont(TranslationBannerMetrics.labelSize, weight: .regular, traits: traits)
        for width in [CGFloat(320), 402, 820] {
            for banner in [Self.systemFailure, Self.waiting] {
                let pill = TranslationBannerText.compactPill(banner)!
                let measured = Hosted.size(
                    TranslationErrorPill(pill: pill, palette: Self.palette, onTap: {}), width: width, dynamicType: size)
                let label = Hosted.textWidth(pill.label, font, kern: TranslationBannerMetrics.labelKern)
                let chip = Hosted.textWidth(pill.chip!, font, kern: 0) + 2 * TranslationErrorPill.chipHorizontal
                let whole = label + 8 + chip + 2 * TranslationBannerMetrics.pillHorizontal
                let place = "\(pill.label) at \(width) pt, \(size): \(measured)"
                #expect(measured.width <= width, "\(place)")
                let truncation = Hosted.textWidth("MM", font, kern: TranslationBannerMetrics.labelKern)
                #expect(measured.width >= (whole <= width ? whole - 4 : width - truncation), "\(place)")
                #expect(measured.height < 2 * TranslationBannerMetrics.pillVertical + 2 * font.lineHeight, "\(place)")
            }
        }
    }

    /// The user's answer of 2026-12-19: text on the accent is white on a light palette. Pixels drawn
    /// pure white: no Paper colour is, so only the filled button's or the chip's text.
    @Test("on Paper the card's filled Retry and the compact pill's Retry chip draw their text white")
    func retryTextWhiteOnPaper() async throws {
        let card = TranslationErrorBanner(card: Self.failureCard, palette: Self.palette, onAction: { _ in })
        try await HostedTree.host(UIHostingController(rootView: card), size: CGSize(width: 393, height: 300)) { tree in
            await tree.settle { _ in tree.element("translation_retry") != nil }
            let retry = try #require(tree.element("translation_retry"))
            let frame = tree.window.convert(retry.node.accessibilityFrame, from: nil)
            #expect(WordDetailTests.whitePixels(WordDetailTests.pixels(tree.window, in: WordDetailTests.insideCapsule(frame))) > 0)
        }
        let pill = TranslationErrorPill(
            pill: try #require(TranslationBannerText.compactPill(Self.transient("No network"))), palette: Self.palette,
            onTap: {})
        try await HostedTree.host(UIHostingController(rootView: pill), size: CGSize(width: 393, height: 200)) { tree in
            await tree.settle { _ in tree.element("translation_retry") != nil }
            let retry = try #require(tree.element("translation_retry"))
            let frame = tree.window.convert(retry.node.accessibilityFrame, from: nil)
            #expect(WordDetailTests.whitePixels(WordDetailTests.pixels(tree.window, in: WordDetailTests.insideCapsule(frame))) > 0)
        }
    }

    @Test("the card's buttons: Retry and Download filled, Switch translator outlined, each with its own identifier")
    func cardButtons() {
        #expect(TranslationErrorBanner.button(.retry) == ("Retry", "translation_retry", .filled))
        #expect(TranslationErrorBanner.button(.download) == ("Download", "translation_system_download", .filled))
        #expect(TranslationErrorBanner.button(.switchTranslator) == ("Switch translator", "translation_switch", .outlined))
    }

    @Test("the persistent pill's chevron is on screen at 320 pt at the largest text size with the longest short text")
    func persistentPillChevronOnScreen() async throws {
        let width: CGFloat = 320
        let pill = try #require(TranslationBannerText.compactPill(Self.longestPersistent))
        #expect(pill.chevron)
        var frames: [CGRect] = []
        let view = TranslationErrorPill(pill: pill, palette: Self.palette, onTap: {}, onChevronFrame: { frames.append($0) })
            .frame(width: width)
            .environment(\.dynamicTypeSize, Self.largest)
        try await HostedTree.host(UIHostingController(rootView: view), size: CGSize(width: width, height: 400)) { tree in
            await tree.pump(until: { !frames.isEmpty }, passes: 400)
            let chevron = try #require(frames.last, "the chevron was never laid out")
            #expect(chevron.width > 4, "\(chevron)")
            #expect(chevron.minX >= 0 && chevron.maxX <= width - TranslationBannerMetrics.pillHorizontal + 1, "\(chevron)")
        }
    }

    private static let longestPersistent = Banner.failed(
        message: "System (Apple) doesn't support HI-LATN→ZH on this device — tap Switch translator",
        short: "System (Apple) doesn't support HI-LATN→ZH", persistent: true)

    @Test("each control does its own thing: card and pill, with and without the bars")
    func controlsReachTheirCallbacks() throws {
        // The card's buttons.
        for (banner, action, expected) in [
            (Self.transient("x"), TranslationBannerText.CardAction.retry, [1, 0, 0, 0]),
            (Self.transient("x"), .switchTranslator, [0, 1, 0, 0]),
            (Self.persistent, .retry, [1, 0, 0, 0]),
            (Self.persistent, .switchTranslator, [0, 1, 0, 0]),
            (Self.needsDownload, .download, [0, 0, 1, 0]),
            (Self.needsDownload, .switchTranslator, [0, 1, 0, 0]),
        ] {
            let taps = Taps()
            let card = try #require(Self.banners(banner, bars: true, taps: taps).errorCard)
            #expect(card.card.actions.contains(action))
            card.onAction(action)
            #expect(taps.all == expected, "\(banner) \(action)")
        }
        // The pill's one tap.
        for (banner, expected) in [
            (Self.transient("x"), [1, 0, 0, 0]),
            (Self.persistent, [0, 0, 0, 1]),
            (Self.needsDownload, [0, 0, 0, 1]),
        ] {
            let taps = Taps()
            let banners = Self.banners(banner, bars: false, taps: taps)
            #expect(banners.errorCard == nil)
            try #require(banners.errorPill).onTap()
            #expect(taps.all == expected, "\(banner)")
        }
        // With the bars no pill, without them no card.
        #expect(Self.banners(Self.needsDownload, bars: true).errorPill == nil)
        #expect(Self.banners(Self.needsDownload, bars: false).errorCard == nil)
    }

    /// The user's answer of 2026-12-23: the pill of a failure that cannot succeed shows the bars and with
    /// them the card's Switch translator; it never retries.
    @Test("the reader's banners: Download asks the model for iOS's sheet, a persistent failure's pill shows the bars and the card's Switch translator, never retrying")
    func readerBannersWiring() async throws {
        try await withTranslationRig { rig in
            let model = rig.model()
            model.receive(TranslationUpdate(state: .error(
                message: "DeepL API key isn't set — tap Switch translator to add it", persistent: true,
                short: "DeepL API key isn't set")))
            #expect(model.banner == Self.persistent)
            let taps = Taps()
            let before = model.engineRetries
            try #require(Self.banners(model, bars: false, taps: taps).errorPill).onTap()
            #expect(model.engineRetries == before)
            #expect(taps.barsShown == 1)
            #expect(taps.switched == 0)
            let card = try #require(Self.banners(model, bars: true, taps: taps).errorCard)
            #expect(card.card.actions.contains(.switchTranslator))
            card.onAction(.switchTranslator)
            #expect(taps.switched == 1)
            #expect(model.engineRetries == before)
        }
        try await withTranslationRig(preferences: Self.preferences()) { rig in
            await rig.composition.settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(5))
            model.visibleRange(ReadingPosition(chapter: 0, paragraph: 0), ReadingPosition(chapter: 0, paragraph: 4))
            await eventually { model.banner == Self.needsDownload }
            let taps = Taps()
            try #require(Self.banners(model, bars: false, taps: taps).errorPill).onTap()
            #expect(taps.barsShown == 1)
            #expect(model.systemDownloadRequest == nil)
            try #require(Self.banners(model, bars: true, taps: taps).errorCard).onAction(.download)
            #expect(model.systemDownloadRequest == SystemDownloadRequest(source: .english, target: .german))
        }
    }

    /// Preferences with `target` (German by default) as the translation's language.
    private static func preferences(_ target: Language = .german) -> FakeReadingPreferences {
        let preferences = FakeReadingPreferences()
        preferences.setTargetLanguage(target)
        return preferences
    }

    @Test("the fallback strip: with the bars and the pane only, never with a failure or System's languages",
          arguments: [false, true], [false, true])
    func fallbackStripTable(bars: Bool, pane: Bool) {
        let notice = "System (Apple) doesn't support EN→FR — translated by Offline HQ"
        for banner in [Banner.none, .translating(30), .preparing(nil), Self.transient("x"), Self.persistent, Self.needsDownload] {
            for text in [notice, nil] {
                let expected = bars && pane && text != nil && TranslationBannerText.card(banner) == nil
                #expect(TranslationBannerText.showsFallbackStrip(barsVisible: bars, paneShown: pane, banner: banner, notice: text)
                    == expected, "bars \(bars) pane \(pane) \(banner) notice \(text != nil)")
                #expect(Self.banners(banner, bars: bars, notice: text, paneShown: pane).fallbackStrip
                    == (expected ? notice : nil))
            }
        }
        // The table's corners, stated outright.
        #expect(TranslationBannerText.showsFallbackStrip(barsVisible: true, paneShown: true, banner: .none, notice: notice))
        #expect(TranslationBannerText.showsFallbackStrip(barsVisible: true, paneShown: true, banner: .translating(3), notice: notice))
        #expect(!TranslationBannerText.showsFallbackStrip(barsVisible: true, paneShown: true, banner: Self.transient("x"), notice: notice))
        #expect(!TranslationBannerText.showsFallbackStrip(barsVisible: true, paneShown: true, banner: Self.needsDownload, notice: notice))
        #expect(!TranslationBannerText.showsFallbackStrip(barsVisible: false, paneShown: true, banner: .none, notice: notice))
        #expect(!TranslationBannerText.showsFallbackStrip(barsVisible: true, paneShown: false, banner: .none, notice: notice))
    }

    @Test("the reader's strip shows the model's notice")
    func fallbackStripFromModel() async throws {
        try await withTranslationRig(preferences: Self.preferences(.french)) { rig in
            // The fake System lacks EN→FR: Offline HQ translates, and the notice says so.
            await rig.composition.settings.select(.system)
            let model = await rig.opened(TranslationBooks.numbered(5))
            model.visibleRange(ReadingPosition(chapter: 0, paragraph: 0), ReadingPosition(chapter: 0, paragraph: 4))
            await eventually { model.notice != nil }
            let notice = try #require(model.notice)
            #expect(notice == "System (Apple) doesn't support EN→FR — translated by Offline HQ")
            #expect(Self.banners(model, bars: true).fallbackStrip == notice)
            #expect(Self.banners(model, bars: false).fallbackStrip == nil)
            #expect(Self.banners(model, bars: true, paneShown: false).fallbackStrip == nil)
        }
    }

    @Test("the progress pill and the error banner do not follow the bars; the untranslated banner shows with them only")
    func followTheBars() {
        func banners(_ banner: ReaderTranslationModel.Banner, translatable: Bool, bars: Bool) -> TranslationBanners {
            TranslationBanners(
                banner: banner, translatable: translatable, detection: .unsupported("fi"), barsVisible: bars,
                palette: Self.palette, onRetry: {}, onChooseLanguage: {})
        }
        #expect(banners(.translating(5), translatable: true, bars: false).pill?.label == "Translating… 5%")
        #expect(banners(Self.transient("x"), translatable: true, bars: false).errorPill?.pill.label == "TRANSLATION FAILED")
        #expect(banners(Self.transient("x"), translatable: true, bars: true).errorCard?.card.message == "x")
        #expect(TranslationBannerText.pill(.needsDownload(message: "n")) == nil)
        #expect(banners(.none, translatable: false, bars: true).showsUntranslated)
        #expect(!banners(.none, translatable: false, bars: false).showsUntranslated)
        #expect(!banners(.none, translatable: true, bars: true).showsUntranslated)
    }

    @Test("the banner says which language it is and opens the picker")
    func untranslatedBanner() {
        #expect(TranslationBannerText.untranslatedEyebrow == "NOT TRANSLATED")
        #expect(TranslationBannerText.chooseLanguage == "Choose language")
        #expect(TranslationBannerText.untranslatedMessage(.unsupported("fi"))
            == "This book looks like Finnish, which can't be translated yet. If that's wrong, choose the book's language.")
        #expect(TranslationBannerText.untranslatedMessage(.unknown)
            == "The book's language couldn't be detected. Choose it to translate the book.")

        var opened = 0
        let banners = TranslationBanners(
            banner: .none, translatable: false, detection: .unsupported("fi"), barsVisible: true, palette: Self.palette,
            onRetry: {}, onChooseLanguage: { opened += 1 })
        banners.onChooseLanguage()
        #expect(opened == 1)
    }

    @Test("with VoiceOver a new failure is announced once")
    func announcement() {
        #expect(TranslationBannerText.announcement(from: Banner.none, to: Self.transient("No network")) == "Translation failed. No network")
        #expect(TranslationBannerText.announcement(from: .translating(4), to: Self.transient("No network")) != nil)
        #expect(TranslationBannerText.announcement(from: Self.transient("No network"), to: Self.transient("No network")) == nil)
        #expect(TranslationBannerText.announcement(from: Self.transient("No network"), to: Self.transient("Disk full")) != nil)
        #expect(TranslationBannerText.announcement(from: Self.transient("No network"), to: Banner.none) == nil)
        #expect(TranslationBannerText.announcement(from: Banner.none, to: .translating(10)) == nil)
        #expect(TranslationBannerText.announcement(from: Banner.none, to: .preparing(nil)) == nil)
    }

    @Test("with VoiceOver System's needs-download banner is announced once, as failures are")
    func needsDownloadAnnouncement() {
        let message = "System translation needs the English and German languages — tap Download"
        #expect(TranslationBannerText.announcement(from: Banner.none, to: Self.needsDownload) == message)
        #expect(TranslationBannerText.announcement(from: .translating(0), to: Self.needsDownload) == message)
        #expect(TranslationBannerText.announcement(from: Self.needsDownload, to: Self.needsDownload) == nil)
        #expect(TranslationBannerText.announcement(from: Self.needsDownload, to: .translating(0)) == nil)
        #expect(TranslationBannerText.announcement(from: Self.needsDownload, to: Self.persistent)
            == "Translation failed. DeepL API key isn't set — tap Switch translator to add it")
    }

    /// The card's measured parts at `size` in a screen `width` wide.
    @MainActor
    private struct CardParts {
        let eyebrow: CGFloat
        let body: CGFloat
        /// Each button's label, wrapped in a row of its own, in the card's order.
        let buttons: [CGFloat]
        /// Each button's label on one line.
        let buttonLine: CGFloat

        init(_ card: TranslationBannerText.Card, width: CGFloat, size: DynamicTypeSize) {
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
            let inner = width - 2 * 12 - 2 * 14
            eyebrow = Hosted.textHeight(
                card.eyebrow, ChromeFonts.monoUIFont(11, weight: .regular, traits: traits), kern: 0.5, width: inner)
            body = Hosted.textHeight(
                card.message, ChromeFonts.serifUIFont(13, weight: .regular, italic: false, traits: traits), width: inner)
            buttons = card.actions.map { action in
                let (title, weight): (String, ChromeFonts.Weight) = switch action {
                case .retry: (TranslationBannerText.retry, .medium)
                case .download: (TranslationBannerText.download, .medium)
                case .switchTranslator: (TranslationBannerText.switchTranslator, .regular)
                }
                return Hosted.textHeight(title, ChromeFonts.monoUIFont(12, weight: weight, traits: traits), width: inner - 2 * 16)
            }
            buttonLine = ceil(ChromeFonts.monoUIFont(12, weight: .medium, traits: traits).lineHeight)
        }

        /// The card's least height with the buttons stacked, each in a row of its own.
        var stacked: CGFloat {
            10 + eyebrow + 2 + body + 10 + buttons.map { 7 + $0 + 7 }.reduce(0, +) + 8 * CGFloat(buttons.count - 1) + 10
        }

        /// The card's height with the buttons side by side on one line.
        var oneRow: CGFloat { 10 + eyebrow + 2 + body + 10 + (7 + buttonLine + 7) + 10 }
    }

    private static let failureCard = TranslationBannerText.card(.failed(
        message: "No internet connection. Connect and try again.", short: "x", persistent: false))!
    private static let downloadCard = TranslationBannerText.card(.needsDownload(
        message: "System translation needs the Ukrainian and Portuguese languages — tap Download"))!

    @Test("at the largest text size on the narrowest phone the card's eyebrow, message and both buttons are whole; the buttons stack",
          arguments: [CGFloat(320), 375])
    func errorBannerAtLargestSize(width: CGFloat) {
        for card in [Self.failureCard, Self.downloadCard] {
            let size = Hosted.size(
                TranslationErrorBanner(card: card, palette: Self.palette, onAction: { _ in }), width: width,
                dynamicType: Self.largest)
            let parts = CardParts(card, width: width, size: Self.largest)
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(Self.largest))
            let monoLine = ChromeFonts.monoUIFont(11, weight: .regular, traits: traits).lineHeight
            #expect(parts.eyebrow > 1.5 * monoLine)  // the eyebrow needs two lines here: cutting it to one shows
            // "Switch translator" needs two lines here: cut to one, or squeezed beside the other, shows.
            #expect(parts.buttons.last! > 1.5 * parts.buttonLine)
            #expect(size.width <= width, "\(card.eyebrow) at \(width) pt")
            #expect(size.height >= parts.stacked - 1, "\(card.eyebrow) at \(width) pt")
        }
    }

    @Test("at the default text size the card's two buttons share one row")
    func errorBannerButtonsShareARow() {
        for card in [Self.failureCard, Self.downloadCard] {
            let size = Hosted.size(
                TranslationErrorBanner(card: card, palette: Self.palette, onAction: { _ in }), width: 393,
                dynamicType: .large)
            let parts = CardParts(card, width: 393, size: .large)
            #expect(size.width <= 393)
            #expect(abs(size.height - parts.oneRow) <= 2, "\(card.eyebrow): \(size.height) vs \(parts.oneRow)")
        }
    }

    @Test("the compact pill stays one line inside the narrowest phone at every text size; its text keeps all the width it can",
          arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5])
    func compactPillLabels(size: DynamicTypeSize) {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let font = ChromeFonts.monoUIFont(TranslationBannerMetrics.labelSize, weight: .regular, traits: traits)
        let longest = Banner.failed(
            message: "System (Apple) doesn't support HI-LATN→ZH on this device — tap Switch translator",
            short: "System (Apple) doesn't support HI-LATN→ZH", persistent: true)
        for width in [CGFloat(320), 375] {
            for banner in [longest, Self.needsDownload] {
                let pill = TranslationBannerText.compactPill(banner)!
                let measured = Hosted.size(
                    TranslationErrorPill(pill: pill, palette: Self.palette, onTap: {}), width: width, dynamicType: size)
                let label = Hosted.textWidth(pill.label, font, kern: TranslationBannerMetrics.labelKern)
                let place = "\(pill.label) at \(width) pt, \(size)"
                #expect(measured.width <= width, "\(place)")
                // The text is never squeezed to nothing: it takes its whole width or the screen's (less
                // what truncating at a whole character leaves: under two characters with the "…").
                let truncation = Hosted.textWidth("MM", font, kern: TranslationBannerMetrics.labelKern)
                let whole = label + 2 * TranslationBannerMetrics.pillHorizontal
                #expect(measured.width >= (whole <= width ? whole - 1 : width - truncation), "\(place)")
                // One line (a wrapped label would need two).
                #expect(measured.height < 2 * TranslationBannerMetrics.pillVertical + 2 * font.lineHeight, "\(place)")
            }
        }
    }

    @Test("at the largest text size Choose language wraps inside a narrow screen instead of running off it or being cut")
    func untranslatedBannerAtLargestSize() {
        let width: CGFloat = 320
        let detection = SourceDetection.unknown
        let size = Hosted.size(
            UntranslatedBannerView(detection: detection, palette: Self.palette, onChoose: {}), width: width,
            dynamicType: Self.largest)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(Self.largest))
        let inner = width - 2 * 12 - 2 * 14
        let eyebrow = Hosted.textHeight(
            TranslationBannerText.untranslatedEyebrow, ChromeFonts.monoUIFont(11, weight: .regular, traits: traits),
            kern: 0.5, width: inner)
        let body = Hosted.textHeight(
            TranslationBannerText.untranslatedMessage(detection),
            ChromeFonts.serifUIFont(13, weight: .regular, italic: false, traits: traits), width: inner)
        let buttonFont = ChromeFonts.monoUIFont(12, weight: .medium, traits: traits)
        let button = Hosted.textHeight(TranslationBannerText.chooseLanguage, buttonFont, width: inner - 2 * 16)
        #expect(button > 1.5 * buttonFont.lineHeight)  // it needs two lines here: cutting it to one shows
        #expect(size.width <= width)
        #expect(size.height >= 10 + eyebrow + 2 + body + 10 + (7 + button + 7) + 10 - 1)
    }

    @Test("each banner that takes touches reports its own frame as reader chrome (the untranslated banner, the progress pill, the failure card, the compact pill), below the stack's top gap; the fallback strip, which lets taps through, and no banner report none")
    func bannersAreChrome() async throws {
        let notice = "Translated by Offline HQ (System unavailable)"
        let cases: [(name: String, banners: TranslationBanners, count: Int)] = [
            ("untranslated", TranslationBanners(
                banner: .none, translatable: false, detection: .unsupported("fi"), barsVisible: true,
                palette: Self.palette, onRetry: {}, onChooseLanguage: {}), 1),
            ("pill", Self.banners(.translating(5), bars: true), 1),
            ("card", Self.banners(Self.transient("No network"), bars: true), 1),
            ("compact pill", Self.banners(Self.transient("No network"), bars: false), 1),
            ("strip", Self.banners(.none, bars: true, notice: notice), 0),
            ("none", Self.banners(.none, bars: true), 0),
        ]
        let strip = try #require(cases.first { $0.name == "strip" })
        #expect(strip.banners.fallbackStrip == notice, "the strip shows in its case")
        for item in cases {
            let probe = try await ChromeFrameProbe.measure(item.banners.frame(width: 390))
            #expect(probe.frames.count == item.count, "\(item.name): \(probe.frames)")
            for frame in probe.frames {
                // An area, not a point.
                #expect(frame.width > 40, "\(item.name): \(frame)")
                #expect(frame.height > 10, "\(item.name): \(frame)")
                // Its own frame, not the stack's padding above it.
                #expect(abs(frame.minY - (probe.container.minY + TranslationBannerMetrics.stackTop)) < 0.5,
                        "\(item.name): \(frame) in \(probe.container)")
            }
        }
    }
}

/// Hosts a view in a window and reads the `ReaderChromeFrames` it reports, and its own frame (both
/// in window coordinates).
@MainActor
enum ChromeFrameProbe {
    final class Box {
        var frames: [CGRect] = []
        var container: CGRect = .zero
    }

    static func measure<V: View>(_ view: V, size: CGSize = CGSize(width: 390, height: 844)) async throws
        -> (frames: [CGRect], container: CGRect)
    {
        let box = Box()
        let root = VStack(spacing: 0) {
            view.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { box.container = $0 }
            Spacer(minLength: 0)
        }
        .onPreferenceChange(ReaderChromeFrames.self) { box.frames = $0 }
        // Read while the window is up: the bench's teardown (controller taken off) can change both.
        var measured: (frames: [CGRect], container: CGRect) = ([], .zero)
        try await HostedTree.host(UIHostingController(rootView: root), size: size) { tree in
            await tree.pump(passes: 40)
            measured = (box.frames, box.container)
        }
        return measured
    }
}

/// Sizes of SwiftUI views and texts, measured the way the app draws them.
@MainActor
enum Hosted {
    /// The size `view` takes when offered `width` and any height, at `dynamicType`.
    static func size<V: View>(_ view: V, width: CGFloat, dynamicType: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, dynamicType))
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    /// The height `text` needs in `font` at `width`, every line.
    static func textHeight(_ text: String, _ font: UIFont, kern: CGFloat = 0, width: CGFloat) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: font, .kern: kern]).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
    }

    /// The width `text` takes in `font` on one line.
    static func textWidth(_ text: String, _ font: UIFont, kern: CGFloat = 0) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: font, .kern: kern]).size().width)
    }
}
