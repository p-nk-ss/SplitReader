import Foundation
import MirrolitCore
import Testing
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
}
