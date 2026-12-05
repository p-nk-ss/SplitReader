import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// A paragraph row with the translation beside the original (plan 2B Task 4; Android ReaderPane.kt
/// paragraph item, `TranslationPlaceholder`, `ParagraphNoteLine`): column frames, heights, the
/// placeholder, the note line and its button, right-to-left, accessibility, extreme layouts.
@MainActor
struct TwoColumnRowTests {
    static func content(_ book: Book, showIllustrations: Bool = true) async -> ReaderContent {
        await ReaderContent.make(book: book, showIllustrations: showIllustrations, sizes: PictureSizes())
    }

    static func appearance(_ change: (inout ReadingAppearance) -> Void = { _ in }) -> ReadingAppearance {
        var a = ReadingAppearance.defaults
        change(&a)
        return a
    }

    /// Every paragraph of `book` translated by `translate` (nil: none yet), shown at `ratio`.
    static func snapshot(
        _ book: Book, ratio: Float = 0.5, target: Language = .russian, translate: (Int, Int, String) -> String? = { _, _, text in "Перевод: \(text)" }
    ) -> TranslationSnapshot {
        var s = TranslationSnapshot.off
        s.shown = true
        s.splitRatio = ratio
        s.target = target
        for (c, chapter) in book.chapters.enumerated() {
            s.translations[c] = chapter.paragraphs.enumerated().map { p, text in translate(c, p, text) ?? "" }
        }
        return s
    }

    static let book = makeBook([("One", prose(4, chapter: 0), []), ("Two", prose(3, chapter: 1), [])])

    /// The height TextKit gives `text` at `width` through ParagraphLayout.
    static func textHeight(_ text: String, _ input: ParagraphStyleInput, width: CGFloat, ink: ParagraphLayout.Ink = .original) -> CGFloat {
        let view = TextBlockView()
        view.set(ParagraphLayout.attributed(text, input, ink: ink))
        return view.height(forWidth: width)
    }

    /// The translation's text box in the cell's coordinates.
    static func translationFrame(_ cell: ParagraphCell) -> CGRect {
        cell.translationColumn.convert(cell.translationBlock.textFrame, to: cell.contentView)
    }

    static func sizes(_ window: String) -> CGSize {
        window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone
    }

    // MARK: Columns

    @Test("columns at ratio 0.3, 0.5 and 0.7 on phone and tablet: original from the margin to 12 pt before the rule, a 1 pt rule at width × ratio, translation from 12 pt after it to the margin; tops aligned; the row as tall as the taller column plus the spacing",
          arguments: [Float(0.3), 0.5, 0.7], ["phone", "tablet"])
    func columnFrames(ratio: Float, window: String) async {
        let content = await Self.content(Self.book)
        let a = Self.appearance()
        let h = ReaderListHarness(content: content, appearance: a, size: Self.sizes(window), translation: Self.snapshot(Self.book, ratio: ratio))
        defer { h.close() }
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 1)
        let cell = h.cell(row) as! ParagraphCell
        let width = h.list.bounds.width
        // On whole device pixels: the split, the rule half a point before it, the columns from the rule.
        let scale = h.list.traitCollection.displayScale
        let split = (width * CGFloat(ratio) * scale).rounded() / scale
        let ruleX = ((split - 0.5) * scale).rounded() / scale
        let original = Self.book.chapters[0].paragraphs[1]
        let input = ParagraphStyleInput(appearance: a, palette: a.theme, language: nil)
        let originalWidth = ruleX - 12 - 32
        let originalHeight = Self.textHeight(original, input, width: originalWidth)
        let translationInput = ParagraphStyleInput(appearance: a, palette: a.theme, language: "ru")
        let translationX = ruleX + 1 + 12
        let translationWidth = width - 32 - translationX
        let translationHeight = Self.textHeight("Перевод: \(original)", translationInput, width: translationWidth, ink: .translation)
        let label = "\(window) \(ratio)"
        // UIKit keeps a frame as centre and bounds: a third-of-a-point width comes back 1e-14 off.
        let o = cell.textBlock.textFrame
        #expect(abs(o.minX - 32) < 0.001 && o.minY == 0 && abs(o.width - originalWidth) < 0.001 && o.height == originalHeight, "\(label): \(o)")
        let t = Self.translationFrame(cell)
        #expect(abs(t.minX - translationX) < 0.001 && t.minY == 0, "\(label): \(t)")
        #expect(abs(t.width - translationWidth) < 0.001 && t.height == translationHeight, "\(label): \(t)")
        #expect(abs(t.maxX - (width - 32)) < 0.001, "\(label)")
        let tallest = max(originalHeight, translationHeight)
        #expect(cell.rule.frame == CGRect(x: ruleX, y: 0, width: 1, height: tallest), "\(label): \(cell.rule.frame)")
        #expect(cell.rule.backgroundColor == ReaderPalette.of(a.theme).rule)
        #expect(!cell.rule.isHidden && !cell.translationColumn.isHidden)
        #expect(abs(h.controller.frame(of: row)!.height - (tallest + 18)) <= 1 / h.list.traitCollection.displayScale, "\(label)")
        // The translation's look: the original's style in ink2.
        #expect(cell.translationBlock.attributedText.isEqual(to: JustifiedColumnsTests.asDrawn(
            ParagraphLayout.attributed("Перевод: \(original)", translationInput, ink: .translation), width: translationWidth)))
        #expect(cell.translationBlock.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == ReaderPalette.of(a.theme).ink2)
        // Mastheads and the end padding stay full width.
        let masthead = h.cell(0) as! MastheadCell
        #expect(masthead.numberLabel.frame.minX == 32 && masthead.numberLabel.frame.width == width - 64)
        #expect(h.controller.frame(of: 0)!.width == width)
    }

    @Test("a translation three times longer grows the row to the translation; a shorter one leaves the row at the original's height")
    func rowIsTheTallerColumn() async {
        let content = await Self.content(Self.book)
        let a = Self.appearance()
        let original = Self.book.chapters[0].paragraphs[2]
        var snapshot = Self.snapshot(Self.book) { _, p, text in p == 2 ? String(repeating: text + " ", count: 3) : "Short." }
        let h = ReaderListHarness(content: content, appearance: a, translation: snapshot)
        defer { h.close() }
        let input = ParagraphStyleInput(appearance: a, palette: a.theme, language: nil)
        let pixel = 1 / h.list.traitCollection.displayScale
        let long = content.index.itemIndexOf(chapter: 0, paragraph: 2)
        let longCell = h.cell(long) as! ParagraphCell
        let originalHeight = Self.textHeight(original, input, width: longCell.textBlock.textFrame.width)
        let longHeight = Self.translationFrame(longCell).height
        #expect(longHeight > 2.5 * originalHeight)
        #expect(abs(h.controller.frame(of: long)!.height - (longHeight + 18)) <= pixel)
        let short = content.index.itemIndexOf(chapter: 0, paragraph: 1)
        let shortCell = h.cell(short) as! ParagraphCell
        #expect(Self.translationFrame(shortCell).height < originalHeight)
        #expect(abs(h.controller.frame(of: short)!.height - (shortCell.textBlock.textFrame.height + 18)) <= pixel)
        // The long one arriving later grows the row it is in.
        snapshot.translations[0]![1] = String(repeating: original + " ", count: 3)
        h.show(snapshot)
        let grown = h.cell(short) as! ParagraphCell
        #expect(abs(h.controller.frame(of: short)!.height - (Self.translationFrame(grown).height + 18)) <= pixel)
        #expect(h.controller.frame(of: short)!.height > 2.5 * originalHeight)
    }

    @Test("an awaited translation shows three bars (textSize × 0.78 tall, 100 %, 100 %, 60 %, max(size × line height − bar, 4) apart) read as \"Translating\"; a blank original never does")
    func placeholder() async {
        let book = makeBook([("One", ["", "A paragraph that waits.", "   ", "Done."], [])])
        let content = await Self.content(book)
        let a = Self.appearance { $0.textSize = 20; $0.lineHeight = 1.5 }
        let snapshot = Self.snapshot(book) { _, p, _ in p == 3 ? "Готово." : nil }
        let h = ReaderListHarness(content: content, appearance: a, translation: snapshot)
        defer { h.close() }
        let waiting = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 1)) as! ParagraphCell
        #expect(!waiting.placeholder.isHidden)
        #expect(waiting.translationText == nil)
        let bar: CGFloat = 20 * 0.78, gap = max(20 * 1.5 - bar, 4)
        #expect(waiting.placeholder.bars.map(\.frame.height) == [bar, bar, bar])
        let width = waiting.translationColumn.bounds.width
        #expect(waiting.placeholder.bars.map(\.frame.width) == [width, width, width * 0.6])
        let tops = waiting.placeholder.bars.map(\.frame.minY)
        #expect(zip(tops, [0, bar + gap, 2 * (bar + gap)]).allSatisfy { abs($0 - $1) < 0.001 }, "\(tops)")
        #expect(waiting.placeholder.bars.allSatisfy { $0.layer.cornerRadius == 3 && $0.backgroundColor == ReaderPalette.of(a.theme).bg3 })
        #expect(waiting.placeholder.height == 3 * bar + 2 * gap)
        #expect(waiting.placeholder.isAccessibilityElement && waiting.placeholder.accessibilityLabel == "Translating")
        #expect(waiting.placeholder.accessibilityIdentifier == "translation_0_1")
        // The 4 pt floor between the bars.
        #expect(TranslationPlaceholderView.Metrics(Self.appearance { $0.textSize = 14; $0.lineHeight = 0.5 }).gap == 4)
        for p in [0, 2] {
            let blank = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: p)) as! ParagraphCell
            #expect(blank.placeholder.isHidden, "paragraph \(p)")
            #expect(blank.translationText == "", "paragraph \(p)")
        }
        let done = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 3)) as! ParagraphCell
        #expect(done.placeholder.isHidden && done.translationText == "Готово.")
    }

    @Test("the placeholder shimmers, and cross-fades into the text when it arrives; with Reduce Motion neither",
          arguments: [false, true])
    func shimmerAndCrossFade(reduceMotion: Bool) async {
        let content = await Self.content(Self.book)
        var snapshot = Self.snapshot(Self.book) { _, p, text in p == 1 ? nil : text }
        let h = ReaderListHarness(content: content, translation: snapshot, reduceMotion: reduceMotion)
        defer { h.close() }
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 1)
        let cell = h.cell(row) as! ParagraphCell
        #expect(cell.placeholder.isShimmering == !reduceMotion)
        snapshot.translations[0]![1] = "Пришло."
        h.controller.update(translation: snapshot)
        let same = h.list.cellForItem(at: IndexPath(item: row, section: 0)) as! ParagraphCell
        #expect(same.translationText == "Пришло.")
        let fade = same.translationColumn.layer.animation(forKey: ParagraphCell.resolveAnimationKey)
        #expect((fade != nil) == !reduceMotion)
        if let fade { #expect(fade.duration == 0.25) }
        #expect(!same.placeholder.isShimmering)
        // Text replacing text does not fade.
        h.layout()
        same.translationColumn.layer.removeAllAnimations()
        snapshot.translations[0]![1] = "Другое."
        h.controller.update(translation: snapshot)
        #expect(same.translationColumn.layer.animation(forKey: ParagraphCell.resolveAnimationKey) == nil)
    }

    @Test("the shimmer survives a trip to the background, stops when the cell ends display or goes back to the pool, and follows Reduce Motion when it is switched")
    func shimmerLifecycle() async {
        let content = await Self.content(Self.book)
        let snapshot = Self.snapshot(Self.book) { _, p, text in p == 1 ? nil : text }
        let h = ReaderListHarness(content: content, translation: snapshot, reduceMotion: false)
        defer { h.close() }
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 1)
        let cell = h.cell(row) as! ParagraphCell
        #expect(cell.placeholder.isShimmering)
        // In the background Core Animation drops the layers' animations; back in front they return.
        for bar in cell.placeholder.bars { bar.layer.sublayers?.forEach { $0.removeAllAnimations() } }
        #expect(!cell.placeholder.isShimmering)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        #expect(cell.placeholder.isShimmering, "back in front")
        // Reduce Motion switched on, then off.
        h.controller.reduceMotionOverride = true
        NotificationCenter.default.post(name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        #expect(!cell.placeholder.isShimmering, "Reduce Motion on")
        h.controller.reduceMotionOverride = false
        NotificationCenter.default.post(name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        #expect(cell.placeholder.isShimmering, "Reduce Motion off")
        // Display ends: it stops; displayed again: it runs; back to the pool: it stops.
        let path = IndexPath(item: row, section: 0)
        h.controller.collectionView(h.list, didEndDisplaying: cell, forItemAt: path)
        #expect(!cell.placeholder.isShimmering, "ended display")
        h.controller.collectionView(h.list, willDisplay: cell, forItemAt: path)
        #expect(cell.placeholder.isShimmering, "displayed again")
        cell.prepareForReuse()
        #expect(!cell.placeholder.isShimmering, "in the pool")
    }

    @Test("a cell from the pool shown again for the same paragraph does not cross-fade; a shown cell whose translation arrives does")
    func noFadeFromThePool() {
        let a = Self.appearance()
        let input = ParagraphStyleInput(appearance: a, palette: a.theme, language: nil)
        func drawing(_ content: TranslationDrawing.Content) -> TranslationDrawing {
            TranslationDrawing(ratio: 0.5, originalOnRight: false, content: content, language: "ru", palette: ReaderPalette.of(.PAPER), reduceMotion: false)
        }
        let waiting = drawing(.placeholder(TranslationPlaceholderView.Metrics(a)))
        let arrived = drawing(.text(ParagraphLayout.attributed("Пришло.", input, ink: .translation), note: nil))
        let original = ParagraphLayout.attributed("Arrived.", input)
        let cell = ParagraphCell(frame: CGRect(x: 0, y: 0, width: 393, height: 100))
        cell.configure(text: original, margin: 32, spacing: 18, chapter: 0, paragraph: 1, translation: waiting)
        cell.prepareForReuse()
        cell.configure(text: original, margin: 32, spacing: 18, chapter: 0, paragraph: 1, translation: arrived)
        #expect(cell.translationColumn.layer.animation(forKey: ParagraphCell.resolveAnimationKey) == nil, "from the pool")
        cell.configure(text: original, margin: 32, spacing: 18, chapter: 0, paragraph: 1, translation: waiting)
        cell.configure(text: original, margin: 32, spacing: 18, chapter: 0, paragraph: 1, translation: arrived)
        #expect(cell.translationColumn.layer.animation(forKey: ParagraphCell.resolveAnimationKey) != nil, "shown, then arrived")
    }

    // MARK: Notes

    @Test("the four note labels: from German, original, Latin not translated, German not translated")
    func noteLabels() {
        let labels = [
            ParagraphNote.translatedFrom(.german), .original("ru"), .original("la"), .needsModel(.german, .bergamot),
        ].map { ParagraphNoteView.Drawing.label($0, target: .russian) }
        #expect(labels == ["DE · from German", "RU · original", "LA · Latin, not translated", "DE · German, not translated"])
        #expect(ParagraphNoteView.Drawing.label(.translatedFrom(.ukrainian), target: .english) == "UA · from Ukrainian")
        #expect(ParagraphNoteView.languageName("xx-zz") == "XX-ZZ")
    }

    @Test("the button's four states: Download and translate (filled), Downloading… 40 %, Downloading…, Download failed — retry")
    func buttonTitles() {
        let titles = [nil, LanguageDownload.running(0.4), .running(nil), .failed].map(ParagraphNoteView.Drawing.buttonTitle)
        #expect(titles == ["Download and translate", "Downloading… 40%", "Downloading…", "Download failed — retry"])
        // A progress that is not a number reads as unknown; one outside 0…1 is clamped (never a trap).
        let odd = [Float.nan, .infinity, -1, 2].map { ParagraphNoteView.Drawing.buttonTitle(.running($0)) }
        #expect(odd == ["Downloading…", "Downloading…", "Downloading… 0%", "Downloading… 100%"])
    }

    // MARK: Pixels

    @Test("columns on device pixels: at 393 and 375 pt, ratios 0.3 / 0.37 / 0.5 / 0.7, scale 2 and 3, either side — every origin and width × scale is whole, no column overlaps the rule, margins + columns + gaps + rule make the row",
          arguments: [CGFloat(393), 375], [CGFloat(2), 3])
    func columnsOnPixels(width: CGFloat, scale: CGFloat) {
        func whole(_ v: CGFloat) -> Bool { abs((v * scale) - (v * scale).rounded()) < 1e-6 }
        for ratio: CGFloat in [0.3, 0.37, 0.5, 0.7] {
            for onRight in [false, true] {
                let c = ParagraphCell.columns(width: width, ratio: ratio, originalOnRight: onRight, margin: 32, scale: scale)
                let label = "\(width) \(scale) \(ratio) \(onRight)"
                for rect in [c.original, c.column, c.rule] {
                    #expect(whole(rect.minX) && whole(rect.size.width), "\(label): \(rect)")
                }
                let (left, right) = onRight ? (c.column, c.original) : (c.original, c.column)
                #expect(left.maxX + 12 == c.rule.minX && c.rule.maxX + 12 == right.minX, "\(label)")
                #expect(abs(32 + left.size.width + 12 + 1 + 12 + right.size.width + 32 - width) < 1e-9, "\(label)")
                // The rule is the nearest pixel to half a point before the original's share.
                let share = width * (onRight ? 1 - ratio : ratio)
                #expect(abs(c.rule.midX - share) <= 1 / scale + 1e-9, "\(label): rule \(c.rule.midX), share \(share)")
            }
        }
    }

    @Test("a 320 pt list (Slide Over) at the widest margins, ratio 0.3 and 0.7: both columns positive (the narrow one 36 pt: no minimum readable width, the text wraps narrowly), no overlap, and the row lays out",
          arguments: [Float(0.3), 0.7])
    func slideOver(ratio: Float) async {
        let content = await Self.content(Self.book)
        let a = Self.appearance { $0.horizontalMargin = ReadingDefaults.HORIZONTAL_MARGIN_RANGE.upperBound }
        let h = ReaderListHarness(
            content: content, appearance: a, size: CGSize(width: 320, height: 900), translation: Self.snapshot(Self.book, ratio: ratio))
        defer { h.close() }
        let cell = h.cell(1) as! ParagraphCell
        let f = cell.frames(width: h.list.bounds.width)
        #expect(f.original.size.width > 0 && f.column.size.width > 0, "\(f)")
        #expect(abs(min(f.original.size.width, f.column.size.width) - 36) <= 1, "\(f)")
        #expect(f.original.maxX <= f.rule.minX && f.rule.maxX <= f.column.minX, "\(f)")
        #expect(h.controller.frame(of: 1)!.height == f.height || abs(h.controller.frame(of: 1)!.height - f.height) <= 1 / h.list.traitCollection.displayScale)
        #expect(!cell.translationText!.isEmpty)
    }

    /// Chapter 0's paragraphs 1–3 in other languages (Android ParagraphNoteUiTest's notes).
    static func notedSnapshot(_ downloads: [Language: LanguageDownload] = [:]) -> TranslationSnapshot {
        var s = snapshot(book)
        s.notes = [0: [1: .translatedFrom(.german), 2: .original("la"), 3: .needsModel(.german, .bergamot)]]
        s.downloads = downloads
        return s
    }

    @Test("each paragraph in another language says what happened to it")
    func eachParagraphInAnotherLanguageSaysWhatHappenedToIt() async {
        let content = await Self.content(Self.book)
        let h = ReaderListHarness(content: content, translation: Self.notedSnapshot())
        defer { h.close() }
        let expected = [1: "DE · from German", 2: "LA · Latin, not translated", 3: "DE · German, not translated"]
        for (p, text) in expected {
            let cell = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: p)) as! ParagraphCell
            #expect(!cell.noteView.isHidden, "\(p)")
            #expect(cell.noteView.label.text == text, "\(p)")
            #expect(cell.noteView.label.accessibilityIdentifier == "paragraph_note")
            // The note line is above the text, inside the column.
            #expect(cell.translationBlock.textFrame.minY >= cell.noteView.frame.maxY, "\(p)")
            #expect(cell.noteView.label.font.familyName.contains("JetBrains"), "\(p): \(cell.noteView.label.font.familyName)")
        }
        // Translated from German: its translation. Original and missing pack: the original text.
        let translated = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 1)) as! ParagraphCell
        #expect(translated.translationText == "Перевод: \(Self.book.chapters[0].paragraphs[1])")
        #expect(translated.noteView.button.isHidden)
        for p in [2, 3] {
            let cell = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: p)) as! ParagraphCell
            #expect(cell.translationText == Self.book.chapters[0].paragraphs[p], "\(p)")
        }
        let plain = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 0)) as! ParagraphCell
        #expect(plain.noteView.isHidden)
    }

    @Test("the button asks for the paragraph's model, and shows the download while it runs")
    func theButtonAsksForTheParagraphsModelAndShowsTheDownloadWhileItRuns() async {
        let content = await Self.content(Self.book)
        let h = ReaderListHarness(content: content, translation: Self.notedSnapshot())
        defer { h.close() }
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 3)
        var cell = h.cell(row) as! ParagraphCell
        let button = cell.noteView.button
        #expect(!button.isHidden)
        #expect(button.accessibilityLabel == "Download and translate")
        #expect(button.accessibilityTraits.contains(.button))
        #expect(button.configuration?.attributedTitle.map { String($0.characters) } == "DOWNLOAD AND TRANSLATE")
        #expect(button.configuration?.background.backgroundColor == ReaderPalette.of(.PAPER).ink, "filled")
        button.sendActions(for: .touchUpInside)
        #expect(h.downloads == [.german])
        button.sendActions(for: .touchUpInside)
        #expect(h.downloads == [.german, .german], "once per tap")
        h.show(Self.notedSnapshot([.german: .running(0.4)]))
        cell = h.cell(row) as! ParagraphCell
        #expect(cell.noteView.button.accessibilityLabel == "Downloading… 40%")
        #expect(cell.noteView.button.configuration?.background.backgroundColor == ReaderPalette.of(.PAPER).bg2, "outlined")
        cell.noteView.button.sendActions(for: .touchUpInside)
        #expect(h.downloads == [.german, .german], "not while running")
        h.show(Self.notedSnapshot([.german: .running(nil)]))
        cell = h.cell(row) as! ParagraphCell
        #expect(cell.noteView.button.accessibilityLabel == "Downloading…")
        cell.noteView.button.sendActions(for: .touchUpInside)
        #expect(h.downloads == [.german, .german])
        h.show(Self.notedSnapshot([.german: .failed]))
        cell = h.cell(row) as! ParagraphCell
        #expect(cell.noteView.button.accessibilityLabel == "Download failed — retry")
        cell.noteView.button.sendActions(for: .touchUpInside)
        #expect(h.downloads == [.german, .german, .german])
    }

    @Test("a running download shows its progress instead of the button")
    func aRunningDownloadShowsItsProgressInsteadOfTheButton() async {
        let content = await Self.content(Self.book)
        let h = ReaderListHarness(content: content, translation: Self.notedSnapshot([.german: .running(0.4)]))
        defer { h.close() }
        let cell = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 3)) as! ParagraphCell
        #expect(cell.noteView.button.configuration?.attributedTitle.map { String($0.characters) } == "DOWNLOADING… 40%")
        #expect(cell.noteView.button.accessibilityTraits.contains(.notEnabled))
    }

    @Test("the note line's height: label, 6 pt, the button, 6 + 2 pt, 4 pt under all; the row holds note and text")
    func noteLineHeight() async {
        let content = await Self.content(Self.book)
        let h = ReaderListHarness(content: content, translation: Self.notedSnapshot())
        defer { h.close() }
        let cell = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 3)) as! ParagraphCell
        let note = cell.noteView
        #expect(note.button.frame.minY == note.label.frame.maxY + 6)
        #expect(note.frame.height == note.button.frame.maxY + 6 + 2 + 4)
        let labelOnly = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 1)) as! ParagraphCell
        #expect(labelOnly.noteView.frame.height == labelOnly.noteView.label.frame.maxY + 4)
        #expect(Self.translationFrame(cell).minY == note.frame.maxY)
    }

    // MARK: One column

    @Test("hidden or off: every row's frame and every original's text frame are 1C's one-column ones",
          arguments: ["phone", "tablet"])
    func hiddenIsOneColumn(window: String) async {
        let content = await Self.content(Self.book)
        let one = ReaderListHarness(content: content, size: Self.sizes(window))
        defer { one.close() }
        var hidden = Self.snapshot(Self.book) { _, _, text in String(repeating: text, count: 3) }
        hidden.shown = false
        let two = ReaderListHarness(content: content, size: Self.sizes(window), translation: hidden)
        defer { two.close() }
        let rows = content.index.rows.indices
        for row in rows {
            _ = one.cell(row)
            _ = two.cell(row)
            #expect(one.controller.frame(of: row) == two.controller.frame(of: row), "\(window) row \(row)")
            if let a = one.cell(row) as? ParagraphCell, let b = two.cell(row) as? ParagraphCell {
                #expect(a.textBlock.frame == b.textBlock.frame, "\(window) row \(row)")
                #expect(b.translationColumn.isHidden && b.rule.isHidden && b.accessibilityElements == nil)
            }
        }
        // Shown, then hidden again: back to one column.
        hidden.shown = true
        two.show(hidden)
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 1)
        #expect(two.controller.frame(of: row) != one.controller.frame(of: row))
        hidden.shown = false
        two.show(hidden)
        for row in rows {
            _ = one.cell(row)
            _ = two.cell(row)
            #expect(one.controller.frame(of: row) == two.controller.frame(of: row), "\(window) again row \(row)")
        }
    }

    // MARK: Languages and accessibility

    @Test("hyphenation: the original takes the book's language (none when unknown), the translation the target; a paragraph shown as it is takes its own")
    func hyphenationLanguages() async {
        let content = await Self.content(Self.book)
        var snapshot = Self.snapshot(Self.book, target: .german)
        snapshot.notes = [0: [2: .original("la")]]
        let unknown = ReaderListHarness(content: content, translation: snapshot)
        defer { unknown.close() }
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 1)
        let cell = unknown.cell(row) as! ParagraphCell
        #expect(cell.textBlock.attributedText.attribute(.languageIdentifier, at: 0, effectiveRange: nil) == nil)
        #expect(cell.translationBlock.attributedText.attribute(.languageIdentifier, at: 0, effectiveRange: nil) as? String == "de")
        #expect(cell.translationBlock.accessibilityLanguage == "de")
        let latin = unknown.cell(content.index.itemIndexOf(chapter: 0, paragraph: 2)) as! ParagraphCell
        #expect(latin.translationBlock.attributedText.attribute(.languageIdentifier, at: 0, effectiveRange: nil) as? String == "la")
        unknown.controller.update(sourceLanguage: "en")
        unknown.layout()
        let english = unknown.cell(row) as! ParagraphCell
        #expect(english.textBlock.attributedText.attribute(.languageIdentifier, at: 0, effectiveRange: nil) as? String == "en")
    }

    @Test("accessibility: the original one static-text element (original_c_p), then the note, the button, the translation (translation_c_p, in the target language)")
    func accessibility() async {
        let content = await Self.content(Self.book)
        let h = ReaderListHarness(content: content, translation: Self.notedSnapshot())
        defer { h.close() }
        let cell = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 3)) as! ParagraphCell
        #expect(cell.textBlock.accessibilityIdentifier == "original_0_3")
        #expect(cell.textBlock.isAccessibilityElement && cell.textBlock.accessibilityTraits == .staticText)
        #expect(cell.translationBlock.accessibilityIdentifier == "translation_0_3")
        #expect(cell.translationBlock.isAccessibilityElement)
        let elements = cell.accessibilityElements as? [NSObject]
        #expect(elements == [cell.textBlock, cell.noteView.label, cell.noteView.button, cell.translationBlock])
        let plain = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 0)) as! ParagraphCell
        #expect(plain.accessibilityElements as? [NSObject] == [plain.textBlock, plain.translationBlock])
        #expect(plain.translationBlock.accessibilityLanguage == "ru")
        #expect(plain.translationBlock.accessibilityLabel == "Перевод: \(Self.book.chapters[0].paragraphs[0])")
    }

    @Test("a right-to-left book: the original on the right, right to left; a left-to-right translation on the left, left to right")
    func rightToLeftOriginal() async {
        let arabic = "كان النهر يجري ببطء أمام الطاحونة، وكانت ابنة الطحان تراقب الماء يحمل الأوراق نحو البحر."
        let book = makeBook([("One", [arabic, arabic], [])])
        let content = await Self.content(book)
        let snapshot = Self.snapshot(book, ratio: 0.6, target: .english) { _, _, _ in "The river ran slowly past the mill." }
        let h = ReaderListHarness(content: content, translation: snapshot, sourceLanguage: "ar")
        defer { h.close() }
        let cell = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: 0)) as! ParagraphCell
        let width = h.list.bounds.width
        let scale = h.list.traitCollection.displayScale
        let split = (width * 0.4 * scale).rounded() / scale
        let ruleX = ((split - 0.5) * scale).rounded() / scale
        #expect(abs(cell.textBlock.textFrame.minX - (ruleX + 1 + 12)) < 0.001)
        #expect(abs(cell.textBlock.textFrame.maxX - (width - 32)) < 0.001)
        let t = Self.translationFrame(cell)
        #expect(t.minX == 32 && abs(t.maxX - (ruleX - 12)) < 0.001)
        #expect(cell.rule.frame.minX == ruleX)
        let style = { (s: NSAttributedString) in s.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle }
        #expect(style(cell.textBlock.attributedText).baseWritingDirection == .rightToLeft)
        #expect(style(cell.translationBlock.attributedText).baseWritingDirection == .leftToRight)
        #expect(cell.textBlock.attributedText.attribute(.languageIdentifier, at: 0, effectiveRange: nil) as? String == "ar")
    }

    // MARK: Extreme layout (Review Focus 5)

    @Test("the narrowest phone (375 pt), text size 30, ratio 0.3 and 0.7: both columns at least 60 pt wide (default margins) and positive at the widest margins; a 50,000-character pair costs at most 2.5 × one column of it at the narrower width, under 4 s",
          arguments: [Float(0.3), 0.7])
    func extremeLayout(ratio: Float) async {
        let long = String(String(repeating: "Mississippi steamboats outmanoeuvred extraordinarily ", count: 1_000).prefix(50_000))
        let book = makeBook([("Long", ["A short original.", long], [])])
        let content = await Self.content(book)
        let a = Self.appearance { $0.textSize = 30 }
        let snapshot = Self.snapshot(book, ratio: ratio) { _, _, text in text }
        let narrow = CGSize(width: 375, height: 667)
        let h = ReaderListHarness(content: content, appearance: a, size: narrow, translation: snapshot)
        defer { h.close() }
        let cell = h.cell(1) as! ParagraphCell
        #expect(cell.textBlock.textFrame.width >= 60, "\(cell.textBlock.textFrame)")
        #expect(Self.translationFrame(cell).width >= 60, "\(Self.translationFrame(cell))")
        #expect(cell.textBlock.textFrame.maxX <= cell.rule.frame.minX && cell.rule.frame.maxX <= Self.translationFrame(cell).minX)
        var wide = a
        wide.horizontalMargin = ReadingDefaults.HORIZONTAL_MARGIN_RANGE.upperBound
        h.update(appearance: wide)
        let squeezed = h.cell(1) as! ParagraphCell
        let frames = squeezed.frames(width: narrow.width)
        // `size.width`, not `width`: a CGRect's `width` is never negative.
        #expect(frames.original.size.width > 0 && frames.column.size.width > 0, "\(frames)")
        #expect(frames.original.maxX <= frames.rule.minX && frames.rule.maxX <= frames.column.minX, "\(frames)")
        // The 50,000-character pair (the 1C suite's text, justified and hyphenated), measured as the
        // list measures a row (ruling R3): TextKit's cost for that text in a narrow column is the
        // platform's, so the pair is held relative to the one-column layout of the same text at the
        // narrower column's width and size in the same run — at most 2.5 × — and under a 4 s hang guard.
        let scale = h.list.traitCollection.displayScale
        let columns = ParagraphCell.columns(
            width: narrow.width, ratio: CGFloat(ratio), originalOnRight: false, margin: 32, scale: scale)
        let narrowest = min(columns.original.width, columns.column.width)
        for size in [ReadingDefaults.TEXT_SIZE, 30] {
            var style = a
            style.textSize = size
            let input = ParagraphStyleInput(appearance: style, palette: style.theme, language: "en")
            let one = TextBlockView()
            var start = Date()
            one.set(ParagraphLayout.attributed(long, input))
            _ = one.height(forWidth: narrowest)
            let single = Date().timeIntervalSince(start)
            let pair = ParagraphCell(frame: .zero)
            start = Date()
            pair.configure(
                text: ParagraphLayout.attributed(long, input), margin: 32, spacing: 18, chapter: 0, paragraph: 1,
                translation: TranslationDrawing(
                    ratio: CGFloat(ratio), originalOnRight: false,
                    content: .text(ParagraphLayout.attributed(long, input, ink: .translation), note: nil),
                    language: "en", palette: ReaderPalette.of(.PAPER), reduceMotion: true, scale: scale))
            let height = pair.measure(width: narrow.width)
            let seconds = Date().timeIntervalSince(start)
            print("TwoColumnRowTests.extremeLayout ratio \(ratio) size \(size): one column \(single) s, pair \(seconds) s")
            #expect(height > 10_000)
            #expect(seconds <= 2.5 * single, "\(ratio) size \(size): pair \(seconds) s, one column \(single) s")
            #expect(seconds < 4, "\(ratio) size \(size): \(seconds) s")
        }
    }

    @Test("a 50,000-character translation is drawn in bands that follow the list: after the offset moves and one layout pass of the list, its visible bands exist")
    func longTranslationDrawnInBands() async {
        let long = String(String(repeating: "Mississippi steamboats outmanoeuvred extraordinarily ", count: 1_000).prefix(50_000))
        let book = makeBook([("Long", ["Short."], [])])
        let content = await Self.content(book)
        let h = ReaderListHarness(content: content, translation: Self.snapshot(book) { _, _, _ in long })
        defer { h.close() }
        let list = h.list
        let frame = h.controller.frame(of: 1)!
        #expect(frame.height > 10 * list.bounds.height)
        for y in [frame.minY + frame.height / 3, frame.minY + frame.height / 2, frame.maxY - list.bounds.height] {
            list.contentOffset.y = y
            list.layoutIfNeeded()
            let cell = list.cellForItem(at: IndexPath(item: 1, section: 0)) as! ParagraphCell
            let text = cell.translationBlock
            #expect(text.isBanded)
            let visible = list.convert(list.bounds, to: text).intersection(text.bounds)
            let bands = text.slices.values.map(\.frame).sorted { $0.minY < $1.minY }
            var reached = visible.minY
            for band in bands where band.minY <= reached { reached = max(reached, band.maxY) }
            #expect(reached >= visible.maxY, "at \(y): bands \(bands) for \(visible)")
            #expect(bands.count <= Int((list.bounds.height / TextBlockView.bandHeight).rounded(.up)) + 3)
        }
    }
}
