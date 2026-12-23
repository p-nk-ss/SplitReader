import MirrolitCore
import SwiftUI

/// What the word bubble shows for a selection (`TranslationBubble`, `ReaderPane.kt:141-270`; reader
/// notes §7.3): the header, the selected text and the body by the translation's state. The bubble
/// shows the text a state carries and composes none of its own (a failure's message comes from the
/// use case, `SelectionText.lookup` or `SelectionTranslator`). Save for a WORD selection (Plan 4B).
/// Listen (Plan 4C) is always in the chip row and always enabled, so it has no state here.
struct WordBubbleContent: Equatable {
    /// The Save chip: none for a SENTENCE (POP-011); enabled only when there is something to store
    /// (a `.ready` WORD selection: Save never translates).
    enum SaveButton: Equatable { case hidden, disabled, enabled }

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
    var save: SaveButton = .hidden
    /// "Retry" (`word_bubble_retry`): only for a failed or refused lookup (`.failed`), never while
    /// loading, with a translation, or for a selection that is not looked up (`.unavailable`).
    var retry = false

    /// The bubble for `s`. `source` and `target` are the reader's languages: the fallback line names
    /// them as the reader's fallback strip does (Kotlin passes the reader's `sourceLang` and
    /// `targetLang`); with no source (an untranslatable book, never translated) there is no line.
    /// Save is `.hidden` for a `.sentence`; else `.enabled` when `canSave` (the screen has a save
    /// request: a `.ready` WORD selection), `.disabled` otherwise.
    static func make(_ s: WordSelection, source: Language?, target: Language, canSave: Bool = false) -> WordBubbleContent {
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
        case .failed(let message), .unavailable(let message):
            .failed(message)
        }
        let save: SaveButton = s.type == .sentence ? .hidden : canSave ? .enabled : .disabled
        let retry = if case .failed = s.translation { true } else { false }
        return WordBubbleContent(
            header: s.type == .word ? "WORD" : "SENTENCE", selected: s.word, body: body, save: save, retry: retry)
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
/// the parts. Header and Close, the selected text (6 lines at most), a rule, the body, a rule and
/// the chip row: Listen always, then Retry after a failure, then Save for a WORD
/// (`ReaderPane.kt:252-268`; Retry is iOS's). Taps on it
/// never reach the list (it is reader chrome). When the bubble is taller than `maxHeight`
/// the text between the header and the chip row scrolls; the header and the chip row stay whole. Every part has its own accessibility id; the container's
/// (`reader_word_popup`) only contains them.
struct WordBubble: View {
    let content: WordBubbleContent
    let palette: ReaderPalette
    /// The bubble's height limit (`ReaderBottomChrome.bubbleCap(readerHeight:)`).
    let maxHeight: CGFloat
    // The chips' actions are declared before `onClose`, so a trailing closure stays Close.
    /// The Listen chip's action.
    var onListen: () -> Void = {}
    /// The Save chip's action.
    var onSave: () -> Void = {}
    /// The Retry chip's action.
    var onRetry: () -> Void = {}
    let onClose: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    static let maxWidth: CGFloat = 520
    static let outerPadding: CGFloat = 16
    static let innerPadding: CGFloat = 16
    static let spacing: CGFloat = 10
    static let radius: CGFloat = 14
    static let selectedLines = 6
    static let translationLines = 8
    /// The chip row's gap between chips.
    static let chipSpacing: CGFloat = 8
    /// The least height the scrolling text keeps under a pinned chip row; below it the chips scroll too.
    static let minDetailsHeight: CGFloat = 60

    /// The rule and the chip row under the text.
    private var pinnedChips: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            rule
            chips.fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        HeightCap(cap: maxHeight) {
            VStack(alignment: .leading, spacing: Self.spacing) {
                header
                // Below the header: the text whole when it fits; otherwise it scrolls in what is left
                // while the chip row stays whole under it (Android always shows its chips) — as long
                // as that leaves the text `minDetailsHeight`; when the pinned row (stacked chips at an
                // accessibility size on a short reader) would leave it less, the chips scroll after
                // the text instead (fix round 1, I-2).
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: Self.spacing) {
                        details
                        pinnedChips
                    }
                    VStack(alignment: .leading, spacing: Self.spacing) {
                        ScrollView { details }
                            .frame(minHeight: Self.minDetailsHeight, idealHeight: Self.minDetailsHeight, maxHeight: .infinity)
                        pinnedChips
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: Self.spacing) {
                            details
                            pinnedChips
                        }
                    }
                }
            }
            .padding(Self.innerPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(RoundedRectangle(cornerRadius: Self.radius).fill(Color(palette.bg2)))
        .overlay(RoundedRectangle(cornerRadius: Self.radius).strokeBorder(Color(palette.edge), lineWidth: 1))
        // Android's `clickable {}`: a touch on the bubble never reaches the list, because the list's
        // hit test finds nothing under the reader's chrome, the bubble included (`.readerChrome()` in
        // `ReaderBottomChrome`, `ReaderChromeFrames`, `ReaderCollectionView.hitTest`).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader_word_popup")
        // VoiceOver's escape (a two-finger Z) closes the bubble, as Close does.
        .accessibilityAction(.escape) { onClose() }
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

    /// The chip row (`ReaderPane.kt:252-268`): Listen first, for a WORD and a SENTENCE, in every
    /// state and always enabled (it speaks the selected text, never the translation); then Retry after
    /// a failure (iOS's); then Save for a WORD. One row of equal chips when every label fits its share
    /// on one line; otherwise (a narrow screen at an accessibility size) the chips stack, each the
    /// row's width, so no label breaks mid-word (the user's answer of 2026-12-23).
    private var chips: some View {
        ChipRow(spacing: Self.chipSpacing) { chipViews }
    }

    /// The chips themselves, in order (laid out by `chips`).
    @ViewBuilder
    private var chipViews: some View {
        Group {
            BubbleChip(label: "Listen", enabled: true, palette: palette, action: onListen)
                .accessibilityIdentifier("word_popup_listen")
            if content.retry {
                BubbleChip(label: "Retry", enabled: true, palette: palette, action: onRetry)
                    .accessibilityIdentifier("word_bubble_retry")
            }
            if content.save != .hidden {
                BubbleChip(label: "Save", enabled: content.save == .enabled, palette: palette, action: onSave)
                    .accessibilityIdentifier("word_popup_save")
            }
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

/// `BubbleChip` (`ReaderPane.kt:272-297`): an italic serif 11 label in `ink2`, a 1 pt `edge` border
/// with radius 6, 12 × 10 pt inside, an equal share of the row's width; at least 44 pt tall ("Differs"
/// 12); at 0.4 and not enabled while disabled.
private struct BubbleChip: View {
    static let radius: CGFloat = 6
    static let minHeight: CGFloat = 44

    let label: String
    let enabled: Bool
    let palette: ReaderPalette
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(ChromeFonts.serif(11, italic: true, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink2))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: Self.minHeight)
                .overlay(RoundedRectangle(cornerRadius: Self.radius).strokeBorder(Color(palette.edge), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: Self.radius))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

/// The bubble's chips: one row of equal shares when the widest chip's one-line width fits its share
/// (a `ViewThatFits` over an `HStack` would compare the sum of the widths, and a short label's slack
/// would let a long one break in its equal share); otherwise one chip under the other, each the full
/// width.
private struct ChipRow: Layout {
    let spacing: CGFloat

    /// The chips' one-line widths, measured once per change of the chips, and the decision made for a
    /// width: `sizeThatFits` decides, `placeSubviews` uses that decision for its bounds' width.
    struct Cache {
        var widest: CGFloat
        var decided: (width: CGFloat?, row: Bool)?
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(widest: subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0)
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = makeCache(subviews: subviews)
    }

    /// One row of equal shares for `width` (none: unconstrained, a row), decided once per width.
    private func row(_ width: CGFloat?, _ subviews: Subviews, _ cache: inout Cache) -> Bool {
        if let decided = cache.decided, decided.width == width { return decided.row }
        let n = CGFloat(subviews.count)
        let row = width.map { cache.widest * n + spacing * (n - 1) <= $0 + 0.5 } ?? true
        cache.decided = (width, row)
        return row
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let n = CGFloat(subviews.count)
        if row(proposal.width, subviews, &cache) {
            let width = proposal.width ?? (cache.widest * n + spacing * (n - 1))
            let share = (width - spacing * (n - 1)) / n
            let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: share, height: nil)).height }.max() ?? 0
            return CGSize(width: width, height: height)
        }
        let width = proposal.width ?? cache.widest
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * (n - 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard !subviews.isEmpty else { return }
        let n = CGFloat(subviews.count)
        if row(bounds.width, subviews, &cache) {
            let share = (bounds.width - spacing * (n - 1)) / n
            for (i, subview) in subviews.enumerated() {
                subview.place(
                    at: CGPoint(x: bounds.minX + CGFloat(i) * (share + spacing), y: bounds.minY),
                    proposal: ProposedViewSize(width: share, height: bounds.height))
            }
        } else {
            var y = bounds.minY
            for subview in subviews {
                let height = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
                subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
                y += height + spacing
            }
        }
    }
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
/// hidden ("Differs" 3), at most 520 pt wide, 16 pt from the edges, at most `bubbleCap` high.
/// The bubble's identity follows "a selection is shown", so a re-press replaces its content without
/// animating it out and in.
struct ReaderBottomChrome<Bubble: View, Footer: View>: ViewModifier {
    /// The least height cap: an ordinary one-word bubble with its chip row (177 pt at the default
    /// text size) fits whole on a phone in landscape, where half the reader less 32 is about 154 pt.
    static var bubbleCapFloor: CGFloat { 190 }

    /// The bubble's height limit in a reader `height` points high (the safe area's height): half of
    /// it less the bubble's outer padding, at least `bubbleCapFloor`, never more than the reader less
    /// that padding (the bubble cannot leave the screen; above the footer the stack leaves it less).
    /// The list does not move for the bubble (Plan 2D: a covered line is scrolled to by the reader).
    static func bubbleCap(readerHeight height: CGFloat) -> CGFloat {
        let padding = 2 * WordBubble.outerPadding
        return max(0, min(max(height / 2 - padding, bubbleCapFloor), height - padding))
    }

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
                        bubble(Self.bubbleCap(readerHeight: proxy.size.height))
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
