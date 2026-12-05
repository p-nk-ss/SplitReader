import Foundation

/// A contiguous run of paragraphs in one chapter scheduled for translation
/// (`presentation/reader/TranslationPlanner.kt`).
public struct TranslationSegment: Equatable, Sendable {
    public var chapterIndex: Int
    public var start: Int
    public var endInclusive: Int
    public var foreground: Bool

    public init(chapterIndex: Int, start: Int, endInclusive: Int, foreground: Bool) {
        self.chapterIndex = chapterIndex
        self.start = start
        self.endInclusive = endInclusive
        self.foreground = foreground
    }
}

/// Pure scheduling logic for the reader's translation: translation follows the viewport. Everything
/// on screen (which may span several short chapters) first, then a small look-ahead below and
/// look-behind above. The window is bounded, so the work stays small whatever the chapter sizes,
/// and because it tracks the real visible span, scrolling up or flinging through short chapters
/// always translates what the reader can see.
public enum TranslationPlanner {
    /// Paragraphs translated below the last visible paragraph (forward look-ahead).
    public static let LOOKAHEAD = 8

    /// Paragraphs translated above the first visible paragraph (backward look-behind).
    public static let LOOKBEHIND = 4

    /// The translation window for the visible paragraph span, which may cross chapter boundaries:
    /// per-chapter segments, the visible paragraphs first (foreground: they drive the progress
    /// banner), then the look-ahead, then the look-behind. Paragraphs for which `isTranslated` is
    /// true are pruned, so a segment is split around text that is done and nothing is asked twice.
    public static func windowPlan(
        visibleStartChapter: Int,
        visibleStartPara: Int,
        visibleEndChapter: Int,
        visibleEndPara: Int,
        chapterSizes: [Int],
        isTranslated: (Int, Int) -> Bool
    ) -> [TranslationSegment] {
        let total = chapterSizes.reduce(0, +)
        if total <= 0 { return [] }

        let vStart = min(max(toGlobal(visibleStartChapter, visibleStartPara, chapterSizes), 0), total - 1)
        let vEnd = max(min(max(toGlobal(visibleEndChapter, visibleEndPara, chapterSizes), 0), total - 1), vStart)

        let lookaheadStart = vEnd + 1
        let lookaheadEnd = min(vEnd + LOOKAHEAD, total - 1)
        let lookbehindEnd = vStart - 1
        let lookbehindStart = max(vStart - LOOKBEHIND, 0)

        var segments = buildSegments(vStart, vEnd, foreground: true, chapterSizes, isTranslated)
        if lookaheadStart <= lookaheadEnd {
            segments += buildSegments(lookaheadStart, lookaheadEnd, foreground: false, chapterSizes, isTranslated)
        }
        if lookbehindStart <= lookbehindEnd {
            segments += buildSegments(lookbehindStart, lookbehindEnd, foreground: false, chapterSizes, isTranslated)
        }
        return segments
    }

    /// Walks the inclusive global range `from…to`, dropping translated paragraphs, and joins the rest
    /// into per-chapter segments (broken at chapter boundaries and at gaps), in reading order.
    private static func buildSegments(
        _ from: Int,
        _ to: Int,
        foreground: Bool,
        _ sizes: [Int],
        _ isTranslated: (Int, Int) -> Bool
    ) -> [TranslationSegment] {
        var out: [TranslationSegment] = []
        if from > to { return out }

        var segChapter = -1
        var segStart = -1
        var segEnd = -1
        func close() {
            if segChapter >= 0 {
                out.append(TranslationSegment(chapterIndex: segChapter, start: segStart, endInclusive: segEnd, foreground: foreground))
            }
            segChapter = -1
            segStart = -1
            segEnd = -1
        }

        for global in from...to {
            let (chapter, para) = toLocal(global, sizes)
            if isTranslated(chapter, para) {
                close()
                continue
            }
            if segChapter == chapter && para == segEnd + 1 {
                segEnd = para
            } else {
                close()
                segChapter = chapter
                segStart = para
                segEnd = para
            }
        }
        close()
        return out
    }

    /// A (chapter, paragraph) coordinate as a flat paragraph index; the chapter is clamped, a
    /// negative paragraph counts as 0, a sum past `Int.max` is `Int.max` (the caller clamps it to
    /// the last paragraph).
    private static func toGlobal(_ chapter: Int, _ para: Int, _ sizes: [Int]) -> Int {
        let ch = min(max(chapter, 0), max(sizes.count - 1, 0))
        let before = sizes.prefix(ch).reduce(0, +)
        return before + min(max(para, 0), Int.max - before)
    }

    /// A flat paragraph index as a (chapter, paragraph) coordinate; past the end, the last paragraph.
    private static func toLocal(_ global: Int, _ sizes: [Int]) -> (Int, Int) {
        var remaining = global
        for (i, size) in sizes.enumerated() {
            if remaining < size { return (i, remaining) }
            remaining -= size
        }
        let last = max(sizes.count - 1, 0)
        return (last, max((sizes.indices.contains(last) ? sizes[last] : 1) - 1, 0))
    }
}
