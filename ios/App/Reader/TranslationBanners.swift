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

    /// What VoiceOver reads on the compact failure pill besides "Retry": the whole message.
    static func failureValue(_ message: String) -> String {
        "Translation failed. \(message)"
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

    /// What VoiceOver says when the banner changes from `old` to `new`: a new failure once, nothing
    /// else (the pill's percentages would talk over the reading).
    static func announcement(from old: ReaderTranslationModel.Banner?, to new: ReaderTranslationModel.Banner?) -> String? {
        guard case .failed(let message, _, _) = new, new != old else { return nil }
        return failureValue(message)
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
/// `TopCenter`): the untranslated banner (with the bars only), then the progress pill or the failure
/// (whatever the bars do). The failure has two forms (ruling R10): with the bars, the full card;
/// without them, a one-line pill that fits the room the first masthead leaves for the progress pill,
/// so a failure that persists (offline at the first open) never covers the book's first lines.
struct TranslationBanners: View {
    let banner: ReaderTranslationModel.Banner
    let translatable: Bool
    let detection: SourceDetection
    let barsVisible: Bool
    let palette: ReaderPalette
    let onRetry: () -> Void
    let onChooseLanguage: () -> Void

    /// The reader's banners for `translation`: Retry asks it to retry.
    init(
        translation: ReaderTranslationModel, barsVisible: Bool, palette: ReaderPalette,
        onChooseLanguage: @escaping () -> Void
    ) {
        self.init(
            banner: translation.banner, translatable: translation.translatable, detection: translation.detection,
            barsVisible: barsVisible, palette: palette, onRetry: { translation.retry() },
            onChooseLanguage: onChooseLanguage)
    }

    init(
        banner: ReaderTranslationModel.Banner, translatable: Bool, detection: SourceDetection, barsVisible: Bool,
        palette: ReaderPalette, onRetry: @escaping () -> Void, onChooseLanguage: @escaping () -> Void
    ) {
        self.banner = banner
        self.translatable = translatable
        self.detection = detection
        self.barsVisible = barsVisible
        self.palette = palette
        self.onRetry = onRetry
        self.onChooseLanguage = onChooseLanguage
    }

    /// The untranslated banner shows with the bars only, so it never covers the text for good.
    var showsUntranslated: Bool { !translatable && barsVisible }
    /// The progress pill, whatever the bars do.
    var pill: TranslationBannerText.Pill? { TranslationBannerText.pill(banner) }
    /// The failure's message, whatever the bars do. Until Plan 2C Task 8 draws them, System's
    /// needs-download banner shows as a failure too (its Retry asks the system again).
    var failure: String? {
        switch banner {
        case .failed(let message, _, _), .needsDownload(let message): message
        case .none, .preparing, .translating: nil
        }
    }

    /// The failure's full card, while the bars show.
    var errorCard: TranslationErrorBanner? {
        guard let failure, barsVisible else { return nil }
        return TranslationErrorBanner(message: failure, palette: palette, onRetry: onRetry)
    }

    /// The failure's compact pill, while the bars are hidden.
    var errorPill: TranslationErrorPill? {
        guard let failure, !barsVisible else { return nil }
        return TranslationErrorPill(message: failure, palette: palette, onRetry: onRetry)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsUntranslated {
                UntranslatedBannerView(detection: detection, palette: palette, onChoose: onChooseLanguage)
                    .padding(.top, TranslationBannerMetrics.stackTop)
            }
            if let pill {
                TranslationPillView(pill: pill, palette: palette)
                    .padding(.top, TranslationBannerMetrics.stackTop)
            }
            if let errorCard {
                errorCard.padding(.top, TranslationBannerMetrics.stackTop)
            }
            if let errorPill {
                errorPill.padding(.top, TranslationBannerMetrics.stackTop)
            }
        }
        .frame(maxWidth: .infinity)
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

/// The failure while the bars are hidden (ruling R10): one line, "TRANSLATION FAILED" and a Retry chip
/// in a pill with the progress pill's paddings, so it is never taller than the room the first masthead
/// leaves for that pill (its chip is a Mono 11 line plus 4 pt; the progress pill's track adds 8). When
/// the text and the chip do not fit on one line (an accessibility size on a phone), the chip stays
/// alone. The whole pill is the Retry button; VoiceOver reads "Retry" and the full message.
struct TranslationErrorPill: View {
    static let chipHorizontal: CGFloat = 8
    static let chipVertical: CGFloat = 2

    let message: String
    let palette: ReaderPalette
    let onRetry: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        ZStack { retryButton }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("translation_error_pill")
    }

    private var retryButton: some View {
        Button(action: onRetry) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    label
                    chip
                }
                chip
            }
            .padding(.horizontal, TranslationBannerMetrics.pillHorizontal)
            .padding(.vertical, TranslationBannerMetrics.pillVertical)
            .background(Capsule().fill(Color(palette.bg2)))
            .overlay(Capsule().strokeBorder(Color(palette.edge), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TranslationBannerText.retry)
        .accessibilityValue(TranslationBannerText.failureValue(message))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("translation_retry")
    }

    private var label: some View {
        Text(TranslationBannerText.failedEyebrow)
            .font(ChromeFonts.mono(TranslationBannerMetrics.labelSize, dynamicType: dynamicType))
            .kerning(TranslationBannerMetrics.labelKern)
            .foregroundStyle(Color(palette.ink3))
            .lineLimit(1)
            .fixedSize()
    }

    private var chip: some View {
        Text(TranslationBannerText.retry)
            .font(ChromeFonts.mono(TranslationBannerMetrics.labelSize, weight: .medium, dynamicType: dynamicType))
            .foregroundStyle(Color(palette.bg))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Self.chipHorizontal)
            .padding(.vertical, Self.chipVertical)
            .background(Capsule().fill(Color(palette.accent)))
    }
}

/// `TranslationErrorBanner` without "Switch translator" ("Differs" 2): the eyebrow, the message and
/// Retry. Every label wraps rather than truncates; Retry keeps its whole width.
struct TranslationErrorBanner: View {
    let message: String
    let palette: ReaderPalette
    let onRetry: () -> Void

    var body: some View {
        BannerCard(eyebrow: TranslationBannerText.failedEyebrow, message: message, palette: palette) {
            BannerButton(title: TranslationBannerText.retry, id: "translation_retry", palette: palette, action: onRetry)
        }
        .accessibilityIdentifier("translation_error_banner")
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

/// A filled accent button (Retry, Choose language): radius 8, padding 16 × 7, Mono Medium 12 in `bg`.
/// Its label is never cut: it wraps between words when a large text size leaves no room ("Choose
/// language" on a narrow phone).
private struct BannerButton: View {
    let title: String
    let id: String
    let palette: ReaderPalette
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ChromeFonts.mono(12, weight: .medium, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.bg))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(palette.accent)))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
