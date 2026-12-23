import Charts
import MirrolitCore
import SwiftUI
import UIKit

/// Children side by side with widths in proportion to their weights (Android's Modifier.weight),
/// `spacing` between. The row is as tall as its tallest child at its width, and every child is offered
/// that height (cards in a row end level).
struct WeightedRow: Layout {
    let weights: [CGFloat]
    let spacing: CGFloat

    init(weights: [CGFloat], spacing: CGFloat) {
        self.weights = weights
        self.spacing = spacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(for: proposal.width, subviews: subviews)
        let height = zip(subviews, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
            .max() ?? 0
        return CGSize(width: proposal.width ?? widths.reduce(0, +) + gaps(subviews.count), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = widths(for: bounds.width, subviews: subviews)
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(
                at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }

    private func gaps(_ count: Int) -> CGFloat { spacing * CGFloat(max(count - 1, 0)) }

    /// Each child's width: its weight's share of the width less the gaps (a missing weight is 1). With
    /// no width proposed, the widest ideal width per unit of weight sets every share.
    private func widths(for width: CGFloat?, subviews: Subviews) -> [CGFloat] {
        let weights = subviews.indices.map { $0 < self.weights.count ? max(self.weights[$0], 0) : 1 }
        let total = weights.reduce(0, +)
        guard total > 0 else { return weights.map { _ in 0 } }
        if let width {
            let free = max(width - gaps(subviews.count), 0)
            return weights.map { free * $0 / total }
        }
        let unit = zip(subviews, weights).map { subview, weight in
            weight > 0 ? subview.sizeThatFits(.unspecified).width / weight : 0
        }.max() ?? 0
        return weights.map { unit * $0 }
    }
}

/// The Almanac's cards (AlmanacScreen.kt), drawn in the reading palette with Android's fonts.
enum AlmanacCards {
    static let radius: CGFloat = 14

    /// Full English weekday names, Sunday first (`ReadingDay.weekday` 1 … 7): the bars' VoiceOver labels.
    static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// The heatmap's level colours: 0 bg3, 1 accentSoft, 2 accent 60 %, 3 accent 85 %, 4 ink.
    static func levelColor(_ level: Int, _ palette: ReaderPalette) -> Color {
        switch level {
        case ...0: Color(palette.bg3)
        case 1: Color(palette.accentSoft)
        case 2: Color(palette.accent).opacity(0.6)
        case 3: Color(palette.accent).opacity(0.85)
        default: Color(palette.ink)
        }
    }

    static func barColor(_ tone: WeekChart.Bar.Tone, _ palette: ReaderPalette) -> Color {
        switch tone {
        case .today: Color(palette.accent)
        case .read: Color(palette.ink2)
        case .none: Color(palette.bg3)
        }
    }

    /// minutes / max; 0 when max is 0 (Differs 8).
    static func ratio(_ minutes: Int, max: Int) -> CGFloat {
        max > 0 ? CGFloat(minutes) / CGFloat(max) : 0
    }
}

/// AlmanacCard: a bg2 fill, a 1 pt edge border, radius 14, padding 14 × 18.
struct AlmanacCard<Content: View>: View {
    let palette: ReaderPalette
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 14)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(palette.bg2), in: RoundedRectangle(cornerRadius: AlmanacCards.radius))
            .overlay(RoundedRectangle(cornerRadius: AlmanacCards.radius).strokeBorder(Color(palette.edge), lineWidth: 1))
    }
}

/// The card title in mono 11 ink3 ("THIS WEEK", "TIME BY BOOK" …).
private struct CardTitle: View {
    let text: String
    let palette: ReaderPalette
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Text(text)
            .font(ChromeFonts.mono(11, dynamicType: dynamicType))
            .foregroundStyle(Color(palette.ink3))
    }
}

/// EmptyAlmanac: BEGIN and the two lines, centred.
struct AlmanacEmptyCard: View {
    static let title = "Open a book to start tracking your reading."
    static let bodyText = "Your streak, minutes, and word counts will appear here."

    let palette: ReaderPalette
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(spacing: 8) {
            Text("BEGIN")
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink3))
            Text(Self.title)
                .font(ChromeFonts.serif(17, weight: .medium, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink))
                .accessibilityIdentifier("almanac_empty_title")
            Text(Self.bodyText)
                .font(ChromeFonts.serif(14, italic: true, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink3))
                .accessibilityIdentifier("almanac_empty_body")
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(32)
        .frame(maxWidth: .infinity)
        .background(Color(palette.bg2), in: RoundedRectangle(cornerRadius: AlmanacCards.radius))
        .overlay(RoundedRectangle(cornerRadius: AlmanacCards.radius).strokeBorder(Color(palette.edge), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("almanac_empty")
    }
}

/// StreakHeroCard: the flame, the current streak and the longest.
struct AlmanacStreakCard: View {
    let figures: AlmanacFigures
    let palette: ReaderPalette
    @Environment(\.dynamicTypeSize) private var dynamicType

    static let encourage = " · keep going to beat it."

    var body: some View {
        AlmanacCard(palette: palette) {
            HStack(spacing: 18) {
                Circle()
                    .fill(Color(palette.accentSoft))
                    .frame(width: 64, height: 64)
                    .overlay {
                        Image(systemName: "flame")
                            .font(.system(size: 30))
                            .foregroundStyle(Color(palette.accent))
                    }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        Text(verbatim: String(figures.streak.current))
                            .font(ChromeFonts.serif(32, weight: .medium, dynamicType: dynamicType))
                            .foregroundStyle(Color(palette.ink))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text("day streak")
                            .font(ChromeFonts.serif(13, italic: true, dynamicType: dynamicType))
                            .foregroundStyle(Color(palette.ink2))
                    }
                    (Text("Longest: ").foregroundStyle(Color(palette.ink3))
                        + Text(verbatim: figures.longestText).foregroundStyle(Color(palette.ink2))
                        + Text(Self.encourage).foregroundStyle(Color(palette.ink3)))
                        .font(ChromeFonts.serif(12, italic: true, dynamicType: dynamicType))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(figures.streak.current) day streak"))
        .accessibilityValue(Text(verbatim: "Longest: \(figures.longestText)\(Self.encourage)"))
        .accessibilityIdentifier("almanac_streak")
    }
}

/// StatBlock: the value, its unit and its caption.
struct AlmanacStatBlock: View {
    let value: Int
    let unit: String
    let caption: String
    let identifier: String
    let palette: ReaderPalette
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        AlmanacCard(palette: palette) {
            Text(verbatim: String(value))
                .font(ChromeFonts.serif(44, weight: .medium, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink))
                // Four digits in a third of a phone's width: smaller, never cut.
                .lineLimit(1)
                .minimumScaleFactor(0.3)
            Text(verbatim: unit)
                .font(ChromeFonts.serif(15, italic: true, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink2))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.top, 6)
            Text(verbatim: caption)
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink3))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(value) \(unit)"))
        .accessibilityValue(Text(verbatim: caption))
        .accessibilityIdentifier(identifier)
    }
}

/// WeeklyBarChartCard: seven bars (Differs 6) in Swift Charts, the narrow weekdays under them.
/// Each bar's "Nm" stands above it, in room that grows with the caption's font; at the accessibility
/// text sizes a column is too narrow for it and the captions are not drawn (the minutes stay in each
/// bar's accessibility value).
struct AlmanacWeekCard: View {
    let week: WeekChart
    let palette: ReaderPalette
    @Environment(\.dynamicTypeSize) private var dynamicType

    /// The space between a caption and its bar.
    static let captionSpacing: CGFloat = 2

    /// Whether the bars carry their "Nm" at `dynamicType`.
    static func showsCaptions(_ dynamicType: DynamicTypeSize) -> Bool { !dynamicType.isAccessibilitySize }

    /// The room above the plot for the tallest bar's caption: the caption font's line height plus the
    /// spacing at `dynamicType`; none when the captions are not drawn.
    static func captionRoom(_ dynamicType: DynamicTypeSize) -> CGFloat {
        guard showsCaptions(dynamicType) else { return 0 }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicType))
        return ChromeFonts.monoUIFont(11, weight: .regular, traits: traits).lineHeight + captionSpacing
    }

    var body: some View {
        AlmanacCard(palette: palette) {
            CardTitle(text: "THIS WEEK", palette: palette)
            Chart {
                ForEach(Array(week.bars.enumerated()), id: \.offset) { index, bar in
                    BarMark(x: .value("Day", "\(index)"), y: .value("Height", bar.height))
                        .cornerRadius(3)
                        .foregroundStyle(AlmanacCards.barColor(bar.tone, palette))
                        .annotation(position: .top, spacing: Self.captionSpacing) {
                            if Self.showsCaptions(dynamicType), let caption = bar.caption {
                                Text(verbatim: caption)
                                    .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                                    .foregroundStyle(Color(palette.ink3))
                            }
                        }
                        .accessibilityLabel(Text(verbatim: AlmanacCards.weekdays[bar.day.weekday - 1]))
                        .accessibilityValue(Text(verbatim: "\(bar.minutes) \(plural(bar.minutes, "minute"))"))
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: 0...WeekChart.maxBarHeight)
            .chartLegend(.hidden)
            // Room above the tallest bar for its "Nm" (an annotation is drawn outside the plot).
            .chartPlotStyle { $0.padding(.top, Self.captionRoom(dynamicType)) }
            .frame(height: 130)
            .padding(.top, 8)
            HStack(spacing: 4) {
                ForEach(Array(week.bars.enumerated()), id: \.offset) { _, bar in
                    Text(verbatim: bar.label)
                        .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                        .foregroundStyle(Color(bar.isToday ? palette.accent : palette.ink3))
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 4)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("almanac_week_chart")
    }
}

/// HeatmapCard: 26 × 7 cells on a Canvas (Differs 7), one accessibility element.
struct AlmanacHeatmapCard: View {
    static let title = "LAST 26 WEEKS"

    let heatmap: Heatmap
    let palette: ReaderPalette
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        AlmanacCard(palette: palette) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    CardTitle(text: Self.title, palette: palette)
                    Spacer(minLength: 8)
                    summary
                }
                VStack(alignment: .leading, spacing: 2) {
                    CardTitle(text: Self.title, palette: palette)
                    summary
                }
            }
            Canvas { context, size in
                let columns = heatmap.columns
                guard !columns.isEmpty else { return }
                let gap: CGFloat = 4
                let cellWidth = (size.width - gap * CGFloat(columns.count - 1)) / CGFloat(columns.count)
                let cellHeight = (size.height - gap * 6) / 7
                for (col, cells) in columns.enumerated() {
                    for (row, cell) in cells.enumerated() {
                        let rect = CGRect(
                            x: CGFloat(col) * (cellWidth + gap), y: CGFloat(row) * (cellHeight + gap),
                            width: cellWidth, height: cellHeight)
                        context.fill(
                            Path(roundedRect: rect, cornerRadius: min(3, cellWidth / 2)),
                            with: .color(AlmanacCards.levelColor(cell.level, palette)))
                    }
                }
            }
            .frame(height: 120)
            .padding(.top, 8)
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                legendText("LESS").padding(.trailing, 2)
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(AlmanacCards.levelColor(level, palette))
                        .frame(width: 10, height: 10)
                }
                legendText("MORE").padding(.leading, 2)
            }
            .padding(.top, 6)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.title))
        .accessibilityValue(Text(verbatim: heatmap.summary))
        .accessibilityIdentifier("almanac_heatmap")
    }

    private var summary: some View {
        Text(verbatim: heatmap.summary)
            .font(ChromeFonts.mono(11, dynamicType: dynamicType))
            .foregroundStyle(Color(palette.ink3))
    }

    private func legendText(_ text: String) -> some View {
        Text(text)
            .font(ChromeFonts.mono(11, dynamicType: dynamicType))
            .foregroundStyle(Color(palette.ink4))
    }
}

/// TimeByBookCard: a row per book with its bar (Differs 8: empty bars when every book has 0).
struct AlmanacBooksCard: View {
    static let emptyText = "No reading sessions yet."

    let books: [BookMinutes]
    let palette: ReaderPalette
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        AlmanacCard(palette: palette) {
            CardTitle(text: "TIME BY BOOK", palette: palette)
                .padding(.bottom, 8)
            let max = books.map(\.minutes).max() ?? 0
            ForEach(Array(books.enumerated()), id: \.offset) { index, book in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: book.title)
                            .font(ChromeFonts.serif(13, weight: .medium, dynamicType: dynamicType))
                            .foregroundStyle(Color(palette.ink))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: "\(book.minutes)M")
                            .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                            .foregroundStyle(Color(palette.ink3))
                            .fixedSize()
                    }
                    Rectangle()
                        .fill(Color(palette.bg3))
                        .frame(height: 1)
                        .overlay(alignment: .leading) {
                            GeometryReader { geometry in
                                Rectangle()
                                    .fill(Color(palette.accent))
                                    .frame(width: geometry.size.width * AlmanacCards.ratio(book.minutes, max: max))
                            }
                        }
                }
                .padding(.bottom, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: book.title))
                .accessibilityValue(Text(verbatim: "\(book.minutes)M"))
                .accessibilityIdentifier("almanac_book_\(index)")
            }
            if books.isEmpty {
                Text(Self.emptyText)
                    .font(ChromeFonts.serif(14, italic: true, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink3))
                    .accessibilityIdentifier("almanac_books_empty")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("almanac_books")
    }
}

/// LanguagesCard: a badge and the minutes per language.
struct AlmanacLanguagesCard: View {
    static let emptyText = "No data yet."

    let languages: [LangMinutes]
    let palette: ReaderPalette
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        AlmanacCard(palette: palette) {
            CardTitle(text: "LANGUAGES", palette: palette)
                .padding(.bottom, 8)
            ForEach(Array(languages.enumerated()), id: \.offset) { index, language in
                let badge = languageBadge(language.lang)
                HStack {
                    Text(verbatim: badge)
                        .font(ChromeFonts.mono(11, weight: .semibold, dynamicType: dynamicType))
                        .foregroundStyle(Color(palette.ink))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color(palette.bg3), in: RoundedRectangle(cornerRadius: 3))
                    Spacer(minLength: 8)
                    Text(verbatim: "\(language.minutes) MIN")
                        .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                        .foregroundStyle(Color(palette.ink3))
                }
                .padding(.bottom, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: badge))
                .accessibilityValue(Text(verbatim: "\(language.minutes) MIN"))
                .accessibilityIdentifier("almanac_lang_\(index)")
            }
            if languages.isEmpty {
                Text(Self.emptyText)
                    .font(ChromeFonts.serif(14, italic: true, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink3))
                    .accessibilityIdentifier("almanac_langs_empty")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("almanac_languages")
    }
}
