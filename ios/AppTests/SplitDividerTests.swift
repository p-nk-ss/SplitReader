import MirrolitCore
import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass
@testable import Mirrolit

/// The divider grip over the two columns (plan 2B Task 5, Android `DividerHandle`): a horizontal
/// drag moves a preview of the rule and commits the ratio once on release; a vertical drag is the
/// list's; a tap is the list's one tap; the grip's alpha follows the bars and hides over a
/// full-width row; VoiceOver adjusts it in steps of 0.05.
@MainActor
struct SplitDividerTests {
    /// A pan whose state, place and movement the test sets (no synthetic touches exist).
    final class FakePan: UIPanGestureRecognizer {
        var fakeState: UIGestureRecognizer.State = .possible
        var fakeLocation: CGPoint = .zero
        var fakeTranslation: CGPoint = .zero

        override var state: UIGestureRecognizer.State {
            get { fakeState }
            set { fakeState = newValue }
        }

        override func location(in view: UIView?) -> CGPoint { fakeLocation }
        override func translation(in view: UIView?) -> CGPoint { fakeTranslation }
        override func setTranslation(_ translation: CGPoint, in view: UIView?) { fakeTranslation = translation }

        /// A gesture that started at `start` and has moved by `by`.
        static func at(_ start: CGPoint, moved by: CGPoint) -> FakePan {
            let pan = FakePan()
            pan.fakeLocation = CGPoint(x: start.x + by.x, y: start.y + by.y)
            pan.fakeTranslation = by
            return pan
        }
    }

    static let book = makeBook((0..<4).map { c in
        (title: "Chapter \(c)", paragraphs: (0..<30).map { p in
            "\(c):\(p) " + String(repeating: "The river ran slowly past the mill while the miller's daughter watched. ", count: 1 + (p * 3) % 4)
        }, images: [ChapterImage]())
    })

    /// The grip's alpha to two decimals (the layer stores it as a Float).
    static func alpha(_ r: Reading) -> CGFloat { (r.divider.grip.alpha * 100).rounded() / 100 }

    static func snapshot(ratio: Float = 0.5) -> TranslationSnapshot {
        var s = TranslationSnapshot.off
        s.shown = true
        s.splitRatio = ratio
        s.target = .russian
        for (c, chapter) in book.chapters.enumerated() {
            s.translations[c] = chapter.paragraphs.indices.map { "Перевод \(c):\($0)." }
        }
        return s
    }

    /// A 400 pt wide list with the translation shown, opened at 1:10; commits go through a
    /// `LiveAppearance` over a counting store, as the reader wires them.
    @MainActor
    final class Reading {
        let h: ReaderListHarness
        let preferences = FakeReadingPreferences()
        let live: LiveAppearance
        let content: ReaderContent
        var commits: [Float] = []

        init(ratio: Float = 0.5, sourceLanguage: Language? = nil, size: CGSize = CGSize(width: 400, height: 852)) async {
            content = await ReaderContent.make(book: SplitDividerTests.book, showIllustrations: false, sizes: PictureSizes())
            live = LiveAppearance(preferences: preferences)
            h = ReaderListHarness(
                content: content, size: size, translation: SplitDividerTests.snapshot(ratio: ratio),
                sourceLanguage: sourceLanguage)
            h.controller.onSplitRatio = { [unowned self] ratio in
                commits.append(ratio)
                live.update(AppearanceControls.set(\.splitRatio, ratio))
            }
            h.jump(ReadingPosition(chapter: 1, paragraph: 10, offset: 0))
        }

        var divider: SplitDivider { h.controller.divider }
        var scale: CGFloat { h.list.traitCollection.displayScale }

        /// The rule's x for `ratio` in this list (the rows' own geometry).
        func ruleX(_ ratio: Float, originalOnRight: Bool = false) -> CGFloat {
            ParagraphCell.columns(
                width: h.list.bounds.width, ratio: CGFloat(ratio), originalOnRight: originalOnRight, margin: 0,
                scale: scale
            ).rule.minX
        }

        /// A point on the strip, mid-height.
        var onStrip: CGPoint { CGPoint(x: divider.strip.frame.midX, y: divider.bounds.midY) }

        /// The rule drawn by a paragraph row on screen.
        func rowRuleX() -> CGFloat? {
            for case let cell as ParagraphCell in h.list.visibleCells where !cell.rule.isHidden {
                return cell.rule.frame.minX
            }
            return nil
        }

        func close() { h.close() }
    }

    @Test("a horizontal drag of +50 pt on a 400 pt list moves the preview 0.5 → 0.625 live, the rows untouched; the preference is written once, on release; the new ratio then re-lays the rows with the place kept")
    func horizontalDragPreviewsAndCommitsOnce() async {
        let r = await Reading()
        defer { r.close() }
        let h = r.h
        let place = h.controller.currentPosition()
        let reloads = h.controller.reloads
        let rule = r.rowRuleX()
        #expect(rule == r.ruleX(0.5))
        #expect(r.divider.previewLine.isHidden)
        #expect(abs(r.divider.strip.frame.midX - (r.ruleX(0.5) + 0.5)) < 0.001)

        let pan = FakePan.at(r.onStrip, moved: CGPoint(x: 50, y: 4))
        #expect(r.divider.gestureRecognizerShouldBegin(pan))
        pan.state = .began
        r.divider.dragged(pan)
        h.layout()
        #expect(r.divider.shownRatio == 0.625)
        #expect(!r.divider.previewLine.isHidden)
        #expect(r.divider.previewLine.frame.minX == r.ruleX(0.625))
        #expect(r.divider.previewLine.frame.width == 1 && r.divider.previewLine.frame.height == h.list.bounds.height)
        #expect((r.divider.previewLine.frame.minX * r.scale).rounded() == r.divider.previewLine.frame.minX * r.scale)
        #expect(abs(r.divider.strip.frame.midX - (r.ruleX(0.625) + 0.5)) < 0.001, "the grip follows the finger")
        // Moves: the rows stay as they are, nothing is written.
        pan.fakeTranslation = CGPoint(x: 400, y: 0)
        pan.state = .changed
        r.divider.dragged(pan)
        #expect(abs(r.divider.shownRatio - 0.7) < 1e-6, "clamped")
        pan.fakeTranslation = CGPoint(x: -40, y: 0)
        r.divider.dragged(pan)
        #expect(abs(r.divider.shownRatio - 0.6) < 1e-6, "each move from where the last left it")
        #expect(pan.fakeTranslation == .zero, "the recognizer's translation is taken, move by move")
        pan.fakeTranslation = CGPoint(x: 10, y: 0)
        r.divider.dragged(pan)
        h.layout()
        #expect(r.commits.isEmpty)
        #expect(r.preferences.updateAppearanceCalls == 0)
        #expect(h.controller.reloads == reloads)
        #expect(r.rowRuleX() == rule)
        // Release: one write.
        pan.fakeTranslation = .zero
        pan.state = .ended
        r.divider.dragged(pan)
        h.layout()
        #expect(r.commits.count == 1 && abs(r.commits[0] - 0.625) < 1e-6, "\(r.commits)")
        #expect(r.preferences.updateAppearanceCalls == 1)
        #expect(r.preferences.appearance.splitRatio == r.commits.first)
        #expect(r.divider.shownRatio == r.commits.first, "the grip stays where it was let go until the rows follow")
        #expect(!r.divider.previewLine.isHidden)
        // The snapshot follows the preference (Task 7): the rows re-lay at the new ratio, the place kept.
        var next = h.controller.translation
        next.splitRatio = r.live.value.splitRatio
        h.show(next)
        #expect(h.controller.reloads == reloads + 1)
        #expect(h.controller.currentPosition() == place)
        #expect(r.rowRuleX() == r.ruleX(next.splitRatio))
        #expect(r.divider.previewLine.isHidden)
        #expect(r.divider.shownRatio == next.splitRatio)
        #expect(r.preferences.updateAppearanceCalls == 1)
    }

    @Test("a cancelled drag writes nothing and removes the preview")
    func cancelledDragCommitsNothing() async {
        let r = await Reading()
        defer { r.close() }
        let pan = FakePan.at(r.onStrip, moved: CGPoint(x: -60, y: 0))
        pan.state = .began
        r.divider.dragged(pan)
        #expect(!r.divider.previewLine.isHidden)
        pan.state = .cancelled
        r.divider.dragged(pan)
        r.h.layout()
        #expect(r.commits.isEmpty)
        #expect(r.preferences.updateAppearanceCalls == 0)
        #expect(r.divider.previewLine.isHidden)
        #expect(r.divider.shownRatio == 0.5)
        #expect(abs(r.divider.strip.frame.midX - (r.ruleX(0.5) + 0.5)) < 0.001)
    }

    @Test("a right-to-left book: the grip sits on the rows' rule (the original on the right) and a drag to the right shrinks the original's share")
    func rightToLeftDrag() async {
        let r = await Reading(ratio: 0.6, sourceLanguage: .arabic)
        defer { r.close() }
        #expect(abs(r.divider.strip.frame.midX - (r.ruleX(0.6, originalOnRight: true) + 0.5)) < 0.001)
        #expect(r.rowRuleX() == r.ruleX(0.6, originalOnRight: true))
        let pan = FakePan.at(r.onStrip, moved: CGPoint(x: 50, y: 0))
        pan.state = .began
        r.divider.dragged(pan)
        #expect(abs(r.divider.shownRatio - 0.475) < 1e-6)
        #expect(r.divider.previewLine.frame.minX == r.ruleX(r.divider.shownRatio, originalOnRight: true))
        pan.state = .ended
        r.divider.dragged(pan)
        #expect(r.commits.count == 1 && abs(r.commits[0] - 0.475) < 1e-6, "\(r.commits)")
    }

    @Test("the gestures are told apart: a horizontal drag starting on the strip is the grip's and the list's pan yields; a vertical one, or one starting off the strip, is the list's and the grip writes nothing")
    func gestureArbitration() async {
        let r = await Reading()
        defer { r.close() }
        let list = r.h.controller.collectionView!
        let offset = list.contentOffset.y
        let horizontal = FakePan.at(r.onStrip, moved: CGPoint(x: 20, y: 8))
        #expect(r.divider.gestureRecognizerShouldBegin(horizontal))
        #expect(list.panYields?(horizontal) == true)
        let vertical = FakePan.at(CGPoint(x: r.onStrip.x, y: r.onStrip.y + 1), moved: CGPoint(x: 4, y: -30))
        #expect(!r.divider.gestureRecognizerShouldBegin(vertical))
        #expect(list.panYields?(vertical) == false)
        let offStrip = FakePan.at(CGPoint(x: 40, y: 300), moved: CGPoint(x: 30, y: 0))
        #expect(!r.divider.gestureRecognizerShouldBegin(offStrip))
        #expect(list.panYields?(offStrip) == false)
        // The list's pan really asks: it does not begin while the grip claims the movement.
        list.panYields = { _ in true }
        #expect(!list.gestureRecognizerShouldBegin(list.panGestureRecognizer))
        list.panYields = { _ in false }
        let free = list.gestureRecognizerShouldBegin(list.panGestureRecognizer)
        #expect(free)
        // The grip's recognizer is the list's (so the list's own pan scrolls a vertical movement on the
        // strip); the overlay takes no touch, so a tap on the strip is the list's one tap.
        #expect(list.gestureRecognizers?.contains { $0 === r.divider.dragRecognizer } == true)
        #expect(!r.divider.isUserInteractionEnabled)
        let hit = r.h.controller.view.hitTest(r.divider.convert(r.onStrip, to: r.h.controller.view), with: nil)
        #expect(hit.map { $0.isDescendant(of: list) } == true)
        #expect(list.gestureRecognizers?.contains { $0 === r.h.controller.tapRecognizer } == true)
        #expect((r.divider.gestureRecognizers ?? []).isEmpty && (r.divider.strip.gestureRecognizers ?? []).isEmpty)
        #expect(r.commits.isEmpty && list.contentOffset.y == offset)
        // Hidden translation: the strip claims nothing.
        var hidden = r.h.controller.translation
        hidden.shown = false
        r.h.show(hidden)
        #expect(r.divider.isHidden)
        #expect(!r.divider.gestureRecognizerShouldBegin(FakePan.at(r.onStrip, moved: CGPoint(x: 20, y: 0))))
    }

    @Test("the grip's alpha: 0.9 with the bars up or while dragging, 0.25 otherwise; 0 over a masthead across mid-height ± 24 pt, unless the bars are up or it is dragged")
    func gripAlpha() async {
        let r = await Reading()
        defer { r.close() }
        let h = r.h
        let c = h.controller
        c.barsVisible = true
        #expect(Self.alpha(r) == 0.9)
        c.barsVisible = false
        #expect(Self.alpha(r) == 0.25)
        #expect(!r.divider.covered)
        let pan = FakePan.at(r.onStrip, moved: CGPoint(x: 20, y: 0))
        pan.state = .began
        r.divider.dragged(pan)
        #expect(Self.alpha(r) == 0.9)
        pan.state = .ended
        r.divider.dragged(pan)
        #expect(Self.alpha(r) == 0.25)

        // A masthead across mid-height.
        // The row's middle `dy` from the list's mid-height (twice: the rows above are measured on the way).
        func centre(row: Int, at dy: CGFloat = 0) {
            for _ in 0..<3 {
                let frame = c.frame(of: row)!
                h.drag(by: frame.midY + dy - h.list.bounds.height / 2 - h.list.contentOffset.y)
            }
        }
        func band() -> String {
            "row \(c.frame(of: masthead)!), mid \(h.list.bounds.midY)"
        }
        let masthead = r.content.index.rows.firstIndex(of: .masthead(chapter: 2))!
        centre(row: masthead)
        #expect(r.divider.covered, "\(band())")
        #expect(Self.alpha(r) == 0)
        c.barsVisible = true
        #expect(Self.alpha(r) == 0.9)
        c.barsVisible = false
        #expect(Self.alpha(r) == 0)
        // Just clear of the band (24 pt below mid-height): shown again.
        let mastheadHeight = c.frame(of: masthead)!.height
        centre(row: masthead, at: -(mastheadHeight / 2 + 25))
        #expect(!r.divider.covered, "\(band())")
        #expect(Self.alpha(r) == 0.25)
        centre(row: masthead, at: -(mastheadHeight / 2 + 23))
        #expect(r.divider.covered, "\(band())")
        // A paragraph across mid-height: the grip sits in the gutter.
        let paragraph = r.content.index.itemIndexOf(chapter: 2, paragraph: 5)
        centre(row: paragraph)
        #expect(!r.divider.covered)
    }

    @Test("the end padding across the grip's band hides it")
    func endPaddingCovers() async {
        // A list under 144 pt high (86 pt on the phone, 128 pt on the iPad, whose safe areas differ): at
        // the end of the book the 48 pt end padding crosses mid-height ± 24 pt.
        let r = await Reading(size: CGSize(width: 400, height: 160))
        defer { r.close() }
        let h = r.h
        for _ in 0..<3 { h.drag(by: h.maxOffset - h.list.contentOffset.y) }
        let end = h.controller.frame(of: r.content.index.rows.count - 1)!
        let mid = h.list.bounds.midY
        #expect(end.minY < mid + 24 && end.maxY > mid - 24, "the fixture puts the end padding in the band: \(end), \(mid)")
        #expect(r.divider.covered)
        h.drag(by: -200)
        #expect(!r.divider.covered)
    }

    @Test("VoiceOver: the grip is an adjustable element \"Split position\" whose value is splitLabel; each step is 0.05, committed through the callback, clamped to 0.3…0.7")
    func voiceOver() async {
        let r = await Reading(ratio: 0.35)
        defer { r.close() }
        let strip = r.divider.strip
        #expect(strip.isAccessibilityElement)
        #expect(strip.accessibilityLabel == "Split position")
        #expect(strip.accessibilityValue == "35 / 65")
        #expect(strip.accessibilityTraits.contains(.adjustable))
        #expect(strip.accessibilityIdentifier == "split_divider")
        strip.accessibilityIncrement()
        #expect(r.commits.count == 1 && abs(r.commits[0] - 0.4) < 1e-6)
        #expect(strip.accessibilityValue == "40 / 60")
        strip.accessibilityDecrement()
        strip.accessibilityDecrement()
        #expect(r.commits.count == 3 && abs(r.commits[2] - 0.3) < 1e-6, "\(r.commits)")
        #expect(strip.accessibilityValue == "30 / 70")
        #expect(r.preferences.updateAppearanceCalls == 3)
    }

    @Test("hide then show the translation: the paragraph on top stays the paragraph on top, at the same offset")
    func hideShowKeepsTheTopParagraph() async {
        let r = await Reading()
        defer { r.close() }
        let h = r.h
        h.drag(by: 70)
        h.controller.flushPosition()
        let place = h.controller.currentPosition()
        var hidden = h.controller.translation
        hidden.shown = false
        h.show(hidden)
        #expect(h.controller.currentPosition() == place)
        #expect(r.divider.isHidden)
        var shown = hidden
        shown.shown = true
        h.show(shown)
        #expect(h.controller.currentPosition() == place)
        #expect(!r.divider.isHidden)
        let row = r.content.index.itemIndexOf(chapter: place.chapter, paragraph: place.paragraph)
        #expect(abs((h.screenTop(of: row) ?? .nan) + CGFloat(place.offset)) <= 1)
    }
}
