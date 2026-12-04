import Foundation
import Testing
@testable import MirrolitCore

/// The size cases of `presentation/reader/PageMarginsTest.kt` and the cap cases of
/// `IllustrationStabilityTest.kt`.
@Suite struct IllustrationSizeTests {

    private func size(_ w: Int, _ h: Int, _ maxWidth: Double, _ maxHeight: Double) -> [Double] {
        let s = illustrationSize(pixels: PixelSize(width: w, height: h), maxWidth: maxWidth, maxHeight: maxHeight)
        return [s.width, s.height]
    }

    @Test("the size rule - one dp per pixel, within the page and the pane")
    func sizeRule() {
        #expect(size(100, 50, 376, .infinity) == [100, 50])
        #expect(size(2000, 1000, 376, .infinity) == [376, 188])
        #expect(size(300, 600, 376, 300) == [150, 300])
    }

    @Test("the cap is the pane's share of the reading height, less the picture's padding, at least 120 dp")
    func cap() {
        #expect(illustrationMaxHeight(readingHeight: 900) == 868)
        #expect(illustrationMaxHeight(readingHeight: 900, paneShare: 0.5) == 418)
        #expect(illustrationMaxHeight(readingHeight: 200, paneShare: 0.5) == 120)
        #expect(illustrationMaxHeight(readingHeight: .infinity) == .infinity)
        #expect(illustrationMaxHeight(readingHeight: 0) == .infinity)
        #expect(illustrationMaxHeight(readingHeight: -10) == .infinity)
        #expect(illustrationMaxHeight(readingHeight: .nan) == .infinity) // a height not yet known
    }

    @Test("a zero-sized picture has zero size, not a division trap")
    func zeroSized() {
        #expect(size(0, 0, 376, .infinity) == [0, 0])
        #expect(size(100, 0, 376, 300) == [0, 0])
        #expect(size(0, 100, 376, 300) == [0, 0])
        #expect(size(-4, 100, 376, 300) == [0, 0])
    }
}
