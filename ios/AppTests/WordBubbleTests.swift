import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The word bubble (reader notes §7.3, Plan 2D "Differs" 2–3): what it says for each state, where it
/// sits over the reader, its limits at small widths and large text, and that it lies over the list
/// without moving it.
@MainActor
struct WordBubbleTests {
    private static func selection(
        _ translation: SelectionTranslation, type: SelectionType = .word, word: String = "run"
    ) -> WordSelection {
        WordSelection(word: word, chapter: 0, paragraph: 1, start: 0, end: 3, type: type, translation: translation)
    }

    private static func make(_ translation: SelectionTranslation, type: SelectionType = .word) -> WordBubbleContent {
        WordBubbleContent.make(selection(translation, type: type), source: .english, target: .german)
    }

    // MARK: Content

    @Test("each state's body, Android's strings verbatim; WORD for a pressed word, SENTENCE for a dragged range")
    func contentPerState() {
        let pending = Self.make(.pending)
        #expect(pending.header == "WORD")
        #expect(pending.selected == "run")
        #expect(pending.body == .pending("Release to translate"))

        #expect(Self.make(.pending, type: .sentence).header == "SENTENCE")
        #expect(Self.make(.translating(downloadProgress: nil), type: .sentence)
            == WordBubbleContent(header: "SENTENCE", selected: "run", body: .progress("Translating…")))
        // Kotlin `(it * 100).toInt()`: truncated.
        #expect(Self.make(.translating(downloadProgress: 0.427)).body == .progress("Downloading language model… 42%"))
        #expect(Self.make(.translating(downloadProgress: 0)).body == .progress("Downloading language model… 0%"))
        #expect(Self.make(.ready(text: "laufen", notice: nil)).body == .ready(text: "laufen", notice: nil))
        // A progress outside 0…1 is clamped; one that is not a number reads as no number.
        #expect(Self.make(.translating(downloadProgress: 1.7)).body == .progress("Downloading language model… 100%"))
        #expect(Self.make(.translating(downloadProgress: -0.2)).body == .progress("Downloading language model… 0%"))
        #expect(Self.make(.translating(downloadProgress: .nan)).body == .progress("Translating…"))
        #expect(Self.make(.translating(downloadProgress: .infinity)).body == .progress("Translating…"))
        // The state's own text, whatever its source (a use case's short error, a lookup reason).
        #expect(Self.make(.failed("DeepL API key isn't set")).body == .failed("DeepL API key isn't set"))
        #expect(Self.make(.unavailable("Already in German"), type: .sentence)
            == WordBubbleContent(header: "SENTENCE", selected: "run", body: .failed("Already in German")))
    }

    @Test("Retry only after a failed or refused lookup, for a word and a sentence; never loading, translated or not looked up")
    func retryOnlyWhenFailed() {
        #expect(Self.make(.failed("DeepL API key isn't set")).retry)
        #expect(Self.make(.failed("Translation was interrupted — tap Retry"), type: .sentence).retry)
        #expect(!Self.make(.unavailable("Already in German")).retry)
        #expect(!Self.make(.pending).retry)
        #expect(!Self.make(.translating(downloadProgress: nil)).retry)
        #expect(!Self.make(.translating(downloadProgress: 0.5)).retry)
        #expect(!Self.make(.ready(text: "laufen", notice: nil)).retry)
    }

    @Test("a translation from another translator carries the fallback strip's line; none without the reader's source")
    func fallbackLine() {
        let unsupported = FallbackNote(requested: .deepl, servedBy: .bergamot, reason: .unsupportedPair)
        #expect(Self.make(.ready(text: "laufen", notice: unsupported)).body
            == .ready(text: "laufen", notice: "DeepL doesn't support EN→DE — translated by Offline HQ"))
        let unavailable = FallbackNote(requested: .system, servedBy: .bergamot, reason: .engineUnavailable)
        #expect(Self.make(.ready(text: "laufen", notice: unavailable)).body
            == .ready(text: "laufen", notice: "System (Apple) isn't available on this device — translated by Offline HQ"))
        let noSource = WordBubbleContent.make(
            Self.selection(.ready(text: "laufen", notice: unsupported)), source: nil, target: .german)
        #expect(noSource.body == .ready(text: "laufen", notice: nil))
    }

    /// POP-011: Save for a word only; the screen passes `canSave` only for a `.ready` WORD selection.
    @Test("Save for a word only, enabled once there is a translation")
    func saveButton() {
        func save(_ translation: SelectionTranslation, type: SelectionType = .word, canSave: Bool) -> WordBubbleContent.SaveButton {
            WordBubbleContent.make(Self.selection(translation, type: type), source: .english, target: .german, canSave: canSave).save
        }
        let ready = SelectionTranslation.ready(text: "laufen", notice: nil)
        #expect(save(ready, canSave: true) == .enabled)
        #expect(save(ready, canSave: false) == .disabled)
        #expect(save(.pending, canSave: false) == .disabled)
        #expect(save(.translating(downloadProgress: nil), canSave: false) == .disabled)
        #expect(save(.failed("Already in German"), canSave: false) == .disabled)
        #expect(save(ready, type: .sentence, canSave: true) == .hidden)
        #expect(save(.failed("x"), type: .sentence, canSave: false) == .hidden)
        // Without `canSave` (the 2D callers): no Save offered.
        #expect(WordBubbleContent.make(Self.selection(ready), source: .english, target: .german).save == .disabled)
    }

    @Test("VoiceOver hears the bubble when it appears and its body when it becomes an answer; not a drag, a progress or a close")
    func announcements() {
        let pending = Self.make(.pending)
        let translating = Self.make(.translating(downloadProgress: nil))
        let ready = Self.make(.ready(text: "laufen", notice: nil))
        let failed = Self.make(.failed("Translation was interrupted — tap Retry"))
        #expect(WordBubbleContent.announcement(from: nil, to: translating) == "WORD: run. Translating…")
        #expect(WordBubbleContent.announcement(from: translating, to: ready) == "laufen")
        #expect(WordBubbleContent.announcement(from: translating, to: failed)
            == "Translation was interrupted — tap Retry")
        #expect(WordBubbleContent.announcement(from: ready, to: ready) == nil)
        #expect(WordBubbleContent.announcement(from: ready, to: pending) == nil)
        #expect(WordBubbleContent.announcement(from: pending, to: translating) == nil)
        #expect(WordBubbleContent.announcement(from: ready, to: nil) == nil)
    }

    // MARK: Size

    private static let palette = ReaderPalette.of(.PAPER)

    private static func traits(_ size: DynamicTypeSize) -> UITraitCollection {
        UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
    }

    @Test("at 320 pt and the largest text size nothing is cut: each part adds its whole height (the selected text, the answer, the fallback line, the chip row); a WORD with Listen and Save, a SENTENCE with its Listen row", arguments: [
        DynamicTypeSize.large, .accessibility5,
    ], [SelectionType.word, .sentence])
    func nothingClipped(size: DynamicTypeSize, type: SelectionType) {
        // Each fewer than the line limits at AX5 (several lines there, one or two at the default size).
        let selected = "run fast now and then"
        let answer = "schnell laufen und dann"
        let notice = "DeepL doesn't support EN→DE — translated by Offline HQ"
        let width: CGFloat = 320 - 2 * WordBubble.outerPadding
        let inner = width - 2 * WordBubble.innerPadding
        let t = Self.traits(size)
        func bubble(_ selected: String, _ answer: String, _ notice: String?) -> CGSize {
            Hosted.size(
                WordBubble(
                    content: WordBubbleContent(
                        header: type == .word ? "WORD" : "SENTENCE", selected: selected,
                        body: .ready(text: answer, notice: notice), save: type == .word ? .enabled : .hidden),
                    palette: Self.palette, maxHeight: 10_000, onClose: {}),
                width: width, dynamicType: size)
        }
        let full = bubble(selected, answer, notice)
        #expect(full.width <= width)
        let selectedFont = ChromeFonts.serifUIFont(15, weight: .medium, italic: true, traits: t)
        let answerFont = ChromeFonts.serifUIFont(14, weight: .regular, italic: true, traits: t)
        let noticeFont = ChromeFonts.serifUIFont(11, weight: .regular, italic: false, traits: t)
        // The chip row is always there (Listen), so it is checked against the sum of every part: the
        // padding, the header (its Close reaches 12 pt into the padding: 20 pt at least), the selected
        // text, a rule, the answer and its line (4 pt apart), then the chip row: a rule and the chip
        // (its label and 10 pt above and below, at least 44 pt), each after the 10 pt spacing.
        let chipFont = ChromeFonts.serifUIFont(11, weight: .regular, italic: true, traits: t)
        let chipRow = 2 * WordBubble.spacing + 1 + max(44, Hosted.textHeight("Listen", chipFont, width: inner) + 20)
        let header = max(ChromeFonts.monoUIFont(11, weight: .regular, traits: t).lineHeight, 20)
        let parts = 2 * WordBubble.innerPadding + header + 2 * WordBubble.spacing + 1
            + Hosted.textHeight(selected, selectedFont, width: inner)
            + Hosted.textHeight(answer, answerFont, width: inner) + 4 + Hosted.textHeight(notice, noticeFont, width: inner)
        #expect(full.height >= parts + chipRow - 1, "\(size) \(type): \(full.height) of \(parts) + \(chipRow)")
        // Against the same bubble with one word in that part: the difference is the rest of its lines.
        let selectedGrows = Hosted.textHeight(selected, selectedFont, width: inner) - Hosted.textHeight("run", selectedFont, width: inner)
        let answerGrows = Hosted.textHeight(answer, answerFont, width: inner) - Hosted.textHeight("laufen", answerFont, width: inner)
        #expect(full.height - bubble("run", answer, notice).height >= selectedGrows - 1, "\(size)")
        #expect(full.height - bubble(selected, "laufen", notice).height >= answerGrows - 1, "\(size)")
        #expect(full.height - bubble(selected, answer, nil).height >= Hosted.textHeight(notice, noticeFont, width: inner) - 1, "\(size)")
    }

    /// The chips' frames (Listen, Retry, Save) and the bubble's, hosted at `width` (the bubble's own)
    /// and `size`, the bubble capped at `cap`.
    private func chipFrames(
        _ content: WordBubbleContent, width: CGFloat, size: DynamicTypeSize, cap: CGFloat
    ) async throws -> (bubble: CGRect, chips: [CGRect]) {
        let probe = FrameProbe()
        let bubble = WordBubble(content: content, palette: Self.palette, maxHeight: cap, onClose: {})
            .frame(width: width)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { probe.frame = $0 }
            .environment(\.dynamicTypeSize, size)
        let ids = ["word_popup_listen", "word_bubble_retry", "word_popup_save"]
        var result: (CGRect, [CGRect])?
        try await HostedTree.host(UIHostingController(rootView: bubble), size: CGSize(width: width + 40, height: 1000)) { tree in
            await tree.settle { _ in ids.allSatisfy { tree.element($0) != nil } && probe.frame != nil }
            let frames = try ids.map { try #require(tree.element($0), "\($0)").node.accessibilityFrame }
            result = (try #require(probe.frame), frames)
        }
        return try #require(result)
    }

    /// The user's answer of 2026-12-23 (4D-4C bubble question): a row that does not fit stacks.
    @Test("at 320 pt and the largest text size the chips (Listen, Retry, Save) stack: each label on one line, each chip inside the bubble, the cap holding with the row pinned")
    func failedWordChipsStack() async throws {
        let size = DynamicTypeSize.accessibility5
        let long = Array(repeating: "Translation was interrupted", count: 12).joined(separator: " ") + " — tap Retry"
        let content = WordBubbleContent.make(Self.selection(.failed(long)), source: .english, target: .german)
        try #require(content.retry && content.save == .disabled, "precondition: Listen, Retry and Save")
        let width: CGFloat = 320 - 2 * WordBubble.outerPadding
        let inner = width - 2 * WordBubble.innerPadding
        // A phone-tall reader (an iPhone 17's, 778 pt): the long failure makes the bubble meet the cap.
        let cap = ReaderBottomChrome<EmptyView, EmptyView>.bubbleCap(readerHeight: 778)
        let (bubble, chips) = try await chipFrames(content, width: width, size: size, cap: cap)
        #expect(bubble.height <= cap + 0.5, "the cap: \(bubble) of \(cap)")
        try #require(bubble.height >= cap - 1, "precondition: the cap is in force, \(bubble)")
        let chipFont = ChromeFonts.serifUIFont(11, weight: .regular, italic: true, traits: Self.traits(size))
        let oneLine = max(44, ceil(chipFont.lineHeight) + 20)
        try #require(
            ["Listen", "Retry", "Save"].contains { Hosted.textWidth($0, chipFont) + 24 > (inner - 2 * WordBubble.chipSpacing) / 3 },
            "precondition: a label does not fit its third of the row")
        for (name, chip) in zip(["Listen", "Retry", "Save"], chips) {
            #expect(chip.height <= oneLine + 1, "\(name) on one line: \(chip), one line \(oneLine)")
            #expect(chip.width >= inner - 1, "\(name) takes the whole width: \(chip)")
            #expect(bubble.insetBy(dx: -0.5, dy: -0.5).contains(chip), "\(name) \(chip) in the bubble \(bubble)")
        }
        // One above the other, in order.
        #expect(chips[0].maxY <= chips[1].minY + 0.5 && chips[1].maxY <= chips[2].minY + 0.5, "stacked: \(chips)")
        // Pinned: the row ends at the bubble's bottom padding (the text above it scrolls).
        #expect(abs(chips[2].maxY - (bubble.maxY - WordBubble.innerPadding)) <= 1, "the row pinned at the bottom: \(chips[2]) in \(bubble)")
    }

    /// Fix round 1 (I-2): on a short narrow reader the pinned stack would leave the text no room, so the
    /// chips scroll with it.
    @Test("at 320 pt, AX5 on a short reader (548 pt) the stacked chips scroll after the text: the cap holds, the text shows, every chip is reachable inside the bubble")
    func stackedChipsScrollOnAShortReader() async throws {
        let size = DynamicTypeSize.accessibility5
        let content = WordBubbleContent.make(
            Self.selection(.failed("Translation was interrupted — tap Retry")), source: .english, target: .german)
        try #require(content.retry && content.save == .disabled, "precondition: Listen, Retry and Save")
        let width: CGFloat = 320 - 2 * WordBubble.outerPadding
        let cap = ReaderBottomChrome<EmptyView, EmptyView>.bubbleCap(readerHeight: 548)
        let probe = FrameProbe()
        let view = WordBubble(content: content, palette: Self.palette, maxHeight: cap, onClose: {})
            .frame(width: width)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { probe.frame = $0 }
            .environment(\.dynamicTypeSize, size)
        let ids = ["word_popup_listen", "word_bubble_retry", "word_popup_save"]
        try await HostedTree.host(UIHostingController(rootView: view), size: CGSize(width: width + 40, height: 1000)) { tree in
            await tree.settle { _ in ids.allSatisfy { tree.element($0) != nil } && probe.frame != nil }
            let bubble = try #require(probe.frame)
            #expect(bubble.height <= cap + 0.5, "the cap: \(bubble) of \(cap)")
            let inside = bubble.insetBy(dx: -0.5, dy: -0.5)
            // The text shows (some of it, below the header).
            let text = try #require(tree.element("word_popup_text")).node.accessibilityFrame
            #expect(text.intersection(bubble).height > 0, "the text \(text) visible in \(bubble)")
            // Scrolled to its end, every chip lies inside the bubble.
            let scroll = try #require(Self.scrollViews(in: tree.window).first, "no scroll view")
            #expect(scroll.bounds.height > 0, "the text's scroll has room: \(scroll.frame)")
            scroll.setContentOffset(
                CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)),
                animated: false)
            await tree.settle(passes: 20)
            for id in ids {
                let chip = try #require(tree.element(id)).node.accessibilityFrame
                #expect(inside.contains(chip), "\(id) \(chip) in the bubble \(bubble)")
            }
        }
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }

    /// Fix round 1, minor 1: the row/stack decision uses the widest chip times the count, not the sum of
    /// the widths (a sum that fits would still break the longest label in its equal third).
    @Test("at 320 pt, at a text size where the chips' widths add up to less than the row but the widest does not fit its third, no chip label breaks")
    func rowDecidedByTheWidestChip() async throws {
        let content = WordBubbleContent.make(
            Self.selection(.failed("Translation was interrupted — tap Retry")), source: .english, target: .german)
        let width: CGFloat = 320 - 2 * WordBubble.outerPadding
        let inner = width - 2 * WordBubble.innerPadding
        let labels = ["Listen", "Retry", "Save"]
        func widths(_ size: DynamicTypeSize) -> [CGFloat] {
            let font = ChromeFonts.serifUIFont(11, weight: .regular, italic: true, traits: Self.traits(size))
            return labels.map { Hosted.textWidth($0, font) + 24 }
        }
        let third = (inner - 2 * WordBubble.chipSpacing) / 3
        let sizes: [DynamicTypeSize] = [.xxxLarge, .accessibility1, .accessibility2, .accessibility3, .accessibility4]
        let size = try #require(sizes.first { size in
            let w = widths(size)
            return w.reduce(0, +) + 2 * WordBubble.chipSpacing <= inner && w.max()! > third
        }, "precondition: a size where the sum fits and the widest does not fit its third")
        let (_, chips) = try await chipFrames(content, width: width, size: size, cap: 10_000)
        let font = ChromeFonts.serifUIFont(11, weight: .regular, italic: true, traits: Self.traits(size))
        let oneLine = max(44, ceil(font.lineHeight) + 20)
        for (name, chip) in zip(labels, chips) {
            #expect(chip.height <= oneLine + 1, "\(name) at \(size) on one line: \(chip), one line \(oneLine)")
        }
    }

    @Test("at 320 pt and the default text size the chips (Listen, Retry, Save) are one row of equal chips")
    func failedWordChipsOneRow() async throws {
        let content = WordBubbleContent.make(
            Self.selection(.failed("Translation was interrupted — tap Retry")), source: .english, target: .german)
        let width: CGFloat = 320 - 2 * WordBubble.outerPadding
        let (bubble, chips) = try await chipFrames(content, width: width, size: .large, cap: 10_000)
        for (name, chip) in zip(["Listen", "Retry", "Save"], chips) {
            #expect(abs(chip.minY - chips[0].minY) <= 0.5, "\(name) in the row: \(chips)")
            #expect(chip.height <= 44 + 0.5, "\(name): \(chip)")
            #expect(abs(chip.width - chips[0].width) <= 1, "equal shares: \(chips)")
            #expect(bubble.insetBy(dx: -0.5, dy: -0.5).contains(chip), "\(name) \(chip) in \(bubble)")
        }
        #expect(chips[0].maxX <= chips[1].minX && chips[1].maxX <= chips[2].minX, "side by side: \(chips)")
    }

    /// Saves the failed word's bubble at 320 pt, AX5 (stacked) and default (one row), on Paper and Night,
    /// into `TEST_RUNNER_MIRROLIT_SCREENSHOT_DIR` when it is set (nothing is checked).
    @Test("screenshots of the chip row at 320 pt, stacked and in one row (only with TEST_RUNNER_MIRROLIT_SCREENSHOT_DIR)",
          .enabled(if: HostedImage.screenshotFolder != nil, "TEST_RUNNER_MIRROLIT_SCREENSHOT_DIR is not set"))
    func chipRowScreenshots() async throws {
        let content = WordBubbleContent.make(
            Self.selection(.failed("Translation was interrupted — tap Retry")), source: .english, target: .german)
        for key in [ReaderThemeKey.PAPER, .NIGHT] {
            let palette = ReaderPalette.of(key)
            for (size, name, height) in [(DynamicTypeSize.accessibility5, "ax5", 640.0), (.large, "default", 300.0)] {
                let view = WordBubble(content: content, palette: palette, maxHeight: 10_000, onClose: {})
                    .padding(WordBubble.outerPadding)
                    .frame(width: 320, height: height, alignment: .top)
                    .background(Color(palette.bg))
                    .environment(\.dynamicTypeSize, size)
                try await HostedImage.save(
                    view, size: CGSize(width: 320, height: height), dark: palette.isDark,
                    name: "word-bubble-chips-\(name)-\(palette.displayName.lowercased())")
            }
        }
    }

    @Test("the selected text stops at 6 lines and the answer at 8")
    func lineLimits() {
        let long = Array(repeating: "word", count: 400).joined(separator: " ")
        let width: CGFloat = 361
        let t = Self.traits(.large)
        let selectedLine = ChromeFonts.serifUIFont(15, weight: .medium, italic: true, traits: t).lineHeight
        let answerLine = ChromeFonts.serifUIFont(14, weight: .regular, italic: true, traits: t).lineHeight
        let header = max(ChromeFonts.monoUIFont(11, weight: .regular, traits: t).lineHeight, 20)
        func height(_ content: WordBubbleContent) -> CGFloat {
            Hosted.size(WordBubble(content: content, palette: Self.palette, maxHeight: 10_000, onClose: {}), width: width, dynamicType: .large)
                .height
        }
        // The padding, the header, the spacing and rules around the text, and the chip row (Listen).
        let frame = 2 * WordBubble.innerPadding + header + 3 * WordBubble.spacing + 1 + 2 * WordBubble.spacing + 1 + 44

        let selected = height(WordBubbleContent(header: "SENTENCE", selected: long, body: .failed("x")))
        // The failed body's one line ("x") below the six.
        #expect(selected <= frame + 6.5 * selectedLine + answerLine)
        #expect(selected >= frame + 5.5 * selectedLine)
        let answered = height(WordBubbleContent(header: "WORD", selected: "x", body: .ready(text: long, notice: nil)))
        // The selected text's one line ("x") above the eight.
        #expect(answered <= frame + selectedLine + 8.5 * answerLine)
        #expect(answered >= frame + 7.5 * answerLine)
    }

    @Test("at the largest text size a long bubble keeps to its height limit (it scrolls inside)")
    func heightLimit() {
        let long = Array(repeating: "word", count: 60).joined(separator: " ")
        let content = WordBubbleContent(header: "SENTENCE", selected: long, body: .ready(text: long, notice: "a notice"))
        let limited = Hosted.size(
            WordBubble(content: content, palette: Self.palette, maxHeight: 400, onClose: {}), width: 288, dynamicType: .accessibility5)
        #expect(limited.height <= 400)
        #expect(limited.height >= 380, "the limit is used, not left empty")
    }

    // MARK: Save

    private static let hostSize = CGSize(width: 393, height: 852)

    /// What the bubble's closures were called with, in order.
    final class Calls {
        var all: [String] = []
    }

    private static func content(_ save: WordBubbleContent.SaveButton) -> WordBubbleContent {
        WordBubbleContent(header: "WORD", selected: "run", body: .ready(text: "laufen", notice: nil), save: save)
    }

    private func withBubble(
        _ save: WordBubbleContent.SaveButton, calls: Calls = Calls(), _ body: (HostedTree) async throws -> Void
    ) async throws {
        let bubble = WordBubble(
            content: Self.content(save), palette: Self.palette, maxHeight: 400,
            onSave: { calls.all.append("save") }, onClose: { calls.all.append("close") })
        try await HostedTree.host(UIHostingController(rootView: bubble), size: Self.hostSize, body)
    }

    @Test("an enabled Save is labelled Save, enabled, at least 44 pt tall; activating it calls onSave once and not onClose")
    func saveEnabled() async throws {
        let calls = Calls()
        try await withBubble(.enabled, calls: calls) { tree in
            await tree.settle { _ in tree.element("word_popup_save") != nil }
            let save = try #require(tree.element("word_popup_save"))
            #expect(save.label == "Save")
            #expect(save.enabled)
            #expect(save.traits.contains(.button))
            #expect(save.node.accessibilityFrame.height >= 44, "\(save.node.accessibilityFrame)")

            _ = save.node.accessibilityActivate()
            #expect(calls.all == ["save"])
        }
    }

    @Test("a disabled Save is there and not enabled; activating it calls nothing")
    func saveDisabled() async throws {
        let calls = Calls()
        try await withBubble(.disabled, calls: calls) { tree in
            await tree.settle { _ in tree.element("word_popup_save") != nil }
            let save = try #require(tree.element("word_popup_save"))
            #expect(save.label == "Save")
            #expect(!save.enabled)

            _ = save.node.accessibilityActivate()
            await tree.settle()
            #expect(calls.all.isEmpty)
        }
    }

    @Test("a SENTENCE's row holds only Listen: no Save, and the bubble is as tall as a WORD's with Save")
    func sentenceRowHoldsOnlyListen() async throws {
        let sentence = WordBubbleContent(
            header: "SENTENCE", selected: "run", body: .ready(text: "laufen", notice: nil), save: .hidden)
        try await HostedTree.host(
            UIHostingController(rootView: WordBubble(content: sentence, palette: Self.palette, maxHeight: 400, onClose: {})),
            size: Self.hostSize
        ) { tree in
            await tree.settle { _ in tree.element("word_popup_close") != nil }
            // Precondition: the bubble is there.
            _ = try #require(tree.element("word_popup_close"))
            #expect(tree.element("word_popup_save") == nil)
            #expect(tree.element("word_popup_listen") != nil)
        }
        func height(_ content: WordBubbleContent) -> CGFloat {
            Hosted.size(
                WordBubble(content: content, palette: Self.palette, maxHeight: 10_000, onClose: {}),
                width: Self.hostSize.width - 2 * WordBubble.outerPadding, dynamicType: .large).height
        }
        // One row of equal chips either way.
        #expect(abs(height(sentence) - height(Self.content(.enabled))) <= 0.5, "\(height(sentence)) vs \(height(Self.content(.enabled)))")
        #expect(height(Self.content(.disabled)) == height(Self.content(.enabled)))
    }

    // MARK: Listen

    /// The states a selection's bubble shows, with Listen in each.
    private static let listenStates: [SelectionTranslation] = [
        .pending, .translating(downloadProgress: nil), .ready(text: "laufen", notice: nil),
        .failed("Translation was interrupted — tap Retry"),
    ]

    @Test("Listen is the row's first chip, labelled Listen, enabled, at least 44 pt tall, in every state; activating it calls onListen once and not onClose or onSave", arguments: [SelectionType.word, .sentence])
    func listenChip(type: SelectionType) async throws {
        for state in Self.listenStates {
            let calls = Calls()
            let ready = if case .ready = state { true } else { false }
            let content = WordBubbleContent.make(
                Self.selection(state, type: type), source: .english, target: .german, canSave: ready)
            let bubble = WordBubble(
                content: content, palette: Self.palette, maxHeight: 400,
                onListen: { calls.all.append("listen") }, onSave: { calls.all.append("save") },
                onRetry: { calls.all.append("retry") }, onClose: { calls.all.append("close") })
            try await HostedTree.host(UIHostingController(rootView: bubble), size: Self.hostSize) { tree in
                await tree.settle { _ in tree.element("word_popup_listen") != nil }
                let listen = try #require(tree.element("word_popup_listen"), "\(type) \(state)")
                #expect(listen.label == "Listen", "\(type) \(state)")
                #expect(listen.enabled, "\(type) \(state)")
                #expect(listen.traits.contains(.button), "\(type) \(state)")
                let frame = listen.node.accessibilityFrame
                #expect(frame.height >= 44, "\(type) \(state): \(frame)")
                // Before every other chip of the row.
                let others = ["word_bubble_retry", "word_popup_save"].compactMap { tree.element($0) }
                #expect(others.count == (type == .word ? 1 : 0) + (content.retry ? 1 : 0), "\(type) \(state): \(others)")
                for other in others {
                    #expect(frame.minX < other.node.accessibilityFrame.minX, "\(type) \(state): \(frame) before \(other)")
                }

                _ = listen.node.accessibilityActivate()
                await tree.settle()
                #expect(calls.all == ["listen"], "\(type) \(state)")
            }
        }
    }

    private func withFailedBubble(
        type: SelectionType, calls: Calls, _ body: (HostedTree) async throws -> Void
    ) async throws {
        let content = WordBubbleContent.make(
            Self.selection(.failed("Translation was interrupted — tap Retry"), type: type), source: .english, target: .german)
        let bubble = WordBubble(
            content: content, palette: Self.palette, maxHeight: 400,
            onSave: { calls.all.append("save") }, onRetry: { calls.all.append("retry") },
            onClose: { calls.all.append("close") })
        try await HostedTree.host(UIHostingController(rootView: bubble), size: Self.hostSize, body)
    }

    @Test("a failed word's bubble has Retry, enabled, at least 44 pt tall, before a disabled Save; activating it calls onRetry once")
    func retryChip() async throws {
        let calls = Calls()
        try await withFailedBubble(type: .word, calls: calls) { tree in
            await tree.settle { _ in tree.element("word_bubble_retry") != nil }
            let retry = try #require(tree.element("word_bubble_retry"))
            #expect(retry.label == "Retry")
            #expect(retry.enabled)
            #expect(retry.traits.contains(.button))
            #expect(retry.node.accessibilityFrame.height >= 44, "\(retry.node.accessibilityFrame)")
            let save = try #require(tree.element("word_popup_save"))
            #expect(!save.enabled)
            #expect(retry.node.accessibilityFrame.maxX <= save.node.accessibilityFrame.minX)

            _ = retry.node.accessibilityActivate()
            #expect(calls.all == ["retry"])
        }
    }

    @Test("a failed sentence's bubble has Retry and no Save; a translated word's has Save and no Retry")
    func retryChipRow() async throws {
        try await withFailedBubble(type: .sentence, calls: Calls()) { tree in
            await tree.settle { _ in tree.element("word_bubble_retry") != nil }
            #expect(tree.element("word_bubble_retry") != nil)
            #expect(tree.element("word_popup_save") == nil)
        }
        try await withBubble(.enabled) { tree in
            await tree.settle { _ in tree.element("word_popup_save") != nil }
            #expect(tree.element("word_popup_save") != nil)
            #expect(tree.element("word_bubble_retry") == nil)
        }
    }

    /// The bubble's frame, as laid out.
    final class FrameProbe {
        var frame: CGRect?
    }

    /// The least cap a reader gives (`bubbleCapFloor`, an iPhone 17 in landscape) with a translation
    /// long enough to need it: the text scrolls, the row stays pinned (a cap that leaves the text less
    /// than `minDetailsHeight` scrolls the chips too: `stackedChipsScrollOnAShortReader`).
    @Test("a bubble taller than its cap scrolls its text and keeps the whole Save chip inside it")
    func saveStaysWholeUnderTheCap() async throws {
        let probe = FrameProbe()
        let cap = ReaderBottomChrome<EmptyView, EmptyView>.bubbleCapFloor
        let long = Array(repeating: "laufen", count: 40).joined(separator: " ")
        let content = WordBubbleContent(header: "WORD", selected: "run", body: .ready(text: long, notice: nil), save: .enabled)
        let bubble = WordBubble(content: content, palette: Self.palette, maxHeight: cap, onClose: {})
            .frame(width: 520)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { probe.frame = $0 }
        try await HostedTree.host(UIHostingController(rootView: bubble), size: CGSize(width: 852, height: 393)) { tree in
            await tree.settle { _ in tree.element("word_popup_save") != nil && probe.frame != nil }
            let popup = try #require(probe.frame)
            try #require(popup.height <= cap + 0.5 && popup.height >= cap - 1, "the cap is in force: \(popup)")
            let save = try #require(tree.element("word_popup_save")).node.accessibilityFrame
            #expect(popup.insetBy(dx: -0.5, dy: -0.5).contains(save), "Save \(save) in the bubble \(popup)")
            #expect(save.height >= 44 - 0.01, "\(save)")
        }
    }

    private typealias Bottom = ReaderBottomChrome<EmptyView, EmptyView>

    @Test("the bubble's cap: half the reader less 32, at least 190 pt, never more than the reader less 32")
    func bubbleCap() {
        // An iPhone 17 in portrait (874 − 62 − 34): half less 32.
        #expect(Bottom.bubbleCap(readerHeight: 778) == 357)
        // In landscape (393 − 21): the floor.
        #expect(Bottom.bubbleCap(readerHeight: 372) == 190)
        // A reader too short for the floor: the reader less the padding.
        #expect(Bottom.bubbleCap(readerHeight: 200) == 168)
        #expect(Bottom.bubbleCap(readerHeight: 10) == 0)
    }

    @Test("on a phone in landscape a one-word bubble with Save shows the word, the translation and the whole chip row (Listen beside Save) without scrolling")
    func oneWordFitsInLandscape() async throws {
        let chrome = Chrome()
        chrome.content = Self.content(.enabled)
        let size = CGSize(width: 852, height: 393)
        try await HostedTree.host(UIHostingController(rootView: ChromeHost(chrome: chrome) { Color.clear }), size: size) { tree in
            await tree.settle { _ in tree.element("word_popup_save") != nil && chrome.bubbleFrame != nil }
            let bubble = try #require(chrome.bubbleFrame)
            let natural = Hosted.size(
                WordBubble(content: chrome.content, palette: Self.palette, maxHeight: 10_000, onClose: {}),
                width: bubble.width, dynamicType: .large)
            #expect(bubble.height >= natural.height - 0.5, "the whole bubble, not its scrolling form: \(bubble) of \(natural)")
            let inside = bubble.insetBy(dx: -0.5, dy: -0.5)
            var frames: [CGRect] = []
            for id in ["word_popup_text", "word_popup_body", "word_popup_save", "word_popup_listen"] {
                let frame = try #require(tree.element(id)).node.accessibilityFrame
                #expect(inside.contains(frame), "\(id) \(frame) in \(bubble)")
                frames.append(frame)
            }
            // A translation scrolled out of sight lies under the pinned chip row (an accessibility
            // frame is not clipped by its scroll view).
            #expect(frames[1].maxY <= frames[2].minY + 0.5, "the translation above the chip: \(frames)")
        }
    }

    @Test("the transient notice is one element labelled with its text, in the system look and in the reader's", arguments: [false, true])
    func transientNoticeLabel(reader: Bool) async throws {
        let text = "Saved to dictionary"
        let view = reader ? TransientNoticeView(text: text, palette: ReaderPalette.of(.SEPIA)) : TransientNoticeView(text: text)
        try await HostedTree.host(UIHostingController(rootView: view), size: Self.hostSize) { tree in
            await tree.settle { _ in tree.element("transient_notice") != nil }
            let notice = try #require(tree.element("transient_notice"))
            #expect(notice.label == text)
            #expect(tree.elements().filter { $0.label == text }.count == 1)
        }
    }

    // MARK: Over the reader

    @Observable
    final class Chrome {
        var bubble = true
        var bars = true
        var bubbleFrame: CGRect?
        var footerFrame: CGRect?
        /// The reader chrome's frames, as `ReaderScreen` collects them for the list.
        var chromeFrames: [CGRect] = []
        var content = WordBubbleContent(header: "WORD", selected: "run", body: .progress("Translating…"))
    }

    /// `content` under the reader's bottom chrome, probing the bubble's and the footer's frames.
    struct ChromeHost<Content: View>: View {
        let chrome: Chrome
        @ViewBuilder let content: () -> Content

        var body: some View {
            content().modifier(ReaderBottomChrome(
                bubbleShown: chrome.bubble, barsVisible: chrome.bars,
                bubble: { maxHeight in
                    WordBubble(content: chrome.content, palette: WordBubbleTests.palette, maxHeight: maxHeight, onClose: {})
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { chrome.bubbleFrame = $0 }
                },
                footer: {
                    ReaderStatusFooter(chapterIndex: 0, chapterCount: 3, progress: 0.2, languages: "EN → DE", palette: WordBubbleTests.palette)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { chrome.footerFrame = $0 }
                }))
            .onPreferenceChange(ReaderChromeFrames.self) { chrome.chromeFrames = $0 }
        }
    }

    private static func window<V: View>(_ view: V, size: CGSize) -> (UIWindow, UIHostingController<V>) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return (window, host)
    }

    private static func settle(_ window: UIWindow) async {
        for _ in 0..<20 {
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("the bubble sits 16 pt above the footer while the bars show and 16 pt above the bottom safe area without; 16 pt from the sides on a phone, 520 pt wide at most")
    func placement() async throws {
        for size in [ReaderListHarness.phone, CGSize(width: 1000, height: 800)] {
            let chrome = Chrome()
            let (window, host) = Self.window(ChromeHost(chrome: chrome) { Color.clear }, size: size)
            defer { window.isHidden = true; window.rootViewController = nil }
            await Self.settle(window)
            let bubble = try #require(chrome.bubbleFrame)
            let footer = try #require(chrome.footerFrame)
            #expect(abs(bubble.maxY + WordBubble.outerPadding - footer.minY) <= 0.5, "\(size): \(bubble) over \(footer)")
            if size.width < 600 {
                #expect(abs(bubble.minX - WordBubble.outerPadding) <= 0.5)
                #expect(abs(bubble.width - (size.width - 2 * WordBubble.outerPadding)) <= 0.5)
            } else {
                #expect(abs(bubble.width - WordBubble.maxWidth) <= 0.5)
                #expect(abs(bubble.midX - size.width / 2) <= 0.5)
            }

            chrome.bars = false
            await Self.settle(window)
            let safeBottom = size.height - host.view.safeAreaInsets.bottom
            let hidden = try #require(chrome.bubbleFrame)
            #expect(abs(hidden.maxY + WordBubble.outerPadding - safeBottom) <= 0.5, "\(size): \(hidden), safe bottom \(safeBottom)")
        }
    }

    @Test("over the reader the bubble keeps to half its height at the largest text size")
    func halfTheReader() async throws {
        let chrome = Chrome()
        let long = Array(repeating: "word", count: 80).joined(separator: " ")
        chrome.content = WordBubbleContent(header: "SENTENCE", selected: long, body: .ready(text: long, notice: nil))
        let (window, host) = Self.window(
            ChromeHost(chrome: chrome) { Color.clear }.environment(\.dynamicTypeSize, .accessibility5), size: ReaderListHarness.phone)
        defer { window.isHidden = true; window.rootViewController = nil }
        await Self.settle(window)
        let bubble = try #require(chrome.bubbleFrame)
        let insets = host.view.safeAreaInsets
        let reader = ReaderListHarness.phone.height - insets.top - insets.bottom
        #expect(bubble.height <= reader / 2, "\(bubble.height) of \(reader)")
        #expect(bubble.height >= reader / 2 - 2 * WordBubble.outerPadding - 1)
    }

    @Test("the bubble lies over the list: the list's frame, offset and insets and a paragraph's place on screen are the same with and without it; a touch on it never reaches the list")
    func overTheList() async throws {
        let book = makeBook([("One", prose(30), [])])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let chrome = Chrome()
        chrome.bubble = false
        let (window, host) = Self.window(
            ChromeHost(chrome: chrome) {
                ReaderList(
                    content: content, appearance: .defaults, pendingJump: nil, startsAtTop: true, flushToken: 0,
                    onJumpConsumed: {}, onPositionChanged: { _ in }, onBookEndChanged: { _ in },
                    selection: nil, wordHighlightEnabled: true, onWordPressed: { _, _, _ in }, onSelectionDrag: { _, _ in },
                    onSelectionDragEnd: {}, chromeFrames: chrome.chromeFrames, onTap: {})
            }, size: ReaderListHarness.phone)
        defer { window.isHidden = true; window.rootViewController = nil }
        await Self.settle(window)
        let list = try #require(Self.controller(in: host))
        let view: UICollectionView = try #require(list.collectionView)
        view.setContentOffset(CGPoint(x: 0, y: 700), animated: false)
        await Self.settle(window)
        func state() -> [CGFloat] {
            let frame = list.view.convert(list.view.bounds, to: window)
            let inset = view.adjustedContentInset
            // Not the content size: rows are estimated until first laid out, and rows coming on
            // screen on a later pass are measured then (seen on the iPad: 3 rows, 160 → 114 pt each).
            return [frame.minX, frame.minY, frame.width, frame.height, view.contentOffset.y, inset.top, inset.bottom]
        }
        let without = state()
        // The text itself: a paragraph on screen, followed by its row, in the window (rows are
        // estimated, so an equal offset alone would not prove that nothing above it changed height).
        let watched = try #require(view.indexPathsForVisibleItems.map(\.item).sorted().dropFirst().first)
        func textTop() -> CGFloat? {
            guard let shown = Self.controller(in: host)?.collectionView,
                  let cell = shown.cellForItem(at: IndexPath(item: watched, section: 0)) else { return nil }
            return cell.convert(cell.bounds, to: window).minY
        }
        let topWithout = try #require(textTop())

        chrome.bubble = true
        await Self.settle(window)
        #expect(state() == without)
        #expect(textTop() == topWithout)
        let bubble = try #require(chrome.bubbleFrame)
        let centre = CGPoint(x: bubble.midX, y: bubble.midY)
        let onBubble = window.hitTest(centre, with: nil)
        #expect(onBubble?.isDescendant(of: view) == false, "\(String(describing: onBubble))")
        // The list's own hit test finds nothing there: the bubble reached it as reader chrome.
        let inList = view.hitTest(view.convert(centre, from: window), with: nil)
        #expect(inList == nil, "the list under the bubble: \(String(describing: inList))")
        let above = window.hitTest(CGPoint(x: bubble.midX, y: bubble.minY - 40), with: nil)
        #expect(above?.isDescendant(of: view) == true, "\(String(describing: above))")

        chrome.bubble = false
        await Self.settle(window)
        #expect(state() == without)
        #expect(textTop() == topWithout)
    }

    private static func controller(in view: UIViewController) -> ReaderListController? {
        if let c = view as? ReaderListController { return c }
        for child in view.children { if let c = controller(in: child) { return c } }
        return nil
    }

    @Test("the bubble and the footer each report their own frame as reader chrome while shown, and nothing when gone")
    func bottomChromeFrames() async throws {
        func chrome(bubble: Bool, bars: Bool) -> some View {
            Color.clear.modifier(ReaderBottomChrome(
                bubbleShown: bubble, barsVisible: bars,
                bubble: { _ in Color.red.frame(height: 100) }, footer: { Color.blue.frame(height: 40) }))
        }
        let both = try await ChromeFrameProbe.measure(chrome(bubble: true, bars: true))
        let heights = both.frames.map { $0.height }.sorted()
        #expect(heights == [40, 100], "\(both.frames)")
        // The card itself, not its padding; the footer full width, below the bubble's bottom gap.
        let bubble = both.frames.first { $0.width == 390 - 2 * WordBubble.outerPadding }
        #expect(bubble?.height == 100, "\(both.frames)")
        let footer = both.frames.first { $0.width == 390 }
        #expect(footer?.height == 40, "\(both.frames)")
        #expect((footer?.minY ?? 0) >= (bubble?.maxY ?? .infinity) + WordBubble.outerPadding - 0.5, "\(both.frames)")
        let bubbleOnly = try await ChromeFrameProbe.measure(chrome(bubble: true, bars: false))
        #expect(bubbleOnly.frames.map { $0.height } == [100], "\(bubbleOnly.frames)")
        let footerOnly = try await ChromeFrameProbe.measure(chrome(bubble: false, bars: true))
        #expect(footerOnly.frames.map { $0.height } == [40], "\(footerOnly.frames)")
        let none = try await ChromeFrameProbe.measure(chrome(bubble: false, bars: false))
        #expect(none.frames.isEmpty, "\(none.frames)")
    }
}
