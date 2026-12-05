import MirrolitCore
import SwiftUI

/// The reader's status footer (`ReaderChrome.kt:230-301`): "CH n OF m" · "SRC → TGT", then a
/// progress rule of at most 200 pt and the percentage. At least 36 pt high, `bg2` running under the
/// home indicator, a 1 pt `edge` line above. When one line does not fit (a large text size on a
/// phone) the progress goes to a line of its own, then each label too, so no label is cut or
/// pushed off the screen.
struct ReaderStatusFooter: View {
    let chapterIndex: Int
    let chapterCount: Int
    /// 0...1; 1 only in the end-of-book state.
    let progress: Float
    /// "SRC → TGT" (`LanguageBadges.pair`); nil without a translation model (tests only).
    var languages: String? = nil
    let palette: ReaderPalette

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                labels
                progressRow
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) { labels }
                progressRow
            }
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 2) {
                chapterLabel
                if let languages { languagesLabel(languages) }
                progressRow
            }
            .padding(.vertical, 4)
        }
        .padding(.horizontal, 28)
        .frame(minHeight: 36)
        .background {
            Color(palette.bg2)
                .overlay(alignment: .top) { Rectangle().fill(Color(palette.edge)).frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    @ViewBuilder
    private var labels: some View {
        chapterLabel
        if let languages {
            Text("·")
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink4))
                .fixedSize()
                .accessibilityHidden(true)
            languagesLabel(languages)
        }
    }

    private var chapterLabel: some View {
        label("CH \(chapterIndex + 1) OF \(chapterCount)")
    }

    private func languagesLabel(_ text: String) -> some View {
        label(text).accessibilityIdentifier("footer_languages")
    }

    private var progressRow: some View {
        HStack(spacing: 8) {
            rule
            label(percentText(progress))
                .accessibilityIdentifier("footer_percent")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(ChromeFonts.mono(11, dynamicType: dynamicType))
            .kerning(0.5)
            .foregroundStyle(Color(palette.ink3))
            .lineLimit(1)
            .fixedSize()
    }

    /// The rule takes what is left, up to 200 pt, so the percentage always fits.
    private var rule: some View {
        let share = CGFloat(min(max(progress.isNaN ? 0 : progress, 0), 1))
        return Capsule()
            .fill(Color(palette.bg3))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(Color(palette.accent)).frame(width: proxy.size.width * share)
                }
            }
            .frame(maxWidth: 200)
            .frame(height: 2)
            .accessibilityHidden(true)
    }
}
