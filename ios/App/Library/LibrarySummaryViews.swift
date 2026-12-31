import MirrolitCore
import SwiftUI

/// The Library's summary rows (HomeSections.kt): GreetingBlock's line, "N minutes of reading this week
/// · M words saved." (`library_stats_line`, only when the summary has one), then the streak ribbon
/// (`library_streak`). Drawn in the tabs' roles (`ChromeRole`).
struct LibrarySummaryRows: View {
    let summary: LibrarySummary
    let palette: ReaderPalette

    init(summary: LibrarySummary, palette: ReaderPalette) {
        self.summary = summary
        self.palette = palette
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let line = summary.statsLine {
                Text(verbatim: line)
                    .chrome(.rowSubtitle, palette, italic: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("library_stats_line")
            }
            StreakRibbon(summary: summary, palette: palette)
        }
    }
}

/// StreakRibbon: the tabs' card — the flame, the label, seven bars and the
/// ratio. Compact width: two rows (flame and label; bars and ratio), as Android's narrow branch;
/// regular: one row. One accessibility element: the label (and its suffix), valued with the ratio.
struct StreakRibbon: View {
    let summary: LibrarySummary
    let palette: ReaderPalette

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicType

    static let spacing: CGFloat = 12

    var body: some View {
        Group {
            if sizeClass == .regular {
                HStack(spacing: Self.spacing) {
                    flame
                    label.frame(maxWidth: .infinity, alignment: .leading)
                    bars
                    ratio
                }
            } else {
                VStack(alignment: .leading, spacing: Self.spacing) {
                    HStack(spacing: Self.spacing) {
                        flame
                        label.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: Self.spacing) {
                        bars
                        ratio
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .chromeCard(palette)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: summary.streakLabel + (summary.streakSuffix ?? "")))
        .accessibilityValue(Text(verbatim: summary.ratio))
        .accessibilityIdentifier("library_streak")
    }

    private var flame: some View {
        Circle()
            .fill(Color(palette.accentSoft))
            .frame(width: 30, height: 30)
            .overlay {
                Image(systemName: "flame")
                    .chrome(.accentSymbol, palette, font: .system(size: 18))
                    .environment(\.chromeGround, .selectedRow)
            }
    }

    private var label: some View {
        let streak = Text(verbatim: summary.streakLabel)
            .font(Font(ChromeRole.rowTitle.uiFont(dynamicType)))
        let suffix = Text(verbatim: summary.streakSuffix ?? "")
            .font(Font(ChromeRole.hint.uiFont(dynamicType)))
            .foregroundStyle(Color(ChromeRole.hint.color(palette))) // checked below
        // One Text, so the suffix wraps after the label as text (Android's Row would squeeze it).
        return Text("\(streak)\(suffix)")
            .chrome(.rowTitle, palette, also: .hint)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// StreakBar: 6 … 0 days ago, 18 × 6 pt, 3 pt apart, radius 2; lit accent, else bg3; today with a
    /// 1 pt accent border. Decorative.
    private var bars: some View {
        HStack(spacing: 3) {
            ForEach(summary.streakBar, id: \.daysAgo) { day in
                RoundedRectangle(cornerRadius: 2)
                    .fill(day.lit ? Color(palette.accent) : Color(palette.bg3))
                    .overlay {
                        if day.isToday {
                            RoundedRectangle(cornerRadius: 2).strokeBorder(Color(palette.accent), lineWidth: 1)
                        }
                    }
                    .frame(width: 18, height: 6)
            }
        }
        .accessibilityHidden(true)
    }

    private var ratio: some View {
        Text(verbatim: summary.ratio)
            .chrome(.eyebrow, palette)
            .fixedSize()
    }
}
