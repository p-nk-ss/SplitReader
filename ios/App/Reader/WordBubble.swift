import MirrolitCore
import SwiftUI

/// What the word bubble shows for a selection (`TranslationBubble`, `ReaderPane.kt:141-270`; reader
/// notes §7.3): the header, the selected text and the body by the translation's state. The bubble
/// shows the text a state carries and composes none of its own (a failure's message comes from the
/// use case, `SelectionText.lookup` or `SelectionTranslator`). No Save and no Listen until Phase 4
/// ("Differs" 2).
struct WordBubbleContent: Equatable {
    enum Body: Equatable {
        /// A handle is being dragged: "Release to translate".
        case pending(String)
        /// A spinner beside "Translating…" or "Downloading language model… N%".
        case progress(String)
        /// The translation, and the fallback line when another translator answered.
        case ready(text: String, notice: String?)
        /// Why there is no translation.
        case failed(String)

        /// What the body says, in order.
        var text: String {
            switch self {
            case .pending(let s), .progress(let s), .failed(let s): s
            case .ready(let text, let notice): [text, notice].compactMap { $0 }.joined(separator: "\n")
            }
        }
    }

    /// "WORD" or "SENTENCE".
    let header: String
    let selected: String
    let body: Body

    /// The bubble for `s`. `source` and `target` are the reader's languages: the fallback line names
    /// them as the reader's fallback strip does (Kotlin passes the reader's `sourceLang` and
    /// `targetLang`); with no source (an untranslatable book, never translated) there is no line.
    static func make(_ s: WordSelection, source: Language?, target: Language) -> WordBubbleContent {
        let body: Body = switch s.translation {
        case .pending:
            .pending("Release to translate")
        case .translating(let progress?) where progress.isFinite:
            // Kotlin `(it * 100).toInt()`: truncated; clamped to 0…100 here (`Int` traps past its range).
            .progress("Downloading language model… \(Int(min(max(progress, 0), 1) * 100))%")
        case .translating:
            // No progress, or one that is not a number.
            .progress("Translating…")
        case .ready(let text, let note):
            .ready(text: text, notice: note.flatMap { note in
                source.map {
                    ReaderTranslationModel.fallbackNoticeText(
                        requested: note.requested, servedBy: note.servedBy, reason: note.reason, source: $0, target: target)
                }
            })
        case .failed(let message):
            .failed(message)
        }
        return WordBubbleContent(header: s.type == .word ? "WORD" : "SENTENCE", selected: s.word, body: body)
    }

    /// What VoiceOver says when the bubble goes from `old` to `new`: the whole bubble when it appears,
    /// the body when it becomes a translation or a failure; nothing for a drag's "Release to
    /// translate", a progress, or the bubble going.
    static func announcement(from old: WordBubbleContent?, to new: WordBubbleContent?) -> String? {
        guard let new else { return nil }
        guard let old else { return "\(new.header): \(new.selected). \(new.body.text)" }
        switch new.body {
        case .ready, .failed:
            return new.body != old.body ? new.body.text : nil
        case .pending, .progress:
            return nil
        }
    }
}

/// The bubble (reader notes §7.3): `bg2`, a 1 pt `edge`, radius 14, 16 pt inside, 10 pt between
/// the parts. Header and Close, the selected text (6 lines at most), a rule, the body. Taps on it
/// never reach the list (its filled background takes them). At large text sizes the part under the
/// header scrolls inside `maxHeight`. Every part has its own accessibility id; the container's
/// (`reader_word_popup`) only contains them.
struct WordBubble: View {
    let content: WordBubbleContent
    let palette: ReaderPalette
    /// The bubble's height limit (half the reader).
    let maxHeight: CGFloat
    let onClose: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    static let maxWidth: CGFloat = 520
    static let outerPadding: CGFloat = 16
    static let innerPadding: CGFloat = 16
    static let spacing: CGFloat = 10
    static let radius: CGFloat = 14
    static let selectedLines = 6
    static let translationLines = 8

    var body: some View {
        HeightCap(cap: maxHeight) {
            VStack(alignment: .leading, spacing: Self.spacing) {
                header
                // Below the header: whole when it fits, otherwise scrolling in what is left.
                ViewThatFits(in: .vertical) {
                    details
                    ScrollView { details }
                }
            }
            .padding(Self.innerPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(RoundedRectangle(cornerRadius: Self.radius).fill(Color(palette.bg2)))
        .overlay(RoundedRectangle(cornerRadius: Self.radius).strokeBorder(Color(palette.edge), lineWidth: 1))
        // Android's `clickable {}`: a touch on the bubble never reaches the list. What guarantees it
        // is the list's hit test, which finds nothing under the reader's chrome, the bubble included
        // (`ReaderChromeFrames`, `ReaderCollectionView.hitTest`). This UIKit view was Task 7's answer
        // to an iPad hit test that went through the card; Task 8 measured that such a view behind the
        // footer did not become the hit view there, and the bubble's smoke checks passed on the iPad
        // without it. Whether it is still needed is an open follow-up; it is kept until then.
        .background(TouchBlocker().clipShape(RoundedRectangle(cornerRadius: Self.radius)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader_word_popup")
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(content.header)
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .kerning(0.5)
                .foregroundStyle(Color(palette.accent))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("word_popup_header")
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Color(palette.ink3))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("word_popup_close")
            // The 44 pt target reaches into the padding, not the text below it.
            .padding(.vertical, -12)
            .padding(.trailing, -10)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            Text(content.selected)
                .font(ChromeFonts.serif(15, weight: .medium, italic: true, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink))
                .lineLimit(Self.selectedLines)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("word_popup_text")
            rule
            bodyView
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("word_popup_body")
        }
    }

    @ViewBuilder
    private var bodyView: some View {
        switch content.body {
        case .pending(let text):
            Text(text)
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink3))
                .fixedSize(horizontal: false, vertical: true)
        case .progress(let text):
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Color(palette.ink3))
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                Text(text)
                    .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink3))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .ready(let text, let notice):
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .font(ChromeFonts.serif(14, italic: true, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink2))
                    .lineLimit(Self.translationLines)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                if let notice {
                    Text(notice)
                        .font(ChromeFonts.serif(11, dynamicType: dynamicType))
                        .foregroundStyle(Color(palette.ink3))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .failed(let message):
            Text(message)
                .font(ChromeFonts.serif(14, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink3))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rule: some View {
        Rectangle().fill(Color(palette.edge)).frame(height: 1).accessibilityHidden(true)
    }
}

/// A plain UIKit view that takes the touches on its area (it is the hit view), so nothing under it,
/// the reader's list included, sees them. Hidden from accessibility.
private struct TouchBlocker: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// Offers its one subview at most `cap` points of height and takes the subview's own size: a
/// height limit that does not grow a short bubble to the limit (as `frame(maxHeight:)` would).
private struct HeightCap: Layout {
    let cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: min(proposal.height ?? cap, cap)))
        return CGSize(width: size.width, height: min(size.height, cap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The reader's bottom chrome, laid over the list (never resizing it, never moving its text): the
/// word bubble above the footer while the bars show, at the bottom safe-area edge while they are
/// hidden ("Differs" 3), at most 520 pt wide, 16 pt from the edges, at most half the reader high.
/// The bubble's identity follows "a selection is shown", so a re-press replaces its content without
/// animating it out and in.
struct ReaderBottomChrome<Bubble: View, Footer: View>: ViewModifier {
    let bubbleShown: Bool
    let barsVisible: Bool
    @ViewBuilder let bubble: (_ maxHeight: CGFloat) -> Bubble
    @ViewBuilder let footer: () -> Footer

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            GeometryReader { proxy in
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if bubbleShown {
                        bubble(max(0, proxy.size.height / 2 - 2 * WordBubble.outerPadding))
                            .readerChrome()
                            .frame(maxWidth: WordBubble.maxWidth)
                            .padding(WordBubble.outerPadding)
                            .transition(.opacity)
                    }
                    // Both are chrome: the list takes no touch under them (`ReaderChromeFrames`).
                    if barsVisible { footer().readerChrome() }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}
