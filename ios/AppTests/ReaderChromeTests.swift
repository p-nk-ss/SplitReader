import Foundation
import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The reader's chrome on its small state types: the bars' timer (`ReaderScreen.kt:234-243`), the
/// chapter rows (`ReaderChapterJumpTest.kt`, `ReaderDialogs.kt:556-620`) and the empty-book notice
/// (`DisplaySettingsWiringTest.kt:74-103`).
@MainActor
struct ReaderChromeTests {
    @Test("the reader's Back (top bar, and over the loading spinner) is identified reader:backButton, labelled Back, and runs its action")
    func backControl() {
        var taps = 0
        let back = ReaderBarButton.back(palette: ReaderPalette.of(.PAPER)) { taps += 1 }
        #expect(back.id == "reader:backButton")
        #expect(back.label == "Back")
        back.action()
        #expect(taps == 1)
    }

    @Test("the bars hide 3.5 s after opening")
    func barsHideAfterDelay() {
        let clock = ManualClock()
        let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
        bars.start()
        #expect(bars.visible)

        clock.advance(3.49)
        #expect(bars.visible)
        clock.advance(0.01)
        #expect(!bars.visible)
    }

    @Test("a tap shows them and restarts the 3.5 s")
    func tapShowsAndRestarts() {
        let clock = ManualClock()
        let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
        bars.start()
        clock.advance(2)
        bars.toggle()
        #expect(!bars.visible)  // a tap while shown hides them
        clock.advance(10)
        #expect(!bars.visible)  // and nothing shows them again

        bars.toggle()
        #expect(bars.visible)
        clock.advance(3.4)
        #expect(bars.visible)
        clock.advance(0.1)
        #expect(!bars.visible)
    }

    @Test("an open sheet pauses the timer; closing restarts it in full")
    func sheetPausesTimer() {
        let clock = ManualClock()
        let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
        bars.start()
        clock.advance(3)
        bars.sheetChanged(open: true)
        clock.advance(60)
        #expect(bars.visible)

        bars.sheetChanged(open: false)
        clock.advance(3.4)
        #expect(bars.visible)
        clock.advance(0.1)
        #expect(!bars.visible)
    }

    @Test("the bars wait for the book: no timer before start, one 3.5 s after it")
    func barsWaitForStart() {
        let clock = ManualClock()
        let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
        clock.advance(10)
        #expect(bars.visible)

        bars.start()
        bars.start()  // a second appearance does not restart the delay
        clock.advance(3.5)
        #expect(!bars.visible)
    }

    @Test("while VoiceOver runs the bars never hide by themselves")
    func voiceOverKeepsBars() {
        let clock = ManualClock()
        let bars = ReaderBars(clock: clock, voiceOverRunning: { true })
        bars.start()
        clock.advance(60)
        #expect(bars.visible)

        bars.sheetChanged(open: true)
        bars.sheetChanged(open: false)
        clock.advance(60)
        #expect(bars.visible)
        bars.toggle()  // a tap still hides them
        #expect(!bars.visible)
    }

    @Test("VoiceOver turned on while the 3.5 s run: the bars stay")
    func voiceOverStartedDuringDelay() {
        let clock = ManualClock()
        var voiceOver = false
        let bars = ReaderBars(clock: clock, voiceOverRunning: { voiceOver })
        bars.start()
        clock.advance(2)
        voiceOver = true
        clock.advance(1.5)
        #expect(bars.visible)
    }

    @Test("the chapter rows of a 3-chapter book at chapter 1 are (I earlier, II current, III later)")
    func chapterRows() {
        let rows = ChapterRow.rows(of: plainBook(chapters: 3), current: 1)

        #expect(rows.map(\.numeral) == ["I", "II", "III"])
        #expect(rows.map(\.place) == [.earlier, .current, .later])
        #expect(rows.map(\.title) == ["Chapter title 0", "Chapter title 1", "Chapter title 2"])
        #expect(rows.map(\.index) == [0, 1, 2])
    }

    @Test("a blank title reads Chapter N")
    func blankTitle() {
        let book = makeBook([(title: "", paragraphs: ["a"], images: []), (title: " \t", paragraphs: ["b"], images: [])])

        #expect(ChapterRow.rows(of: book, current: 0).map(\.title) == ["Chapter 1", "Chapter 2"])
    }

    @Test("the empty-book notice picks its two messages")
    func emptyBookNotice() {
        let picture = ChapterImage(anchorParagraph: 0, path: "/p.png")
        let picturesOnly = makeBook([(title: "", paragraphs: [], images: [picture])])
        let nothing = makeBook([(title: "", paragraphs: [], images: [])])

        #expect(EmptyBookNotice.of(picturesOnly, showIllustrations: false) == .picturesHidden)
        #expect(EmptyBookNotice.of(picturesOnly, showIllustrations: true) == nil)
        #expect(EmptyBookNotice.of(nothing, showIllustrations: true) == .nothingShowable)
        #expect(EmptyBookNotice.of(plainBook(), showIllustrations: false) == nil)
        #expect(EmptyBookNotice.picturesHidden.message
            == "This book has only images. Turn on Show illustrations in Display to see them.")
        #expect(EmptyBookNotice.nothingShowable.message
            == "This book has no text Mirrolit can show. It may contain only images or use a layout that isn't supported yet.")
        #expect(EmptyBookNotice.title == "Nothing to read here")
    }

    // MARK: Translation chrome (notes §3.8, §2 rule 10)

    @Test("the chip's badges: a translated book, a language the translators lack, none detected")
    func languageBadges() {
        let german = LanguageBadges.of(translatable: true, source: .german, target: .russian, detection: .supported(.german))
        #expect(german == LanguageBadges(source: "DE", target: "RU"))
        #expect(german.pair == "DE → RU")
        #expect(LanguageBadges.of(translatable: true, source: .ukrainian, target: .english, detection: .supported(.ukrainian)).pair
            == "UA → EN")
        // A language chosen by the reader for a book detected as Finnish.
        #expect(LanguageBadges.of(translatable: true, source: .english, target: .russian, detection: .unsupported("fi")).pair
            == "EN → RU")
        #expect(LanguageBadges.of(translatable: false, source: nil, target: .russian, detection: .unsupported("fi")).pair
            == "FI → —")
        #expect(LanguageBadges.of(translatable: false, source: nil, target: .russian, detection: .unknown).pair == "? → —")
    }

    @Test("the chip opens the picker on TO, on FROM while the book is not translated")
    func chipTab() {
        #expect(LanguageBadges.pickerTab(translatable: true) == .target)
        #expect(LanguageBadges.pickerTab(translatable: false) == .source)
    }

    @Test("an untranslated book's footer names its language and claims no translation; it stays one line at the default size")
    func footerLanguages() async throws {
        try await withTranslationRig { rig in
            let model = await rig.opened(TranslationBooks.marked([[("fin_", 12)]]))
            #expect(!model.translatable)
            // What the reader gives the footer (`ReaderScreen`).
            let languages = LanguageBadges.of(model).pair
            #expect(languages == "FI → —")
            let footer = ReaderStatusFooter(
                chapterIndex: 2, chapterCount: 12, progress: 0.4, languages: languages, palette: ReaderPalette.of(.PAPER))
            #expect(Hosted.size(footer, width: 393, dynamicType: .large).height <= 36)
        }
    }

    @Test("the footer's percentage fits a phone with the largest text size, every label whole")
    func footerFitsLargestSize() {
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let font = ChromeFonts.monoUIFont(11, weight: .regular, traits: traits)
        let labels = ["CH 12 OF 12", "HI-LATN → —", "100%"]
        let line = ceil(font.lineHeight)
        for width in [CGFloat(375), 393] {
            let size = Hosted.size(
                ReaderStatusFooter(
                    chapterIndex: 11, chapterCount: 12, progress: 1, languages: labels[1], palette: ReaderPalette.of(.PAPER)),
                width: width, dynamicType: TranslationBannersTests.largest)
            #expect(size.width <= width)
            // The labels need 455 pt on one line: each on a line of its own, none cut.
            let oneLine = labels.map { Hosted.textHeight($0, font, kern: 0.5, width: .greatestFiniteMagnitude) }
            #expect(oneLine.allSatisfy { $0 <= line })
            #expect(size.height >= 3 * line + 2 * 2 + 2 * 4 - 1, "\(width) pt")
        }
    }

    @Test("the top bar holds the language chip with the largest text size; a long code moves it under the buttons")
    func topBarHoldsChip() {
        func bar(_ badges: LanguageBadges) -> ReaderTopBar {
            ReaderTopBar(
                title: "A Title", author: "An Author", chapterIndex: 0, palette: ReaderPalette.of(.PAPER),
                languages: badges, onBack: {}, onDisplay: {}, onChapters: {})
        }
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let chipText = ChromeFonts.monoUIFont(11, weight: .semibold, traits: traits).lineHeight

        let short = Hosted.size(bar(LanguageBadges(source: "EN", target: "RU")), width: 393, dynamicType: TranslationBannersTests.largest)
        #expect(short.height > 48)
        #expect(short.height >= chipText + 2 * 7 + 2 * 4 - 1)
        #expect(short.height < 44 + chipText + 2 * 7 + 6)  // one row
        #expect(short.width <= 393)

        let long = Hosted.size(
            bar(LanguageBadges(source: "HI-LATN", target: "—")), width: 375, dynamicType: TranslationBannersTests.largest)
        #expect(long.width <= 375)
        #expect(long.height >= 44 + chipText + 2 * 7 + 6 - 1)  // the row, then the whole chip under it
    }

    @Test("the first chapter's number starts below the translation banner", arguments: [
        DynamicTypeSize.large, .xxxLarge, .accessibility3, .accessibility5,
    ])
    func firstMastheadClearsBanner(size: DynamicTypeSize) async {
        let content = await ReaderContent.make(book: plainBook(chapters: 2), showIllustrations: true, sizes: PictureSizes())
        for screen in [CGSize(width: 375, height: 667), ReaderListHarness.phone] {
            let h = ReaderListHarness(content: content, size: screen)
            defer { h.close() }
            h.controller.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
            h.layout()
            let masthead = h.cell(0) as! MastheadCell
            let width = masthead.bounds.width
            let pills = TranslationBannerMetrics.longestPills.map {
                Hosted.size(TranslationPillView(pill: $0, palette: ReaderPalette.of(.PAPER)), width: width, dynamicType: size)
            }
            let bannerBottom = TranslationBannerMetrics.stackTop + pills.map(\.height).max()!
            #expect(pills.allSatisfy { $0.width <= width })
            #expect(masthead.numberLabel.frame.minY >= bannerBottom, "\(size) at \(width) pt")
            if size == .large { #expect(masthead.numberLabel.frame.minY == 56) }
        }
    }

    @Test("a failure's compact pill never reaches the first chapter's number at the book's start", arguments: [
        DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5,
    ])
    func compactFailureClearsMasthead(size: DynamicTypeSize) async {
        let content = await ReaderContent.make(book: plainBook(chapters: 2), showIllustrations: true, sizes: PictureSizes())
        let message = "No internet connection. Connect to the internet and try again."
        for screen in [CGSize(width: 375, height: 667), ReaderListHarness.phone] {
            let h = ReaderListHarness(content: content, size: screen)
            defer { h.close() }
            h.controller.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
            h.layout()
            #expect(h.list.contentOffset.y == 0)
            let masthead = h.cell(0) as! MastheadCell
            let width = masthead.bounds.width
            let pill = Hosted.size(
                TranslationErrorPill(message: message, palette: ReaderPalette.of(.PAPER), onRetry: {}), width: width,
                dynamicType: size)
            #expect(pill.width <= width, "\(size) at \(width) pt")
            #expect(masthead.numberLabel.frame.minY >= TranslationBannerMetrics.stackTop + pill.height, "\(size) at \(width) pt")
        }
    }
}
