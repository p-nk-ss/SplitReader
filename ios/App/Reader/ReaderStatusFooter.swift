import MirrolitCore
import SwiftUI

/// The reader's status footer (`ReaderChrome.kt:230-301`, without the language badge of Phase 2):
/// "CH n OF m", then a progress rule of at most 200 pt and the percentage. At least 36 pt high,
/// `bg2` running under the home indicator, a 1 pt `edge` line above.
struct ReaderStatusFooter: View {
    let chapterIndex: Int
    let chapterCount: Int
    /// 0...1; 1 only in the end-of-book state.
    let progress: Float
    let palette: ReaderPalette

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        HStack(spacing: 8) {
            label("CH \(chapterIndex + 1) OF \(chapterCount)")
            HStack(spacing: 8) {
                rule
                label(percentText(progress))
                    .accessibilityIdentifier("footer_percent")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 28)
        .frame(minHeight: 36)
        .background {
            Color(palette.bg2)
                .overlay(alignment: .top) { Rectangle().fill(Color(palette.edge)).frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        }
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
