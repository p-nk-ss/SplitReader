import Testing
@testable import MirrolitCore

/// `TranslationPlannerTest.kt`, every case under its Kotlin name.
@Suite struct TranslationPlannerTests {
    /// Nothing is translated yet.
    private let none: (Int, Int) -> Bool = { _, _ in false }

    private func seg(_ chapter: Int, _ start: Int, _ end: Int, foreground: Bool) -> TranslationSegment {
        TranslationSegment(chapterIndex: chapter, start: start, endInclusive: end, foreground: foreground)
    }

    private func plan(
        _ startChapter: Int, _ startPara: Int, _ endChapter: Int, _ endPara: Int, _ sizes: [Int],
        _ isTranslated: (Int, Int) -> Bool
    ) -> [TranslationSegment] {
        TranslationPlanner.windowPlan(
            visibleStartChapter: startChapter, visibleStartPara: startPara,
            visibleEndChapter: endChapter, visibleEndPara: endPara,
            chapterSizes: sizes, isTranslated: isTranslated
        )
    }

    // ── within a single chapter ──

    @Test("windowPlan covers visible span then lookahead then lookbehind")
    func visibleThenAheadThenBehind() {
        // The constants are Android's (the expectations below are written in them).
        #expect(TranslationPlanner.LOOKAHEAD == 8)
        #expect(TranslationPlanner.LOOKBEHIND == 4)
        #expect(plan(0, 10, 0, 14, [50], none) == [
            seg(0, 10, 14, foreground: true),
            seg(0, 15, 14 + TranslationPlanner.LOOKAHEAD, foreground: false),
            seg(0, 10 - TranslationPlanner.LOOKBEHIND, 9, foreground: false),
        ])
    }

    @Test("windowPlan marks only the visible segment as foreground")
    func onlyVisibleForeground() {
        let p = plan(0, 10, 0, 14, [50], none)
        #expect(p.filter(\.foreground).count == 1)
        #expect(p.first?.foreground == true)
        #expect(p.dropFirst().allSatisfy { !$0.foreground })
    }

    // ── spanning several short chapters ──

    @Test("windowPlan covers every chapter in a multi-chapter visible span")
    func multiChapterSpan() {
        // sizes: ch0=5 (g0..4), ch1=3 (g5..7), ch2=4 (g8..11), ch3=6 (g12..17)
        let p = plan(1, 0, 2, 3, [5, 3, 4, 6], none)
        #expect(p.count == 4)
        guard p.count == 4 else { return }
        #expect(p[0] == seg(1, 0, 2, foreground: true))
        #expect(p[1] == seg(2, 0, 3, foreground: true))
        #expect(p[2] == seg(3, 0, 5, foreground: false)) // g12..17 (8 ahead, clamped)
        #expect(p[3] == seg(0, 1, 4, foreground: false)) // g1..4 (4 behind)
    }

    @Test("windowPlan lookbehind crosses into the previous chapter when opened deep")
    func lookbehindCrossesChapters() {
        let p = plan(1, 0, 1, 0, [20, 20], none)
        #expect(p.count == 3)
        guard p.count == 3 else { return }
        #expect(p[0] == seg(1, 0, 0, foreground: true))
        #expect(p[1] == seg(1, 1, TranslationPlanner.LOOKAHEAD, foreground: false))
        #expect(p[2] == seg(0, 20 - TranslationPlanner.LOOKBEHIND, 19, foreground: false))
    }

    // ── clamping at book bounds ──

    @Test("windowPlan at the book start has no lookbehind")
    func bookStart() {
        #expect(plan(0, 0, 0, 0, [10], none) == [
            seg(0, 0, 0, foreground: true),
            seg(0, 1, TranslationPlanner.LOOKAHEAD, foreground: false),
        ])
    }

    @Test("windowPlan at the book end has no lookahead and clamps lookbehind")
    func bookEnd() {
        #expect(plan(0, 9, 0, 9, [10], none) == [
            seg(0, 9, 9, foreground: true),
            seg(0, 9 - TranslationPlanner.LOOKBEHIND, 8, foreground: false),
        ])
    }

    @Test("windowPlan for an empty book is empty")
    func emptyBook() {
        #expect(plan(0, 0, 0, 0, [], none).isEmpty)
        #expect(plan(0, 0, 0, 0, [0, 0], none).isEmpty)
    }

    // ── already-translated paragraphs are pruned ──

    @Test("windowPlan splits the visible span around already-translated paragraphs")
    func splitsAroundTranslated() {
        let p = plan(0, 0, 0, 4, [10]) { ch, para in ch == 0 && (para == 1 || para == 2) }
        #expect(p.count >= 2)
        guard p.count >= 2 else { return }
        #expect(p[0] == seg(0, 0, 0, foreground: true))
        #expect(p[1] == seg(0, 3, 4, foreground: true))
        #expect(!p.contains { $0.chapterIndex == 0 && $0.start <= 2 && $0.endInclusive >= 1 })
    }

    @Test("windowPlan omits a band entirely when every paragraph in it is translated")
    func omitsTranslatedBand() {
        #expect(plan(0, 2, 0, 4, [10]) { _, _ in true }.isEmpty)
    }

    // ── jumping forward keeps earlier chapters ──

    @Test("jumping forward several chapters does not re-plan already-translated earlier chapters")
    func forwardJumpKeepsEarlierChapters() {
        let p = plan(5, 0, 5, 1, [10, 10, 10, 10, 10, 10]) { ch, _ in ch < 5 }
        #expect(!p.contains { $0.chapterIndex < 5 }, "previous chapters must not be re-translated when jumping forward")
        #expect(!p.isEmpty)
        #expect(p.allSatisfy { $0.chapterIndex == 5 })
    }

    @Test("lookbehind only reaches the immediately preceding untranslated paragraphs")
    func lookbehindBounded() {
        let p = plan(3, 5, 3, 6, [10, 10, 10, 10]) { ch, _ in ch < 3 }
        #expect(!p.contains { $0.chapterIndex < 3 }, "must not reach back into earlier chapters")
        #expect(p.contains(seg(3, 5 - TranslationPlanner.LOOKBEHIND, 4, foreground: false)))
    }

    // ── not in Kotlin ──

    @Test("extreme indices do not trap: a paragraph past Int.max after the earlier chapters is the book's last")
    func extremeIndices() {
        #expect(plan(Int.max, Int.max, Int.max, Int.max, [3, 3], none) == [
            seg(1, 2, 2, foreground: true),
            seg(0, 1, 2, foreground: false),
            seg(1, 0, 1, foreground: false),
        ])
        #expect(plan(Int.min, Int.min, 1, Int.max, [3, 3], none) == [
            seg(0, 0, 2, foreground: true),
            seg(1, 0, 2, foreground: true),
        ])
    }
}
