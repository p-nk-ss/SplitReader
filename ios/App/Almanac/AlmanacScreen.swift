import MirrolitCore
import SwiftUI

/// The Almanac tab (AlmanacScreen.kt with the plan's Differs 6–11): a navigation title in place of
/// Android's header, the range as a segmented picker, then the empty card or the cards — one per row
/// on compact width, Android's three weighted rows on regular width. Colours from the reading palette.
/// The screen is `follow`'s one caller (its `.task`); it refreshes when the scene becomes active, so a
/// screen left open over midnight gets the new "today" (Differs 10).
struct AlmanacScreen: View {
    @Bindable var viewModel: AlmanacViewModel
    let appearance: LiveAppearance

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.scenePhase) private var scenePhase

    static let spacing: CGFloat = 16

    init(viewModel: AlmanacViewModel, appearance: LiveAppearance) {
        self.viewModel = viewModel
        self.appearance = appearance
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Self.spacing) {
                    rangePicker
                    content
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
            .background(Color(palette.bg))
            .navigationTitle("Almanac")
        }
        .task { await viewModel.follow() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { viewModel.refresh() }
        }
    }

    private var palette: ReaderPalette { appearance.palette }
    private var figures: AlmanacFigures { viewModel.figures }

    private var rangePicker: some View {
        Picker("Range", selection: $viewModel.range) {
            ForEach(TimeRange.allCases, id: \.self) { range in
                Text(range.label).tag(range)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("almanac_range")
    }

    @ViewBuilder
    private var content: some View {
        // Nothing until both streams have delivered (no empty card flashing over a reader's data); the
        // cards only for real figures: `AlmanacFigures.empty` has no bars and no cells.
        if !viewModel.hasLoaded {
            EmptyView()
        } else if !figures.hasData {
            AlmanacEmptyCard(palette: palette)
        } else if sizeClass == .regular {
            WeightedRow(weights: [1.4, 1, 1, 1], spacing: Self.spacing) {
                streak
                stats
            }
            WeightedRow(weights: [1, 1.6], spacing: Self.spacing) {
                week
                heatmap
            }
            WeightedRow(weights: [1.5, 1], spacing: Self.spacing) {
                books
                languages
            }
        } else {
            streak
            if dynamicType.isAccessibilitySize {
                // Three across leave no room for the units at the accessibility sizes.
                stats
            } else {
                WeightedRow(weights: [1, 1, 1], spacing: Self.spacing) { stats }
            }
            week
            heatmap
            books
            languages
        }
    }

    private var streak: some View { AlmanacStreakCard(figures: figures, palette: palette) }

    @ViewBuilder
    private var stats: some View {
        AlmanacStatBlock(
            value: figures.rangeMinutes, unit: plural(figures.rangeMinutes, "minute"),
            caption: figures.range.minutesCaption, identifier: "almanac_stat_minutes", palette: palette)
        AlmanacStatBlock(
            value: figures.rangePages, unit: plural(figures.rangePages, "page"), caption: figures.range.periodLabel,
            identifier: "almanac_stat_pages", palette: palette)
        AlmanacStatBlock(
            value: figures.rangeWords, unit: plural(figures.rangeWords, "word"), caption: figures.wordsCaption,
            identifier: "almanac_stat_words", palette: palette)
    }

    private var week: some View { AlmanacWeekCard(week: figures.week, palette: palette) }
    private var heatmap: some View { AlmanacHeatmapCard(heatmap: figures.heatmap, palette: palette) }
    private var books: some View { AlmanacBooksCard(books: figures.timeByBook, palette: palette) }
    private var languages: some View { AlmanacLanguagesCard(languages: figures.timeByLang, palette: palette) }
}
