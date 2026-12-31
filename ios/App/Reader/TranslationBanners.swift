import MirrolitCore
import SwiftUI
import UIKit

/// What the banners over the top of the reader say (`ReaderScreen.kt:428-470`, `ReaderChrome.kt:344-556`;
/// notes §2, §5.5), as plain values: the views below only draw them.
enum TranslationBannerText {
    /// The progress pill's label and the percentage its track shows (nil: no track).
    struct Pill: Equatable {
        let label: String
        let progress: Int?
    }

    static let failedEyebrow = "TRANSLATION FAILED"
    static let retry = "Retry"
    static let switchTranslator = "Switch translator"
    /// System (Apple)'s languages are not downloaded ("Differs from Android" 2): the card's eyebrow,
    /// its button, and the compact pill's label.
    static let systemEyebrow = "SYSTEM TRANSLATION"
    static let download = "Download"
    static let notDownloadedPill = "LANGUAGES NOT DOWNLOADED"
    /// The pill after iOS's sheet closed with the languages still missing, beside its Download.
    static let waitingPill = "LANGUAGES NOT DOWNLOADED YET"
    /// What VoiceOver calls the needs-download pill's tap (it shows the bars, and with them the card).
    static let showControls = "Show controls"

    /// What VoiceOver reads on the compact failure pill besides its action: the whole message.
    static func failureValue(_ message: String) -> String {
        "Translation failed. \(message)"
    }

    /// A button of the full card.
    enum CardAction: Hashable {
        case retry, download, switchTranslator
    }

    /// The full card, shown while the bars show: its eyebrow, message and buttons in order.
    struct Card: Equatable {
        let eyebrow: String
        let message: String
        let actions: [CardAction]
    }

    /// What a tap on the compact pill does (it has one action).
    enum PillAction: Equatable {
        /// A failure Retry may cure.
        case retry
        /// Shows the bars, and with them the card: for a persistent failure (Retry would only repeat
        /// it) the card's Switch translator (the user's answer of 2026-12-23; until then the tap opened
        /// the picker), for System's languages not downloaded the card's Download.
        case showBars
        /// Asks for iOS's sheet again (System's languages waited for).
        case download
    }

    /// The one-line pill, shown while the bars are hidden: its label; its Retry chip (beside the
    /// label when both fit, else alone); a trailing chevron, always drawn, that shows the tap opens
    /// something (the label truncates before it); its one action and what VoiceOver reads besides
    /// that action.
    struct CompactPill: Equatable {
        let label: String
        let chip: String?
        let chevron: Bool
        let action: PillAction
        let accessibilityValue: String
        /// The label says what the reader must know: it is truncated beside the chip, never left out.
        var keepsLabel = false
    }

    /// The card for `banner`, or nil when it shows none: a failure has Retry and Switch translator;
    /// System's needs-download banner Download and Switch translator.
    static func card(_ banner: ReaderTranslationModel.Banner) -> Card? {
        switch banner {
        case .failed(let message, _, _):
            Card(eyebrow: failedEyebrow, message: message, actions: [.retry, .switchTranslator])
        case .needsDownload(let message, _):
            Card(eyebrow: systemEyebrow, message: message, actions: [.download, .switchTranslator])
        case .none, .preparing, .translating:
            nil
        }
    }

    /// The compact pill for `banner`, or nil when it shows none: "TRANSLATION FAILED" + Retry for a
    /// failure Retry may cure (R10a), or its short text in place of the eyebrow when it has one of its
    /// own (System's failures: the reason is read without the bars); the short text and a chevron for a persistent one, its tap the
    /// bars (and the card's Switch translator); "LANGUAGES NOT DOWNLOADED" for System's languages, its
    /// tap the bars; after iOS's sheet closed without them, "… YET" + Download, its tap the sheet again.
    static func compactPill(_ banner: ReaderTranslationModel.Banner) -> CompactPill? {
        switch banner {
        case .failed(let message, let short, false):
            CompactPill(
                label: short == message ? failedEyebrow : short, chip: retry, chevron: false, action: .retry,
                accessibilityValue: failureValue(message), keepsLabel: short != message)
        case .failed(let message, let short, true):
            CompactPill(
                label: short, chip: nil, chevron: true, action: .showBars,
                accessibilityValue: failureValue(message))
        case .needsDownload(let message, waiting: true):
            CompactPill(
                label: waitingPill, chip: download, chevron: false, action: .download, accessibilityValue: message,
                keepsLabel: true)
        case .needsDownload(let message, waiting: false):
            CompactPill(
                label: notDownloadedPill, chip: nil, chevron: false, action: .showBars, accessibilityValue: message)
        case .none, .preparing, .translating:
            nil
        }
    }

    /// The fallback strip (notes §2 item 7) shows only with the bars and the translation pane, when
    /// the engine answered with another translator than the one chosen, and never together with a
    /// failure or the needs-download card.
    static func showsFallbackStrip(
        barsVisible: Bool, paneShown: Bool, banner: ReaderTranslationModel.Banner, notice: String?
    ) -> Bool {
        guard barsVisible, paneShown, notice != nil else { return false }
        return card(banner) == nil
    }
    static let untranslatedEyebrow = "NOT TRANSLATED"
    static let chooseLanguage = "Choose language"

    /// The pill for `banner`, or nil when it shows none. "Preparing translation…" has no track
    /// (Android passes it no progress); "Translating… N%" has one from 1 %.
    static func pill(_ banner: ReaderTranslationModel.Banner) -> Pill? {
        switch banner {
        case .preparing(nil): Pill(label: "Preparing translation…", progress: nil)
        case .preparing(let percent?): Pill(label: "Preparing translation… \(percent)%", progress: nil)
        case .translating(let progress) where progress <= 0: Pill(label: "Translating…", progress: nil)
        case .translating(let progress): Pill(label: "Translating… \(progress)%", progress: progress)
        case .none, .failed, .needsDownload: nil
        }
    }

    /// The untranslated banner's message for what the book was detected as.
    static func untranslatedMessage(_ detection: SourceDetection) -> String {
        if case .unsupported(let code) = detection {
            return "This book looks like \(ParagraphNoteView.languageName(code)), which can't be translated yet. If that's wrong, choose the book's language."
        }
        return "The book's language couldn't be detected. Choose it to translate the book."
    }

    /// What VoiceOver says when the banner changes from `old` to `new`: a new failure or a new
    /// needs-download banner once, nothing else (the pill's percentages would talk over the reading).
    static func announcement(from old: ReaderTranslationModel.Banner?, to new: ReaderTranslationModel.Banner?) -> String? {
        guard new != old else { return nil }
        switch new {
        case .failed(let message, _, _)?: return failureValue(message)
        case .needsDownload(let message, _)?: return message
        case .none?, .preparing?, .translating?, nil: return nil
        }
    }
}

/// The sizes of the progress pill, shared with the first chapter's masthead, which leaves room for
/// it (notes §2 rule 10: the floating banner never covers "— 1 —").
enum TranslationBannerMetrics {
    /// Above the first banner of the stack.
    static let stackTop: CGFloat = 8
    static let pillHorizontal: CGFloat = 14
    static let pillVertical: CGFloat = 6
    static let trackGap: CGFloat = 5
    static let trackSize = CGSize(width: 120, height: 3)
    static let labelSize: CGFloat = 11
    static let labelKern: CGFloat = 0.5

    /// The longest pill without a track and the longest with one.
    static let longestPills = [
        TranslationBannerText.Pill(label: "Preparing translation… 99%", progress: nil),
        TranslationBannerText.Pill(label: "Translating… 100%", progress: 100),
    ]

    /// The lowest point of any progress pill under the top of a reading area `width` wide, at the
    /// text size of `traits` (the label wraps on a narrow screen at a large size).
    static func pillBottom(width: CGFloat, traits: UITraitCollection) -> CGFloat {
        let font = ChromeFonts.monoUIFont(labelSize, weight: .regular, traits: traits)
        let inner = max(1, width - 2 * pillHorizontal)
        let heights = longestPills.map { pill in
            let label = NSAttributedString(string: pill.label, attributes: [.font: font, .kern: labelKern])
                .boundingRect(
                    with: CGSize(width: inner, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            let track = pill.progress == nil ? 0 : trackGap + trackSize.height
            return 2 * pillVertical + ceil(label.height) + track
        }
        return stackTop + (heights.max() ?? 0)
    }
}

/// The banners floating over the top of the list, centred, under the top bar (Android's column at
/// `TopCenter`): the untranslated banner (with the bars only), then the progress pill, then the
/// failure or System's needs-download banner (whatever the bars do) or else the fallback strip (with
/// the bars only). The failure has two forms (ruling R10): with the bars, the full card; without
/// them, a one-line pill that fits the room the first masthead leaves for the progress pill, so a
/// failure that persists (offline at the first open) never covers the book's first lines.
struct TranslationBanners: View {
    let banner: ReaderTranslationModel.Banner
    let translatable: Bool
    let detection: SourceDetection
    /// The fallback strip's text (`ReaderTranslationModel.notice`).
    let notice: String?
    let barsVisible: Bool
    /// `appearance.showTranslation`.
    let paneShown: Bool
    let palette: ReaderPalette
    let onRetry: () -> Void
    let onSwitchTranslator: () -> Void
    let onDownload: () -> Void
    let onShowBars: () -> Void
    let onChooseLanguage: () -> Void

    /// The reader's banners for `translation`: Retry asks it to retry, Download asks it for iOS's
    /// sheet.
    init(
        translation: ReaderTranslationModel, barsVisible: Bool, paneShown: Bool, palette: ReaderPalette,
        onSwitchTranslator: @escaping () -> Void, onShowBars: @escaping () -> Void,
        onChooseLanguage: @escaping () -> Void
    ) {
        self.init(
            banner: translation.banner, translatable: translation.translatable, detection: translation.detection,
            notice: translation.notice, barsVisible: barsVisible, paneShown: paneShown, palette: palette,
            onRetry: { translation.retry() }, onSwitchTranslator: onSwitchTranslator,
            onDownload: { translation.downloadSystemLanguages() }, onShowBars: onShowBars,
            onChooseLanguage: onChooseLanguage)
    }

    init(
        banner: ReaderTranslationModel.Banner, translatable: Bool, detection: SourceDetection, notice: String? = nil,
        barsVisible: Bool, paneShown: Bool = true, palette: ReaderPalette, onRetry: @escaping () -> Void,
        onSwitchTranslator: @escaping () -> Void = {}, onDownload: @escaping () -> Void = {},
        onShowBars: @escaping () -> Void = {}, onChooseLanguage: @escaping () -> Void
    ) {
        self.banner = banner
        self.translatable = translatable
        self.detection = detection
        self.notice = notice
        self.barsVisible = barsVisible
        self.paneShown = paneShown
        self.palette = palette
        self.onRetry = onRetry
        self.onSwitchTranslator = onSwitchTranslator
        self.onDownload = onDownload
        self.onShowBars = onShowBars
        self.onChooseLanguage = onChooseLanguage
    }

    /// The untranslated banner shows with the bars only, so it never covers the text for good.
    var showsUntranslated: Bool { !translatable && barsVisible }
    /// The progress pill, whatever the bars do.
    var pill: TranslationBannerText.Pill? { TranslationBannerText.pill(banner) }

    /// The full card (a failure, or System's needs-download banner), while the bars show.
    var errorCard: TranslationErrorBanner? {
        guard barsVisible, let card = TranslationBannerText.card(banner) else { return nil }
        return TranslationErrorBanner(card: card, palette: palette, onAction: { perform($0) })
    }

    /// The card's compact pill, while the bars are hidden.
    var errorPill: TranslationErrorPill? {
        guard !barsVisible, let pill = TranslationBannerText.compactPill(banner) else { return nil }
        return TranslationErrorPill(pill: pill, palette: palette, onTap: { perform(pill.action) })
    }

    /// The fallback strip's text, when it shows.
    var fallbackStrip: String? {
        guard TranslationBannerText.showsFallbackStrip(
            barsVisible: barsVisible, paneShown: paneShown, banner: banner, notice: notice)
        else { return nil }
        return notice
    }

    /// A button of the card.
    func perform(_ action: TranslationBannerText.CardAction) {
        switch action {
        case .retry: onRetry()
        case .download: onDownload()
        case .switchTranslator: onSwitchTranslator()
        }
    }

    /// The compact pill's tap.
    func perform(_ action: TranslationBannerText.PillAction) {
        switch action {
        case .retry: onRetry()
        case .showBars: onShowBars()
        case .download: onDownload()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsUntranslated {
                UntranslatedBannerView(detection: detection, palette: palette, onChoose: onChooseLanguage)
                    .readerChrome()
                    .padding(.top, TranslationBannerMetrics.stackTop)
            }
            if let pill {
                TranslationPillView(pill: pill, palette: palette)
                    .readerChrome()
                    .padding(.top, TranslationBannerMetrics.stackTop)
            }
            if let errorCard {
                errorCard.readerChrome().padding(.top, TranslationBannerMetrics.stackTop)
            }
            if let errorPill {
                errorPill.readerChrome().padding(.top, TranslationBannerMetrics.stackTop)
            }
            if let fallbackStrip {
                // Right under the top bar, or under a banner above it.
                TranslationFallbackStrip(text: fallbackStrip, palette: palette)
                    .padding(.top, showsUntranslated || pill != nil ? TranslationBannerMetrics.stackTop : 0)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// `TranslationFallbackStrip`: another translator than the one chosen answered; full width, `bg2`,
/// Newsreader 12 in `ink3`, no buttons. Taps go through it to the text (they toggle the bars).
struct TranslationFallbackStrip: View {
    let text: String
    let palette: ReaderPalette

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Text(text)
            .font(ChromeFonts.serif(12, dynamicType: dynamicType))
            .foregroundStyle(Color(palette.ink3))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(palette.bg2))
            .allowsHitTesting(false)
            .accessibilityIdentifier("translation_fallback_strip")
    }
}

/// `TranslationBanner`: a rounded pill, its label, and a 120 × 3 progress track from 1 %.
struct TranslationPillView: View {
    let pill: TranslationBannerText.Pill
    let palette: ReaderPalette

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(spacing: 0) {
            Text(pill.label)
                .font(ChromeFonts.mono(TranslationBannerMetrics.labelSize, dynamicType: dynamicType))
                .kerning(TranslationBannerMetrics.labelKern)
                .foregroundStyle(Color(palette.ink3))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let progress = pill.progress, progress > 0 {
                Capsule()
                    .fill(Color(palette.bg3))
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color(palette.accent))
                            .frame(width: TranslationBannerMetrics.trackSize.width * CGFloat(min(progress, 100)) / 100)
                    }
                    .frame(width: TranslationBannerMetrics.trackSize.width, height: TranslationBannerMetrics.trackSize.height)
                    .padding(.top, TranslationBannerMetrics.trackGap)
                    .animation(.easeInOut(duration: 0.25), value: progress)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, TranslationBannerMetrics.pillHorizontal)
        .padding(.vertical, TranslationBannerMetrics.pillVertical)
        .background(Capsule().fill(Color(palette.bg2)))
        .overlay(Capsule().strokeBorder(Color(palette.edge), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("translation_banner")
    }
}

/// The card while the bars are hidden (ruling R10): one line in a pill with the progress pill's
/// paddings, so it is never taller than the room the first masthead leaves for that pill (its chip is
/// a Mono 11 line plus 4 pt; the progress pill's track adds 8). The whole pill is one button with one
/// action (`TranslationBannerText.compactPill`): "TRANSLATION FAILED" and a Retry chip, the chip
/// alone when both do not fit (an accessibility size on a phone); a reason or "LANGUAGES NOT DOWNLOADED
/// YET" keeps its place beside the chip, truncated at its end (`keepsLabel`); a persistent failure's short text
/// and a chevron that is always drawn (the text truncates at its end before it, never wraps), the
/// same at every width, which shows the bars and the card's Switch translator; "LANGUAGES NOT
/// DOWNLOADED", which shows the bars. VoiceOver reads the action
/// and the full message.
struct TranslationErrorPill: View {
    static let chipHorizontal: CGFloat = 8
    static let chipVertical: CGFloat = 2
    /// Between the persistent failure's text and its chevron.
    static let chevronGap: CGFloat = 6

    let pill: TranslationBannerText.CompactPill
    let palette: ReaderPalette
    let onTap: () -> Void
    /// Tests: the chevron's frame in the window, after each layout.
    var onChevronFrame: ((CGRect) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicType

    /// The button's VoiceOver label and identifier: the retry identifier stays on what retries.
    static func control(_ action: TranslationBannerText.PillAction) -> (label: String, id: String) {
        switch action {
        case .retry: (TranslationBannerText.retry, "translation_retry")
        case .showBars: (TranslationBannerText.showControls, "translation_show_bars")
        case .download: (TranslationBannerText.download, "translation_system_download")
        }
    }

    var body: some View {
        ZStack { button }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("translation_error_pill")
    }

    private var button: some View {
        let control = Self.control(pill.action)
        return Button(action: onTap) {
            content
                .padding(.horizontal, TranslationBannerMetrics.pillHorizontal)
                .padding(.vertical, TranslationBannerMetrics.pillVertical)
                .background(Capsule().fill(Color(palette.bg2)))
                .overlay(Capsule().strokeBorder(Color(palette.edge), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(control.label)
        .accessibilityValue(pill.accessibilityValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(control.id)
    }

    @ViewBuilder
    private var content: some View {
        if let chipText = pill.chip {
            // Retry is what the pill is for: alone when "TRANSLATION FAILED" does not fit beside it. A
            // reason is truncated instead.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    label.fixedSize()
                    chip(chipText)
                }
                if pill.keepsLabel {
                    HStack(spacing: 8) {
                        label
                        chip(chipText).layoutPriority(1)
                    }
                } else {
                    chip(chipText)
                }
            }
        } else if pill.chevron {
            HStack(spacing: Self.chevronGap) {
                label
                chevron
            }
        } else {
            label
        }
    }

    /// Shows that the tap opens something; never squeezed out by the text.
    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(ChromeFonts.mono(TranslationBannerMetrics.labelSize, weight: .medium, dynamicType: dynamicType))
            .foregroundStyle(Color(palette.ink3))
            .fixedSize()
            .layoutPriority(1)
            .accessibilityHidden(true)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onChevronFrame?($0) }
    }

    private var label: some View {
        Text(pill.label)
            .font(ChromeFonts.mono(TranslationBannerMetrics.labelSize, dynamicType: dynamicType))
            .kerning(TranslationBannerMetrics.labelKern)
            .foregroundStyle(Color(palette.ink3))
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(ChromeFonts.mono(TranslationBannerMetrics.labelSize, weight: .medium, dynamicType: dynamicType))
            .foregroundStyle(Color(palette.onAccent))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Self.chipHorizontal)
            .padding(.vertical, Self.chipVertical)
            .background(Capsule().fill(Color(palette.accent)))
    }
}

/// `TranslationErrorBanner`, while the bars show: the eyebrow, the message and the buttons of
/// `TranslationBannerText.card` — Retry or Download (filled), then Switch translator (outlined). The
/// buttons share a row when both fit whole, else each takes a row of its own; every label wraps
/// rather than truncates.
struct TranslationErrorBanner: View {
    let card: TranslationBannerText.Card
    let palette: ReaderPalette
    let onAction: (TranslationBannerText.CardAction) -> Void

    var body: some View {
        BannerCard(eyebrow: card.eyebrow, message: card.message, palette: palette) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
        .accessibilityIdentifier("translation_error_banner")
    }

    /// The button drawn for `action`: its title, identifier and style.
    static func button(_ action: TranslationBannerText.CardAction) -> (title: String, id: String, style: BannerButtonStyle) {
        switch action {
        case .retry: (TranslationBannerText.retry, "translation_retry", .filled)
        case .download: (TranslationBannerText.download, "translation_system_download", .filled)
        case .switchTranslator: (TranslationBannerText.switchTranslator, "translation_switch", .outlined)
        }
    }

    private var buttons: some View {
        ForEach(card.actions, id: \.self) { action in
            let button = Self.button(action)
            BannerButton(title: button.title, id: button.id, style: button.style, palette: palette) { onAction(action) }
        }
    }
}

/// `UntranslatedBanner`: the book's language is unsupported or unknown; "Choose language" opens the
/// picker on FROM.
struct UntranslatedBannerView: View {
    let detection: SourceDetection
    let palette: ReaderPalette
    let onChoose: () -> Void

    var body: some View {
        BannerCard(
            eyebrow: TranslationBannerText.untranslatedEyebrow, message: TranslationBannerText.untranslatedMessage(detection),
            palette: palette
        ) {
            BannerButton(
                title: TranslationBannerText.chooseLanguage, id: "untranslated_choose_language", palette: palette,
                action: onChoose)
        }
        .accessibilityIdentifier("untranslated_banner")
    }
}

/// The error and untranslated banners' card: at most 520 pt wide, 12 pt from the sides, radius 12,
/// `bg2` with a 1 pt edge; Mono 11 eyebrow, Newsreader 13 message, a button row.
private struct BannerCard<Button: View>: View {
    let eyebrow: String
    let message: String
    let palette: ReaderPalette
    @ViewBuilder let button: () -> Button

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(eyebrow)
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .kerning(0.5)
                .foregroundStyle(Color(palette.ink3))
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(ChromeFonts.serif(13, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            button()
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(palette.bg2)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.edge), lineWidth: 1))
        .frame(maxWidth: 520)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
    }
}

/// A banner button's look: filled (Retry, Download, Choose language) or outlined (Switch translator).
enum BannerButtonStyle: Equatable {
    case filled, outlined
}

/// A banner button, radius 8, padding 16 × 7: filled (Mono Medium 12 in `onAccent` on `accent`) or
/// outlined (Mono 12 in `ink2`, a 1 pt `edge` line). Its label is never cut: it wraps between words
/// when a large text size leaves no room ("Choose language" on a narrow phone).
private struct BannerButton: View {
    let title: String
    let id: String
    var style = BannerButtonStyle.filled
    let palette: ReaderPalette
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ChromeFonts.mono(12, weight: style == .filled ? .medium : .regular, dynamicType: dynamicType))
                .foregroundStyle(Color(style == .filled ? palette.onAccent : palette.ink2))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(style == .filled ? Color(palette.accent) : .clear))
                .overlay {
                    if style == .outlined {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(Color(palette.edge), lineWidth: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
