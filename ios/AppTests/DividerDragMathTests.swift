import CoreGraphics
import Testing
@testable import Mirrolit

/// `DividerDragMathTest.kt` (the side-by-side cases; the stacked divider's `newVerticalRatio` comes
/// with the stacked layout), plus the grip's flip for a book whose original column is on the right.
struct DividerDragMathTests {
    @Test("drag right increases ratio proportionally to pane width")
    func dragRightIncreasesRatioProportionallyToPaneWidth() {
        // 100 pt right on a 1000 pt pane = +0.1
        #expect(abs(DividerDragMath.newRatio(0.5, 100, 1000) - 0.6) < 1e-6)
    }

    @Test("drag left decreases ratio")
    func dragLeftDecreasesRatio() {
        #expect(abs(DividerDragMath.newRatio(0.5, -100, 1000) - 0.4) < 1e-6)
    }

    @Test("ratio clamps at upper bound")
    func ratioClampsAtUpperBound() {
        #expect(abs(DividerDragMath.newRatio(0.65, 500, 1000) - 0.7) < 1e-6)
    }

    @Test("ratio clamps at lower bound")
    func ratioClampsAtLowerBound() {
        #expect(abs(DividerDragMath.newRatio(0.35, -500, 1000) - 0.3) < 1e-6)
    }

    @Test("zero pane width returns current ratio unchanged")
    func zeroPaneWidthReturnsCurrentRatioUnchanged() {
        #expect(DividerDragMath.newRatio(0.5, 100, 0) == 0.5)
    }

    @Test("negative pane width returns current ratio unchanged")
    func negativePaneWidthReturnsCurrentRatioUnchanged() {
        #expect(DividerDragMath.newRatio(0.5, 100, -50) == 0.5)
    }

    @Test("out-of-range current value is clamped even with zero delta")
    func outOfRangeCurrentValueIsClampedEvenWithZeroDelta() {
        #expect(abs(DividerDragMath.newRatio(0.9, 0, 1000) - 0.7) < 1e-6)
    }

    @Test("the grip's drag: a finger moving right grows the original's share, or shrinks it when the original column is on the right (a right-to-left book)")
    func rightToLeftFlips() {
        #expect(abs(SplitDivider.ratio(after: 0.5, dx: 50, width: 400, originalOnRight: false) - 0.625) < 1e-6)
        #expect(abs(SplitDivider.ratio(after: 0.5, dx: 50, width: 400, originalOnRight: true) - 0.375) < 1e-6)
        #expect(abs(SplitDivider.ratio(after: 0.5, dx: -50, width: 400, originalOnRight: true) - 0.625) < 1e-6)
        #expect(SplitDivider.ratio(after: 0.5, dx: 50, width: 0, originalOnRight: true) == 0.5)
    }
}
