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

    private static func bar(_ badges: LanguageBadges) -> ReaderTopBar {
        ReaderTopBar(
            title: "A Title", author: "An Author", chapterIndex: 0, palette: ReaderPalette.of(.PAPER),
            languages: badges, onBack: {}, onDisplay: {}, onChapters: {})
    }

    @Test("the top bar holds the language chip with the largest text size; on a phone, or with a long code, it moves under the buttons")
    func topBarHoldsChip() {
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let chipText = ChromeFonts.monoUIFont(11, weight: .semibold, traits: traits).lineHeight

        // A tablet keeps one row.
        let wide = Hosted.size(
            Self.bar(LanguageBadges(source: "EN", target: "RU")), width: 744, dynamicType: TranslationBannersTests.largest)
        #expect(wide.height > 48)
        #expect(wide.height >= chipText + 2 * 7 + 2 * 4 - 1)
        #expect(wide.height < 44 + chipText + 2 * 7 + 6)  // one row
        #expect(wide.width <= 744)

        // Five buttons and the chip need two rows on the narrowest phones, the chip whole under the buttons.
        for (badges, width) in [
            (LanguageBadges(source: "EN", target: "RU"), CGFloat(320)), (LanguageBadges(source: "EN", target: "RU"), 375),
            (LanguageBadges(source: "HI-LATN", target: "—"), 375), (LanguageBadges(source: "HI-LATN", target: "—"), 393),
        ] {
            let size = Hosted.size(Self.bar(badges), width: width, dynamicType: TranslationBannersTests.largest)
            #expect(size.width <= width, "\(badges.pair) at \(width) pt")
            #expect(size.height >= 44 + chipText + 2 * 7 + 6 - 1, "\(badges.pair) at \(width) pt")  // the row, then the chip
        }
    }

    @Test("the top bar has Translator between the chip and Display: one row needs room for five buttons beside the chip")
    func topBarHasTranslator() {
        var taps = 0
        let translator = ReaderBarButton.translator(palette: ReaderPalette.of(.PAPER)) { taps += 1 }
        #expect(translator.id == "reader:translatorPickerButton")
        #expect(translator.label == "Translator")
        #expect(translator.symbol == "translate")
        translator.action()
        #expect(taps == 1)

        let badges = LanguageBadges(source: "EN", target: "RU")
        let chip = Hosted.size(
            LanguageChip(badges: badges, palette: ReaderPalette.of(.PAPER), action: {}), width: 1000, dynamicType: .large)
        // Back, Translator, Display, Chapters, Bookmarks; the title's room; the bar's and the title's paddings.
        let oneRow = 5 * 44 + ReaderTopBar.titleRoom + 2 * 4 + 2 * 4 + chip.width
        let fits = Hosted.size(Self.bar(badges), width: ceil(oneRow) + 2, dynamicType: .large)
        #expect(fits.height < 44 + 20, "\(fits)")  // one row
        let short = Hosted.size(Self.bar(badges), width: ceil(oneRow) - 30, dynamicType: .large)
        #expect(short.height >= 44 + chip.height, "\(short)")  // one button fewer would still fit one row
    }

    @Test("the top bar's Bookmarks: bookmark.fill in accent with the value Bookmarked while the paragraph on top is bookmarked, else bookmark in ink2 with no value")
    func bookmarksButton() {
        let palette = ReaderPalette.of(.PAPER)
        var taps = 0
        let filled = ReaderBarButton.bookmarks(palette: palette, isBookmarked: true) { taps += 1 }
        #expect(filled.id == "reader:bookmarksButton")
        #expect(filled.label == "Bookmarks")
        #expect(filled.symbol == "bookmark.fill")
        #expect(filled.value == "Bookmarked")
        #expect(filled.tint == palette.accent)
        filled.action()
        #expect(taps == 1)

        let empty = ReaderBarButton.bookmarks(palette: palette, isBookmarked: false) { taps += 10 }
        #expect(empty.id == "reader:bookmarksButton")
        #expect(empty.label == "Bookmarks")
        #expect(empty.symbol == "bookmark")
        #expect(empty.value == nil)
        #expect(empty.tint == palette.ink2)
        empty.action()
        #expect(taps == 11)
    }

    @Test("a control shows the hidden bars with the full delay; when shown it does nothing")
    func barsShow() {
        let clock = ManualClock()
        let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
        bars.start()
        clock.advance(3.5)
        #expect(!bars.visible)

        bars.show()
        #expect(bars.visible)
        clock.advance(2)
        bars.show()  // already shown: neither hidden nor restarted
        #expect(bars.visible)
        clock.advance(1.5)
        #expect(!bars.visible)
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
        // A transient failure, the longest persistent one, System's languages.
        let banners: [ReaderTranslationModel.Banner] = [
            .failed(message: "No internet connection. Connect to the internet and try again.", short: "x", persistent: false),
            .failed(
                message: "System (Apple) doesn't support HI-LATN→ZH on this device — tap Switch translator",
                short: "System (Apple) doesn't support HI-LATN→ZH", persistent: true),
            .needsDownload(message: "System translation needs the English and German languages — tap Download"),
        ]
        for screen in [CGSize(width: 375, height: 667), ReaderListHarness.phone] {
            let h = ReaderListHarness(content: content, size: screen)
            defer { h.close() }
            h.controller.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
            h.layout()
            #expect(h.list.contentOffset.y == 0)
            let masthead = h.cell(0) as! MastheadCell
            let width = masthead.bounds.width
            for banner in banners {
                let pill = Hosted.size(
                    TranslationErrorPill(
                        pill: TranslationBannerText.compactPill(banner)!, palette: ReaderPalette.of(.PAPER), onTap: {}),
                    width: width, dynamicType: size)
                #expect(pill.width <= width, "\(banner) \(size) at \(width) pt")
                #expect(masthead.numberLabel.frame.minY >= TranslationBannerMetrics.stackTop + pill.height,
                        "\(banner) \(size) at \(width) pt")
            }
        }
    }

    // MARK: The word selection (Plan 2D Task 7)

    /// "run fast now": a long press on "run" selects it.
    private static let runBook = Book(
        title: "T", author: "A", chapters: [Chapter(index: 0, title: "C0", paragraphs: ["run fast now"])], filePath: "book")

    @Test("a tap with a selection shown closes it and leaves the bars as they were; a tap without one toggles them")
    func tapClosesSelectionOrToggles() async throws {
        try await withTranslationRig { rig in
            let model = await rig.opened(Self.runBook)
            let bars = ReaderBars(clock: ManualClock(), voiceOverRunning: { false })
            bars.start()
            for shown in [true, false] {
                if bars.visible != shown { bars.toggle() }
                model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
                #expect(model.selection != nil)

                ReaderSelectionChrome.tapped(model, bars: bars)
                #expect(model.selection == nil)
                #expect(bars.visible == shown, "the tap that closed the selection left the bars alone")
            }

            ReaderSelectionChrome.tapped(model, bars: bars)
            #expect(bars.visible)
            ReaderSelectionChrome.tapped(model, bars: bars)
            #expect(!bars.visible)
            ReaderSelectionChrome.tapped(nil, bars: bars)  // a reader with no translation model
            #expect(bars.visible)
        }
    }

    @Test("while the bubble shows the bars never hide by themselves; when it goes the full 3.5 s start again; its pause and a sheet's are apart")
    func bubblePausesTimer() {
        let clock = ManualClock()
        let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
        bars.start()
        clock.advance(3)
        bars.bubbleChanged(shown: true)
        clock.advance(60)
        #expect(bars.visible)

        bars.bubbleChanged(shown: false)
        clock.advance(3.4)
        #expect(bars.visible)
        clock.advance(0.1)
        #expect(!bars.visible)

        // A sheet closing does not end the bubble's pause, nor the bubble going a sheet's.
        bars.toggle()
        bars.bubbleChanged(shown: true)
        bars.sheetChanged(open: true)
        bars.sheetChanged(open: false)
        clock.advance(60)
        #expect(bars.visible)
        bars.sheetChanged(open: true)
        bars.bubbleChanged(shown: false)
        clock.advance(60)
        #expect(bars.visible)
        bars.sheetChanged(open: false)
        clock.advance(3.5)
        #expect(!bars.visible)
    }

    static let persistentFailure = ReaderTranslationModel.Banner.failed(
        message: "Invalid DeepL API key — tap Switch translator to update it", short: "Invalid DeepL API key",
        persistent: true)
    static let transientFailure = ReaderTranslationModel.Banner.failed(
        message: "No internet connection. Connect to the internet and try again.", short: "No internet",
        persistent: false)

    @Test("while a persistent failure is the banner the shown bars never hide by themselves; when it goes the full 3.5 s start again")
    func persistentFailureHoldsBars() {
        let clock = ManualClock()
        let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
        bars.start()
        clock.advance(3)
        bars.bannerChanged(Self.persistentFailure)
        clock.advance(60)
        #expect(bars.visible, "the card stays with the bars")

        // Another persistent failure (another text) holds them as well; it does not start a timer.
        bars.bannerChanged(.failed(message: "DeepL quota is used up", short: "q", persistent: true))
        clock.advance(60)
        #expect(bars.visible)

        // The failure goes (a translation starts): the full delay, not an instant hide.
        bars.bannerChanged(.translating(0))
        #expect(bars.visible)
        clock.advance(3.4)
        #expect(bars.visible)
        clock.advance(0.1)
        #expect(!bars.visible)
    }

    @Test("with a persistent failure a tap still hides the bars; shown again by the pill or a tap they stay")
    func persistentFailureManualToggle() {
        let clock = ManualClock()
        let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
        bars.start()
        bars.bannerChanged(Self.persistentFailure)
        bars.toggle()
        #expect(!bars.visible, "a tap hides them")
        clock.advance(60)
        #expect(!bars.visible, "nothing shows them again by itself")

        bars.show()  // the pill
        clock.advance(60)
        #expect(bars.visible, "shown by the pill they stay")
        bars.toggle()
        bars.toggle()  // a tap on the page
        clock.advance(60)
        #expect(bars.visible, "shown by a tap they stay")

        // Cleared while the bars are hidden: nothing shows them; the next tap's 3.5 s run as before.
        bars.toggle()
        bars.bannerChanged(.none)
        clock.advance(60)
        #expect(!bars.visible)
        bars.toggle()
        clock.advance(3.5)
        #expect(!bars.visible)
    }

    @Test("a failure Retry may cure, and System's needs-download card, leave the 3.5 s as they were")
    func otherBannersDoNotHoldBars() {
        #expect(ReaderBars.holdsBars(Self.persistentFailure))
        for banner: ReaderTranslationModel.Banner in [
            Self.transientFailure, .needsDownload(message: "m"), .none, .preparing(nil), .translating(40),
        ] {
            #expect(!ReaderBars.holdsBars(banner), "\(banner)")
            let clock = ManualClock()
            let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
            bars.start()
            clock.advance(2)
            bars.bannerChanged(banner)
            clock.advance(1.5)
            #expect(!bars.visible, "\(banner): the bars hide 3.5 s after opening, the banner restarts nothing")
        }
    }

    @Test("a sheet opening closes the selection and pauses the bars; Word highlight turned off closes it, turned on leaves it")
    func sheetsAndSwitchCloseSelection() async throws {
        try await withTranslationRig { rig in
            let model = await rig.opened(Self.runBook)
            let clock = ManualClock()
            let bars = ReaderBars(clock: clock, voiceOverRunning: { false })
            bars.start()

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            #expect(model.selection != nil)
            ReaderSelectionChrome.sheetChanged(open: true, model, bars: bars)
            #expect(model.selection == nil)
            clock.advance(60)
            #expect(bars.visible, "the sheet pauses the bars")

            model.selectWord(chapter: 0, paragraph: 0, utf16Offset: 1)
            ReaderSelectionChrome.sheetChanged(open: false, model, bars: bars)
            #expect(model.selection != nil, "a sheet closing leaves a selection alone")

            ReaderSelectionChrome.wordHighlightChanged(true, model)
            #expect(model.selection != nil)
            ReaderSelectionChrome.wordHighlightChanged(false, model)
            #expect(model.selection == nil)
        }
    }

    @Test("the list draws the model's selection: its paragraph and UTF-16 range")
    func listSelectionOfModel() {
        let s = WordSelection(word: "fast now", chapter: 2, paragraph: 7, start: 4, end: 12, type: .sentence, translation: .pending)
        #expect(ReaderSelectionChrome.listSelection(s) == ListSelection(chapter: 2, paragraph: 7, range: 4..<12))
        #expect(ReaderSelectionChrome.listSelection(nil) == nil)
    }
}
