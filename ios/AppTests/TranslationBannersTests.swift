import MirrolitCore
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
            #expect(TranslationBanners(translation: model, barsVisible: true, palette: Self.palette, onChooseLanguage: {})
                .pill?.label == "Preparing translation… 12%")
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

            let shown = TranslationBanners(translation: model, barsVisible: true, palette: Self.palette, onChooseLanguage: {})
            #expect(shown.pill == nil)
            let card = try #require(shown.errorCard)
            #expect(card.message == "No internet connection.")
            #expect(shown.errorPill == nil)
            var before = model.engineRetries
            card.onRetry()
            #expect(model.engineRetries == before + 1)

            let hidden = TranslationBanners(translation: model, barsVisible: false, palette: Self.palette, onChooseLanguage: {})
            #expect(hidden.errorCard == nil)
            let pill = try #require(hidden.errorPill)
            #expect(pill.message == "No internet connection.")
            before = model.engineRetries
            pill.onRetry()
            #expect(model.engineRetries == before + 1)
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
        #expect(banners(Self.transient("x"), translatable: true, bars: false).failure == "x")
        // Until Task 8 draws it, System's needs-download banner shows as a failure; it has no pill.
        #expect(banners(.needsDownload(message: "n"), translatable: true, bars: true).failure == "n")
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

    @Test("at the largest text size on a narrow screen TRANSLATION FAILED, the message and Retry are whole")
    func errorBannerAtLargestSize() {
        let width: CGFloat = 320
        let message = "No internet connection. Connect and try again."
        let size = Hosted.size(
            TranslationErrorBanner(message: message, palette: Self.palette, onRetry: {}), width: width,
            dynamicType: Self.largest)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(Self.largest))
        let inner = width - 2 * 12 - 2 * 14
        let eyebrow = Hosted.textHeight(
            TranslationBannerText.failedEyebrow, ChromeFonts.monoUIFont(11, weight: .regular, traits: traits), kern: 0.5,
            width: inner)
        let body = Hosted.textHeight(
            message, ChromeFonts.serifUIFont(13, weight: .regular, italic: false, traits: traits), width: inner)
        let retry = Hosted.textHeight(
            TranslationBannerText.retry, ChromeFonts.monoUIFont(12, weight: .medium, traits: traits), width: .greatestFiniteMagnitude)
        let monoLine = ChromeFonts.monoUIFont(11, weight: .regular, traits: traits).lineHeight
        #expect(eyebrow > 1.5 * monoLine)  // the eyebrow needs two lines here: cutting it to one shows
        #expect(size.width <= width)
        #expect(size.height >= 10 + eyebrow + 2 + body + 10 + (7 + retry + 7) + 10 - 1)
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
}
