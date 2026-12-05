import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// The reader list's rows, laid out in a window: one rule per test, values read back from the views.
@MainActor
struct ReaderListLayoutTests {
    private static func content(_ book: Book, showIllustrations: Bool = true) async -> ReaderContent {
        await ReaderContent.make(book: book, showIllustrations: showIllustrations, sizes: PictureSizes())
    }

    private static func appearance(_ change: (inout ReadingAppearance) -> Void = { _ in }) -> ReadingAppearance {
        var a = ReadingAppearance.defaults
        change(&a)
        return a
    }

    private static let threeChapters = makeBook([
        ("The Beginning", prose(3, chapter: 0), []),
        ("  ", prose(3, chapter: 1), []),
        ("A title long enough to wrap over more than one line between the page margins of a phone", prose(2, chapter: 2), []),
    ])

    /// The height TextKit gives `text` at `width` through ParagraphLayout, computed now (not a literal).
    private static func textHeight(_ text: String, _ input: ParagraphStyleInput, width: CGFloat) -> CGFloat {
        let view = TextBlockView()
        view.set(ParagraphLayout.attributed(text, input))
        return view.height(forWidth: width)
    }

    // MARK: The list

    @Test("one section, one column, compositional, no inset adjustment, no indicator, no scroll-to-top, bg, fills the safe area")
    func listConfiguration() async {
        let h = ReaderListHarness(content: await Self.content(Self.threeChapters), appearance: Self.appearance { $0.theme = .SEPIA })
        defer { h.close() }
        let list = h.list
        #expect(list.collectionViewLayout is UICollectionViewCompositionalLayout)
        #expect(list.numberOfSections == 1)
        #expect(list.contentInsetAdjustmentBehavior == .never)
        #expect(!list.showsVerticalScrollIndicator)
        #expect(!list.scrollsToTop)
        #expect(list.backgroundColor == ReaderPalette.of(.SEPIA).bg)
        #expect(list.frame == h.controller.view.safeAreaLayoutGuide.layoutFrame)
        #expect(h.controller.readingHeight == h.controller.view.safeAreaLayoutGuide.layoutFrame.height)
        #expect(!h.controller.visibleRows.isEmpty)
        for row in h.controller.visibleRows {
            let frame = h.controller.frame(of: row)!
            #expect(frame.minX == 0 && frame.width == list.bounds.width, "row \(row)")
        }
    }

    @Test("the row list of en-novel is the BookItemIndex's, row for row")
    func enNovelRows() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let content = await Self.content(try await files.parse("en-novel.epub"))
        let h = ReaderListHarness(content: content)
        defer { h.close() }
        let rows = content.index.rows
        #expect(h.list.numberOfItems(inSection: 0) == rows.count)
        var seen: [Int: String] = [:]
        var y: CGFloat = 0
        while true {
            h.list.contentOffset.y = y
            h.layout()
            for case let cell as ReaderRowCell in h.list.visibleCells {
                let item = h.list.indexPath(for: cell)!.item
                seen[item] = Self.identifier(of: cell)
                #expect(cell.row == rows[item], "row \(item)")
            }
            let end = h.list.contentSize.height - h.list.bounds.height
            if y >= end { break }
            y = min(end, y + h.list.bounds.height * 0.8)
        }
        #expect(seen.count == rows.count)
        for (item, row) in rows.enumerated() {
            #expect(seen[item] == Self.expectedIdentifier(row), "row \(item)")
        }
    }

    private static func identifier(of cell: UICollectionViewCell) -> String? {
        switch cell {
        case let c as ParagraphCell: c.textBlock.accessibilityIdentifier
        case let c as IllustrationCell: c.imageView.accessibilityIdentifier
        default: cell.accessibilityIdentifier
        }
    }

    private static func expectedIdentifier(_ row: ReaderRow) -> String {
        switch row {
        case let .masthead(c): "masthead_\(c)"
        case let .paragraph(c, p): "original_\(c)_\(p)"
        case .image: "illustration"
        case .endPadding: "end_padding"
        }
    }

    // MARK: Masthead

    @Test("masthead: 56 pt on chapter 0, “— N —” mono 11 kern 0.6 ink4, 4 pt, italic title 14 ink2, 10 pt, 48×1 rule, 8 pt")
    func masthead() async {
        let h = ReaderListHarness(content: await Self.content(Self.threeChapters))
        defer { h.close() }
        let palette = ReaderPalette.of(.PAPER)
        let cell = h.cell(0) as! MastheadCell
        let width = cell.bounds.width
        let number = cell.numberLabel.attributedText!
        #expect(number.string == "— 1 —")
        let font = number.attribute(.font, at: 0, effectiveRange: nil) as! UIFont
        #expect(font.fontName.hasPrefix("JetBrainsMono"))
        #expect(font.pointSize == 11)
        #expect(number.attribute(.kern, at: 0, effectiveRange: nil) as? Double == 0.6)
        #expect(number.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == palette.ink4)
        #expect(cell.numberLabel.textAlignment == .center)
        #expect(cell.numberLabel.frame.minY == 56)
        #expect(cell.numberLabel.frame.minX == 32 && cell.numberLabel.frame.width == width - 64)

        #expect(!cell.titleLabel.isHidden)
        #expect(cell.titleLabel.text == "The Beginning")
        #expect(cell.titleLabel.font.fontName == "Newsreader16pt-Italic")
        #expect(cell.titleLabel.font.pointSize == 14)
        #expect(cell.titleLabel.textColor == palette.ink2)
        #expect(cell.titleLabel.textAlignment == .center)
        #expect(cell.titleLabel.frame.minY == cell.numberLabel.frame.maxY + 4)

        #expect(cell.rule.frame.size == CGSize(width: 48, height: 1))
        #expect(cell.rule.frame.minY == cell.titleLabel.frame.maxY + 10)
        #expect(cell.rule.frame.midX == width / 2)
        #expect(cell.rule.backgroundColor == palette.rule)
        #expect(h.controller.frame(of: 0)!.height == cell.rule.frame.maxY + 8)

        #expect(cell.isAccessibilityElement)
        #expect(cell.accessibilityTraits.contains(.header))
        #expect(cell.accessibilityLabel == "Chapter 1, The Beginning")
        #expect(cell.accessibilityIdentifier == "masthead_0")
    }

    @Test("masthead of a later chapter: 36 pt on top; a blank title is left out; a long title wraps between the margins")
    func laterMastheads() async {
        let h = ReaderListHarness(content: await Self.content(Self.threeChapters))
        defer { h.close() }
        let rows = h.controller.content.index.rows
        let second = h.cell(rows.firstIndex(of: .masthead(chapter: 1))!) as! MastheadCell
        #expect(second.numberLabel.attributedText?.string == "— 2 —")
        #expect(second.numberLabel.frame.minY == 36)
        #expect(second.titleLabel.isHidden)
        #expect(second.rule.frame.minY == second.numberLabel.frame.maxY + 10)
        #expect(second.accessibilityLabel == "Chapter 2")
        #expect(second.accessibilityIdentifier == "masthead_1")

        let third = h.cell(rows.firstIndex(of: .masthead(chapter: 2))!) as! MastheadCell
        let oneLine = third.titleLabel.font.lineHeight
        #expect(third.titleLabel.frame.height > 1.5 * oneLine)
        #expect(third.titleLabel.numberOfLines == 0)
        #expect(third.titleLabel.frame.minX == 32 && third.titleLabel.frame.width == third.bounds.width - 64)
    }

    @Test("the text size does not scale the masthead")
    func mastheadNotScaled() async {
        let h = ReaderListHarness(content: await Self.content(Self.threeChapters), appearance: Self.appearance { $0.textSize = 14 })
        defer { h.close() }
        let small = h.controller.frame(of: 0)!.height
        h.update(appearance: Self.appearance { $0.textSize = 30 })
        #expect(h.controller.frame(of: 0)!.height == small)
        #expect((h.cell(0) as! MastheadCell).titleLabel.font.pointSize == 14)
    }

    @Test("the masthead follows Dynamic Type, and its cached height with it")
    func mastheadDynamicType() async {
        let h = ReaderListHarness(content: await Self.content(Self.threeChapters))
        defer { h.close() }
        let large = h.controller.frame(of: 0)!.height
        h.controller.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
        h.layout()
        let cell = h.cell(0) as! MastheadCell
        #expect(cell.titleLabel.font.pointSize > 14)
        #expect(h.controller.frame(of: 0)!.height > large)
        #expect(h.controller.frame(of: 0)!.height == cell.rule.frame.maxY + 8)
    }

    // MARK: Paragraph

    @Test("paragraph: TextKit text between the margins, then the paragraph spacing; one static-text element")
    func paragraph() async {
        let book = Self.threeChapters
        let a = Self.appearance { $0.paragraphSpacing = 20; $0.textSize = 19 }
        let content = await Self.content(book)
        let h = ReaderListHarness(content: content, appearance: a)
        defer { h.close() }
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 1)
        let cell = h.cell(row) as! ParagraphCell
        let text = book.chapters[0].paragraphs[1]
        // No book language given to the list (Task 7 supplies the detected one): no language attribute.
        let input = ParagraphStyleInput(appearance: a, palette: a.theme, language: nil)
        let width = h.list.bounds.width - 64
        let height = Self.textHeight(text, input, width: width)
        #expect(cell.textBlock.textFrame == CGRect(x: 32, y: 0, width: width, height: height))
        #expect(h.controller.frame(of: row)!.height == height + 20)
        // One column: drawn as built, justified whatever the width in ems (17.3 here; ruling R11a).
        #expect(cell.textBlock.attributedText.isEqual(to: ParagraphLayout.attributed(text, input)))
        #expect(cell.textBlock.accessibilityIdentifier == "original_0_1")
        #expect(cell.textBlock.isAccessibilityElement)
        #expect(cell.textBlock.accessibilityTraits == .staticText)
        #expect(cell.textBlock.accessibilityLabel == text)
        #expect(!cell.isAccessibilityElement)
        #expect(!cell.textBlock.clipsToBounds && !cell.clipsToBounds && !cell.contentView.clipsToBounds)
        #expect(cell.backgroundColor == .clear && cell.contentView.backgroundColor == .clear)
        // An ordinary paragraph is one drawing view over the whole text view.
        #expect(!cell.textBlock.isBanded)
        #expect(cell.textBlock.slices.count == 1)
        #expect(cell.textBlock.slices[0]?.frame == cell.textBlock.bounds)
    }

    @Test("a paragraph row is exactly as wide as the list minus two margins, at margins 4, 32 and 48 (phone and tablet window)",
          arguments: [4, 32, 48], [ReaderListHarness.phone, ReaderListHarness.tablet])
    func paragraphMargins(margin: Int, window: CGSize) async {
        let h = ReaderListHarness(
            content: await Self.content(Self.threeChapters), appearance: Self.appearance { $0.horizontalMargin = Float(margin) },
            size: window)
        defer { h.close() }
        let cell = h.cell(1) as! ParagraphCell
        #expect(cell.textBlock.textFrame.minX == CGFloat(margin))
        #expect(cell.textBlock.textFrame.width == h.list.bounds.width - 2 * CGFloat(margin))
        let masthead = h.cell(0) as! MastheadCell
        #expect(masthead.numberLabel.frame.minX == CGFloat(margin))
    }

    @Test("changing the text size changes a paragraph's height; changing the theme does not, and the colours follow it")
    func textSizeAndTheme() async {
        let h = ReaderListHarness(content: await Self.content(Self.threeChapters), appearance: Self.appearance { $0.textSize = 16 })
        defer { h.close() }
        let before = h.controller.frame(of: 1)!.height
        h.update(appearance: Self.appearance { $0.textSize = 16; $0.theme = .NIGHT })
        #expect(h.controller.frame(of: 1)!.height == before)
        #expect(h.list.backgroundColor == ReaderPalette.of(.NIGHT).bg)
        let cell = h.cell(1) as! ParagraphCell
        #expect(cell.textBlock.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
            == ReaderPalette.of(.NIGHT).ink)
        h.update(appearance: Self.appearance { $0.textSize = 24; $0.theme = .NIGHT })
        #expect(h.controller.frame(of: 1)!.height > before)
    }

    @Test("a re-layout at the same width does not measure a paragraph again")
    func heightsCached() async {
        let h = ReaderListHarness(content: await Self.content(Self.threeChapters))
        defer { h.close() }
        let measured = h.controller.heights.measurements
        let measuredKeys = h.controller.heights.measuredCounts
        #expect(measured > 0)
        h.update(appearance: Self.appearance { $0.theme = .SEPIA })
        h.list.collectionViewLayout.invalidateLayout()
        h.layout()
        // UIKit may size a row for the first time after the invalidation (a row it had not sized yet):
        // that is a new height, not a repeat. No (row, width) is ever measured twice.
        #expect(h.controller.heights.mostMeasurementsOfOneKey == 1, "\(h.controller.heights.mostMeasurementsOfOneKey)")
        let after = h.controller.heights.measuredCounts
        #expect(measuredKeys.filter { after[$0.key] != $0.value }.isEmpty, "a height measured before was measured again")
        h.update(appearance: Self.appearance { $0.letterSpacing = 1 })
        #expect(h.controller.heights.measurements > measured)
    }

    // MARK: Picture

    @Test("a 2000×1000 picture in a 393 pt list with 32 pt margins is 329×164.5, padded 16 pt, centred, rounded, never taller than the cap")
    func picture() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let path = files.picture("wide.png", width: 2000, height: 1000)
        let book = makeBook([("One", prose(2), [ChapterImage(anchorParagraph: 1, path: path)])])
        let content = await Self.content(book)
        let h = ReaderListHarness(content: content)
        defer { h.close() }
        #expect(h.list.bounds.width == 393)
        let row = content.index.rows.firstIndex(of: .image(chapter: 0, image: 0))!
        let cell = h.cell(row) as! IllustrationCell
        #expect(cell.imageView.frame == CGRect(x: 32, y: 16, width: 329, height: 164.5))
        // The list rounds a row's height to whole pixels.
        #expect(abs(h.controller.frame(of: row)!.height - (164.5 + 32)) <= 1 / h.list.traitCollection.displayScale)
        #expect(cell.imageView.frame.height <= illustrationMaxHeight(readingHeight: h.controller.readingHeight))
        #expect(cell.imageView.layer.cornerRadius == 4)
        #expect(cell.imageView.clipsToBounds)
        #expect(cell.imageView.contentMode == .scaleAspectFit)
        #expect(cell.imageView.accessibilityIdentifier == "illustration")
        #expect(cell.accessibilityElementsHidden)
        #expect(!cell.imageView.isAccessibilityElement)
    }

    @Test("a 300×8000 picture is capped by the reader height")
    func tallPicture() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let path = files.picture("tall.png", width: 300, height: 8000)
        let content = await Self.content(makeBook([("One", prose(1), [ChapterImage(anchorParagraph: 0, path: path)])]))
        let h = ReaderListHarness(content: content)
        defer { h.close() }
        let cap = CGFloat(illustrationMaxHeight(readingHeight: Double(h.controller.view.safeAreaLayoutGuide.layoutFrame.height)))
        let cell = h.cell(1) as! IllustrationCell
        #expect(cell.imageView.frame.height == cap)
        #expect(abs(cell.imageView.frame.width - 300 * cap / 8000) < 0.001)
        #expect(cell.imageView.frame.midX == h.list.bounds.width / 2)

        // A shorter reader lowers the cap.
        h.window.frame.size.height = 700
        h.layout()
        let lower = CGFloat(illustrationMaxHeight(readingHeight: Double(h.controller.view.safeAreaLayoutGuide.layoutFrame.height)))
        #expect(lower < cap)
        #expect((h.cell(1) as! IllustrationCell).imageView.frame.height == lower)
    }

    @Test("a picture's height is final at its first layout; the bitmap arrives later, no larger than its box × scale")
    func pictureBitmap() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let path = files.picture("huge.png", width: 8000, height: 8000)
        let content = await Self.content(makeBook([("One", prose(1), [ChapterImage(anchorParagraph: 1, path: path)])]))
        let h = ReaderListHarness(content: content)
        defer { h.close() }
        let row = content.index.rows.firstIndex(of: .image(chapter: 0, image: 0))!
        let cell = h.cell(row) as! IllustrationCell
        let first = h.controller.frame(of: row)!
        let box = cell.imageView.frame.size
        #expect(box == CGSize(width: 329, height: 329))
        #expect(await h.wait { cell.imageView.image != nil })
        #expect(h.controller.frame(of: row) == first)
        let scale = cell.traitCollection.displayScale
        let bitmap = try #require(cell.imageView.image?.cgImage)
        #expect(CGFloat(bitmap.width) <= (box.width * scale).rounded(.up))
        #expect(CGFloat(bitmap.height) <= (box.height * scale).rounded(.up))
    }

    @Test("a cell reused for another picture drops the bitmap that arrives late for the first")
    func lateBitmapDropped() async {
        let loader = GatedLoader()
        let cell = IllustrationCell(frame: CGRect(x: 0, y: 0, width: 393, height: 300))
        let pixels = PixelSize(width: 100, height: 50)
        cell.configure(path: "/a.png", pixels: pixels, margin: 32, maxHeight: 800, load: loader.load)
        cell.layoutIfNeeded()
        #expect(await loader.waitForRequests(1))
        cell.prepareForReuse()
        cell.configure(path: "/b.png", pixels: pixels, margin: 32, maxHeight: 800, load: loader.load)
        cell.setNeedsLayout()
        cell.layoutIfNeeded()
        #expect(await loader.waitForRequests(2))
        // Two distinct images (`UIImage()` is one shared empty image).
        let a = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        let b = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 1)).image { _ in }
        #expect(a !== b)
        loader.finish("/b.png", b)
        await loader.settle()
        loader.finish("/a.png", a)
        await loader.settle()
        #expect(cell.imageView.image === b)
    }

    // MARK: End padding and taps

    @Test("the end padding is 48 pt")
    func endPadding() async {
        let content = await Self.content(Self.threeChapters)
        let h = ReaderListHarness(content: content)
        defer { h.close() }
        let last = content.index.rows.count - 1
        _ = h.cell(last)
        #expect(h.controller.frame(of: last)!.height == 48)
    }

    @Test("one tap on a paragraph, on a masthead, on a margin and on the end padding each call onTap once")
    func taps() async {
        let content = await Self.content(Self.threeChapters)
        let h = ReaderListHarness(content: content)
        defer { h.close() }
        let paragraph = h.windowFrame(of: 1)!
        let masthead = h.windowFrame(of: 0)!
        let points = [
            ("paragraph", CGPoint(x: paragraph.midX, y: paragraph.minY + 10)),
            ("masthead", CGPoint(x: masthead.midX, y: masthead.maxY - 12)),
            ("margin", CGPoint(x: 10, y: paragraph.midY)),
        ]
        for (name, point) in points {
            tap(h, at: point, name)
        }
        let end = h.windowFrame(of: content.index.rows.count - 1)!
        tap(h, at: CGPoint(x: end.midX, y: end.midY), "end padding")
    }

    /// Exactly one tap recognizer between the touched view and the reader — the list's — sees a touch
    /// at `point`, no control takes it, and the recognizer's action calls onTap once.
    private func tap(_ h: ReaderListHarness, at point: CGPoint, _ name: String) {
        let before = h.taps
        guard let hit = h.window.hitTest(point, with: nil) else {
            Issue.record("nothing at the \(name)")
            return
        }
        #expect(hit.isDescendant(of: h.list), "\(name): the touch lands on \(type(of: hit))")
        var recognizers: [UIGestureRecognizer] = []
        var view: UIView? = hit
        while let v = view, v !== h.controller.view.superview {
            #expect(!(v is UIControl), "\(name): a control takes the touch")
            recognizers += (v.gestureRecognizers ?? []).filter { $0 is UITapGestureRecognizer && $0.isEnabled }
            view = v.superview
        }
        #expect(recognizers.count == 1, "\(name): \(recognizers.map { "\(type(of: $0)) on \(type(of: $0.view!))" })")
        guard let recognizer = recognizers.first else { return }
        #expect(recognizer === h.controller.tapRecognizer, "\(name)")
        h.controller.tapped(h.controller.tapRecognizer)
        #expect(h.taps == before + 1, "\(name)")
    }

    // MARK: Hard scripts and long paragraphs

    @Test("every paragraph of ja-novel, zh-novel, ru-book and a 50,000-character paragraph lays out in under 0.5 s per row")
    func layoutBudget() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        var books: [(String, Book)] = []
        let languages = ["ja-novel.epub": "ja", "zh-novel.epub": "zh", "ru-book.epub": "ru", "long": "en"]
        for name in ["ja-novel.epub", "zh-novel.epub", "ru-book.epub"] {
            books.append((name, try await files.parse(name)))
        }
        let long = String(repeating: "Mississippi steamboats outmanoeuvred extraordinarily ", count: 1_000).prefix(50_000)
        books.append(("long", makeBook([("Long", [String(long)], [])])))
        let a = Self.appearance { $0.justify = true; $0.hyphenate = true }
        var slowest: (String, Double) = ("", 0)
        for (name, book) in books {
            let language = languages[name]
            let input = ParagraphStyleInput(appearance: a, palette: a.theme, language: language)
            for (c, chapter) in book.chapters.enumerated() {
                for (p, text) in chapter.paragraphs.enumerated() {
                    let view = TextBlockView()
                    let start = Date()
                    view.set(ParagraphLayout.attributed(text, input))
                    _ = view.height(forWidth: 329)
                    let seconds = Date().timeIntervalSince(start)
                    if seconds > slowest.1 { slowest = ("\(name) \(c):\(p)", seconds) }
                    #expect(seconds < 0.5, "\(name) \(c):\(p) took \(seconds) s")
                }
            }
        }
        print("ReaderListLayoutTests.layoutBudget slowest row: \(slowest.0) \(slowest.1) s")
    }

    private static let longText = String(
        String(repeating: "Mississippi steamboats outmanoeuvred extraordinarily ", count: 1_000).prefix(50_000))

    @Test("a 50,000-character paragraph is drawn in bands: the visible ones exist after any move of the list, no drawn layer is taller than two lists, the first display of its visible bands takes under 0.1 s")
    func longParagraphDrawn() async {
        let content = await Self.content(makeBook([("Long", [Self.longText], [])]))
        let h = ReaderListHarness(content: content)
        defer { h.close() }
        let list = h.list
        let frame = h.controller.frame(of: 1)!
        #expect(frame.height > 10 * list.bounds.height)
        var slowestDisplay = 0.0
        for y in [frame.minY, frame.minY + frame.height / 2, frame.maxY - list.bounds.height] {
            // The offset set by code and one layout pass of the list, no run-loop turn: the bands that
            // meet the visible bounds exist before anything is displayed.
            list.contentOffset.y = y
            list.layoutIfNeeded()
            let text = (list.cellForItem(at: IndexPath(item: 1, section: 0)) as! ParagraphCell).textBlock
            #expect(text.isBanded)
            let visible = list.convert(list.bounds, to: text).intersection(text.bounds)
            let bands = text.slices.values.map(\.frame).sorted { $0.minY < $1.minY }
            #expect(Self.covers(bands, from: visible.minY, to: visible.maxY), "bands \(bands) for \(visible)")
            #expect(bands.count <= Int((list.bounds.height / TextBlockView.bandHeight).rounded(.up)) + 3)

            let start = Date()
            for slice in text.slices.values { slice.layer.displayIfNeeded() }
            slowestDisplay = max(slowestDisplay, Date().timeIntervalSince(start))

            h.layout()
            Self.displayAll(list.layer)
            #expect(text.layer.contents == nil)
            let tallest = Self.tallestDrawnLayer(list.layer)
            #expect(tallest > 0 && tallest <= 2 * list.bounds.height, "a drawn layer \(tallest) pt tall")
            #expect(InkProbe.hasInk(h.window, in: list.convert(CGRect(x: 0, y: y, width: list.bounds.width, height: 200), to: h.window)),
                    "no ink at \(y)")
        }
        #expect(slowestDisplay < 0.1)
        print("ReaderListLayoutTests.longParagraphDrawn slowest first display of the visible bands: \(slowestDisplay) s")
    }

    /// Whether `frames`, sorted, cover `minY…maxY` without a gap.
    private static func covers(_ frames: [CGRect], from minY: CGFloat, to maxY: CGFloat) -> Bool {
        var reached = minY
        for f in frames where f.minY <= reached { reached = max(reached, f.maxY) }
        return reached >= maxY
    }

    private static func displayAll(_ layer: CALayer) {
        layer.displayIfNeeded()
        layer.sublayers?.forEach(displayAll)
    }

    /// The tallest layer under `layer` that holds drawn content (a backing store).
    private static func tallestDrawnLayer(_ layer: CALayer) -> CGFloat {
        let own = layer.contents != nil ? layer.bounds.height : 0
        return (layer.sublayers ?? []).map(tallestDrawnLayer).reduce(own, max)
    }

    @Test("where two bands meet, the drawing is exactly the unbanded one: no line cut, none drawn twice")
    func bandSeam() async throws {
        let content = await Self.content(makeBook([("Long", [Self.longText], [])]))
        let h = ReaderListHarness(content: content)
        defer { h.close() }
        let list = h.list
        let cell = h.cell(1) as! ParagraphCell
        let text = cell.textBlock
        let o = TextBlockView.inkOutset
        let strip: CGFloat = 40  // points above and below the seam
        func unbanded(_ seam: CGFloat) -> [UInt8] {
            InkProbe.render(size: CGSize(width: text.bounds.width, height: 2 * strip)) { _ in
                text.drawText(
                    in: CGRect(x: 0, y: 0, width: text.bounds.width, height: 2 * strip),
                    at: CGPoint(x: o, y: o - (seam - strip)))
            }
        }
        // A seam that cuts through a line of glyphs: ink on both pixel rows next to it.
        let width = Int(text.bounds.width * InkProbe.scale)
        let seamRow = Int(strip * InkProbe.scale)
        let seam = try #require((1..<40).map { CGFloat($0) * TextBlockView.bandHeight }.first { seam in
            let pixels = unbanded(seam)
            return InkProbe.rowHasInk(pixels, row: seamRow - 1, width: width) && InkProbe.rowHasInk(pixels, row: seamRow, width: width)
        })

        list.contentOffset.y = frame(of: text, in: list).minY + seam - list.bounds.height / 2
        list.layoutIfNeeded()
        let index = Int(seam / TextBlockView.bandHeight)
        #expect(text.slices[index - 1] != nil && text.slices[index] != nil)
        let banded = InkProbe.render(size: CGSize(width: text.bounds.width, height: 2 * strip)) { context in
            InkProbe.drawSlices(of: text, in: context, offset: CGPoint(x: 0, y: -(seam - strip)))
        }
        #expect(banded == unbanded(seam))
    }

    private func frame(of view: UIView, in list: UIScrollView) -> CGRect {
        view.convert(view.bounds, to: list)
    }

    @Test("no ink is cut at the top or bottom of a paragraph: tall accents and deep descenders at ×1.2, Arabic in a Latin face")
    func inkNotCut() {
        var cases: [(String, ReadingFont, Float)] = []
        for font in [ReadingFont.MERRIWEATHER, .LITERATA, .FIRA_CODE] {
            for size: Float in [16, 30] { cases.append(("ЙЁÉÅ gjpqy", font, size)) }
        }
        cases.append(("مرحبا بالعالم، كيف حالك اليوم؟", .LORA, 30))
        var overhangs: [String] = []
        for (text, font, size) in cases {
            var a = ReadingAppearance.defaults
            a.font = font; a.textSize = size; a.lineHeight = 1.2
            let view = TextBlockView()
            view.set(ParagraphLayout.attributed(text, ParagraphStyleInput(appearance: a, palette: .PAPER, language: nil)))
            let width: CGFloat = 329
            let textHeight = view.height(forWidth: width)
            view.frame = TextBlockView.frame(forText: CGRect(x: 0, y: 0, width: width, height: textHeight))
            view.layoutIfNeeded()
            // What the view draws into its own bounds (its backing store) …
            let drawn = InkProbe.inkBounds(size: view.bounds.size) { context in
                InkProbe.drawSlices(of: view, in: context, offset: .zero)
            }
            // … against the same layout drawn into a canvas far larger than the text.
            let pad: CGFloat = 40
            let canvas = CGSize(width: width + 2 * pad, height: textHeight + 2 * pad)
            let full = InkProbe.inkBounds(size: canvas) { _ in
                view.drawText(in: CGRect(origin: .zero, size: canvas), at: CGPoint(x: pad, y: pad))
            }
            let label = "\(font) \(size)"
            guard let drawn, let full else {
                Issue.record("no ink: \(label)")
                continue
            }
            let o = TextBlockView.inkOutset
            // Both relative to the text box's top-left corner.
            let drawnInText = drawn.offsetBy(dx: -o, dy: -o)
            let fullInText = full.offsetBy(dx: -pad, dy: -pad)
            #expect(drawnInText == fullInText, "\(label): drawn \(drawnInText), whole \(fullInText)")
            if fullInText.minY < 0 || fullInText.maxY > textHeight { overhangs.append(label) }
        }
        // The cases are hard enough: some ink does reach outside the laid-out text.
        #expect(!overhangs.isEmpty)
        print("ReaderListLayoutTests.inkNotCut ink outside the text box: \(overhangs)")
    }
}

/// A picture loader whose answers the test releases one at a time.
@MainActor
final class GatedLoader {
    private var pending: [String: CheckedContinuation<UIImage?, Never>] = [:]
    private var requests = 0

    var load: IllustrationCell.Loader {
        { [unowned self] path, _, _ in
            requests += 1
            return await withCheckedContinuation { pending[path] = $0 }
        }
    }

    /// Whether `n` pictures were asked for within a bounded number of turns of the main actor.
    func waitForRequests(_ n: Int) async -> Bool {
        for _ in 0..<1_000 where requests < n { await Task.yield() }
        return requests >= n
    }

    func finish(_ path: String, _ image: UIImage) {
        pending.removeValue(forKey: path)?.resume(returning: image)
    }

    /// Lets the tasks resumed by `finish` run to their end.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }
}

/// Where ink is in a drawing or on screen (alpha or colour different from the background).
@MainActor
enum InkProbe {
    static let scale: CGFloat = 2

    /// The RGBA pixels of what `draw` draws into a clear canvas of `size` points at `scale`.
    static func render(size: CGSize, draw: (CGContext) -> Void) -> [UInt8] {
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: scale, y: -scale)
        UIGraphicsPushContext(context)
        draw(context)
        UIGraphicsPopContext()
        return Array(UnsafeBufferPointer(start: context.data!.bindMemory(to: UInt8.self, capacity: w * h * 4), count: w * h * 4))
    }

    /// Draws each slice of `view` as its own backing store would hold it: at its place (moved by
    /// `offset`), clipped to its bounds.
    static func drawSlices(of view: TextBlockView, in context: CGContext, offset: CGPoint) {
        for slice in view.slices.values {
            context.saveGState()
            context.translateBy(x: slice.frame.minX + offset.x, y: slice.frame.minY + offset.y)
            context.clip(to: slice.bounds)
            slice.draw(slice.bounds)
            context.restoreGState()
        }
    }

    static func rowHasInk(_ pixels: [UInt8], row: Int, width: Int) -> Bool {
        (0..<width).contains { pixels[(row * width + $0) * 4 + 3] > 0 }
    }

    /// The bounding box, in points, of every pixel with ink in what `draw` draws into a clear
    /// canvas of `size` (nil: none).
    static func inkBounds(size: CGSize, draw: (CGContext) -> Void) -> CGRect? {
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        let pixels = render(size: size, draw: draw)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where pixels[(y * w + x) * 4 + 3] > 0 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(
            x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
            width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
    }

    /// Whether `rect` of the window, rendered as on screen, holds a pixel of another colour than its first.
    static func hasInk(_ window: UIWindow, in rect: CGRect) -> Bool {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: CGPoint(x: -rect.minX, y: -rect.minY), size: window.bounds.size), afterScreenUpdates: true)
        }
        guard let cg = image.cgImage, let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
        let bpp = cg.bitsPerPixel / 8
        let first = Array(UnsafeBufferPointer(start: bytes, count: bpp))
        for y in 0..<cg.height {
            for x in 0..<cg.width {
                let o = y * cg.bytesPerRow + x * bpp
                for i in 0..<bpp where bytes[o + i] != first[i] { return true }
            }
        }
        return false
    }
}


// MARK: - Rows that change height by themselves

/// A row whose height changes while the reader reads (a translation arriving, Task 4) keeps the
/// text on top where it is: the paragraph across the top edge keeps its top, rows above and below
/// move nothing on screen (plan 2B "Differs from Android" 7). Rows are `StoredHeightCell`s whose
/// heights change through `ReaderListController.rowsChanged` (`ReaderListHarness.setHeight`).
extension ReaderListLayoutTests {
    nonisolated static let windows = ["phone", "tablet"]

    /// 10 chapters of 60 paragraphs, each row `60 + (row × 37) mod 120` pt tall, opened at 5:20 and
    /// read on by 40 drags of 30 pt (the rows above the place measured); the place reported.
    private static func reading(_ window: String, clock: ManualClock) async -> ReaderListHarness {
        let book = makeBook((0..<10).map { c in (title: "C\(c)", paragraphs: prose(60, chapter: c), images: [ChapterImage]()) })
        let h = ReaderListHarness(
            content: await content(book, showIllustrations: false),
            size: window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone, clock: clock,
            rowHeight: { 60 + CGFloat(($0 * 37) % 120) })
        h.jump(ReadingPosition(chapter: 5, paragraph: 20, offset: 20))
        for _ in 0..<40 { h.drag(by: 30) }  // the first drag ends the hold
        clock.advance(1)
        return h
    }

    /// Makes the row on top `into + visible` tall with `into` of it scrolled past (at rest), and
    /// returns it, the place reported.
    @discardableResult
    private static func top(_ h: ReaderListHarness, _ clock: ManualClock, into: CGFloat, visible: CGFloat) -> Int {
        let row = topRow(h)
        h.setHeight(ofRow: row, to: into + visible)
        h.layout()
        h.drag(by: h.controller.frame(of: row)!.minY + into - h.list.contentOffset.y)
        clock.advance(1)
        return row
    }

    /// The row across the top edge (its top above it or on it, its bottom below).
    private static func topRow(_ h: ReaderListHarness) -> Int {
        let top = h.list.contentOffset.y
        return h.controller.visibleRows.first { h.controller.frame(of: $0)!.maxY > top }!
    }

    /// Scrolled-past part / visible part of the row on top, as measured (UIKit keeps the row's top
    /// itself only when visible ≥ scrolled past).
    nonisolated static let straddles: [(CGFloat, CGFloat)] = [
        (20, 3), (20, 15), (60, 15), (60, 59), (300, 100), (300, 299),
        (60, 60), (60, 80), (300, 301), (300, 400), (20, 20), (20, 200),
    ]

    @Test("the paragraph across the top edge grows by 55 and 86 pt and shrinks by 40 pt at rest: its top stays within 0.5 pt, the reported position does not change, no hold starts, at most one offset write per change and none when UIKit kept the top",
          arguments: windows, straddles)
    func straddlingRowKeepsItsTop(window: String, straddle: (CGFloat, CGFloat)) async {
        let (into, visible) = straddle
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: into, visible: visible)
        let top = h.screenTop(of: row)!
        let place = h.controller.currentPosition()
        let reports = h.positions.count
        #expect(top == -into)
        #expect(h.positions.last == place)
        for delta in [55.0, 86.0, -40.0] {
            let label = "\(window) \(into)/\(visible) \(delta)"
            let shown = h.controller.frame(of: row)!.maxY - h.list.contentOffset.y
            let writes = h.controller.place.offsetWrites
            let configured = h.configurations[row, default: 0]
            h.setHeight(ofRow: row, to: h.storedHeight(ofRow: row) + delta)
            #expect(h.configurations[row, default: 0] == configured + 1, "\(label): configured once")
            #expect(h.controller.frame(of: row)!.height == h.storedHeight(ofRow: row), "\(label): measured")
            #expect(abs(h.screenTop(of: row)! - top) <= 0.5, "\(label): \(top) → \(h.screenTop(of: row)!)")
            let written = h.controller.place.offsetWrites - writes
            #expect(written <= 1, "\(label): \(written) writes")
            if shown >= into { #expect(written == 0, "\(label): UIKit kept the top, yet \(written) writes") }
            h.layout()
            #expect(abs(h.screenTop(of: row)! - top) <= 0.5, "\(label) after layout: \(h.screenTop(of: row)!)")
            #expect(!h.controller.isHolding, "\(label)")
            clock.advance(1)
            #expect(h.controller.currentPosition() == place, "\(label)")
            #expect(h.positions.count == reports, "\(label): reported \(h.positions[reports...])")
        }
    }

    @Test("three rows around the top edge changed in one call (above, on top with 15 pt shown, below): the top stays within 0.5 pt",
          arguments: windows)
    func threeRowsAtOnce(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let top = h.screenTop(of: row)!
        let place = h.controller.currentPosition()
        h.setHeights([
            row - 1: h.storedHeight(ofRow: row - 1) + 30,
            row: h.storedHeight(ofRow: row) + 86,
            row + 1: h.storedHeight(ofRow: row + 1) - 20,
        ])
        h.layout()
        #expect(h.controller.frame(of: row)!.height == h.storedHeight(ofRow: row))
        #expect(h.controller.frame(of: row + 1)!.height == h.storedHeight(ofRow: row + 1))
        #expect(abs(h.screenTop(of: row)! - top) <= 0.5, "\(window): \(top) → \(h.screenTop(of: row)!)")
        clock.advance(1)
        #expect(h.controller.currentPosition() == place)
    }

    @Test("thirty seeded height changes (5–300 pt) of the rows around the top edge: the row on top stays scrolled into by min(what was scrolled into it, its height − 1), within 1 pt in all",
          arguments: windows)
    func randomChanges(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 100)
        var into: CGFloat = 60
        var seed: UInt32 = 2_024
        func next(_ n: UInt32) -> Int {
            seed = seed &* 1_103_515_245 &+ 12_345
            return Int((seed >> 16) % n)
        }
        var lessThanHalf = 0, shrankPast = 0
        for i in 0..<30 {
            let changed = row - 3 + next(7)
            let height = CGFloat(5 + next(296))
            if changed == row {
                if h.storedHeight(ofRow: row) < 2 * into { lessThanHalf += 1 }
                if height - 1 < into { shrankPast += 1 }
                into = min(into, height - 1)  // ruling R2
            }
            h.setHeight(ofRow: changed, to: height)
            h.layout()
            #expect(abs(h.screenTop(of: row)! + into) <= 1,
                    "\(window) change \(i): row \(changed) → \(height): top \(h.screenTop(of: row)!), expected \(-into)")
        }
        #expect(lessThanHalf > 0, "the row on top changed while less than half on screen")
        #expect(shrankPast > 0, "the row on top shrank past what was scrolled into it")
        #expect(Self.topRow(h) == row)
    }

    nonisolated static let motions = ["tracking", "decelerating"]

    @Test("while a finger is on the list or it decelerates, rowsChanged re-configures nothing and writes no offset; at the scroll's end the rows still on screen are re-configured once and the top is kept; a row made during the scroll has its new height at once; a row scrolled away is not re-configured",
          arguments: windows, motions)
    func changesWaitForTheScrollsEnd(window: String, motion: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let below = row + 2
        let configured = h.configurations
        let writes = h.controller.place.offsetWrites
        let heights = [row, below].map { h.controller.frame(of: $0)!.height }
        func scrolling(_ on: Bool) {
            if motion == "tracking" {
                h.controller.place.trackingOverride = on ? true : nil
            } else {
                h.controller.place.deceleratingOverride = on ? true : nil
            }
        }
        func scrollEnded() {
            if motion == "tracking" {
                h.controller.scrollViewDidEndDragging(h.list, willDecelerate: false)
            } else {
                h.controller.scrollViewDidEndDecelerating(h.list)
            }
            h.layout()
        }

        // Queued: nothing configured, nothing written, nothing measured anew.
        scrolling(true)
        h.setHeight(ofRow: row, to: h.storedHeight(ofRow: row) + 86)
        h.setHeight(ofRow: below, to: h.storedHeight(ofRow: below) + 40)
        var expected = h.screenTop(of: row)!
        for _ in 0..<3 {
            h.list.contentOffset.y += 4  // the scroll goes on, outside any layout pass
            expected -= 4
            h.layout()
        }
        #expect(h.configurations[row] == configured[row] && h.configurations[below] == configured[below], "\(window) \(motion)")
        #expect(h.controller.place.offsetWrites == writes, "\(window) \(motion)")
        #expect([row, below].map { h.controller.frame(of: $0)!.height } == heights, "\(window) \(motion)")
        #expect(abs(h.screenTop(of: row)! - expected) <= 0.5)

        // The scroll ends: both re-configured once, measured, the top kept.
        scrolling(false)
        scrollEnded()
        #expect(h.configurations[row] == configured[row].map { $0 + 1 }, "\(window) \(motion): \(String(describing: h.configurations[row]))")
        #expect(h.configurations[below] == configured[below].map { $0 + 1 }, "\(window) \(motion)")
        #expect(h.controller.frame(of: row)!.height == h.storedHeight(ofRow: row))
        #expect(h.controller.frame(of: below)!.height == h.storedHeight(ofRow: below))
        #expect(abs(h.screenTop(of: row)! - expected) <= 0.5, "\(window) \(motion): \(expected) → \(h.screenTop(of: row)!)")
        clock.advance(1)
        #expect(h.controller.currentPosition() == topOnScreen(h))

        // During another scroll: the row on top changes and then scrolls away; a row far below
        // changes and then scrolls in.
        let far = h.controller.visibleRows.max()! + 6
        #expect(h.list.cellForItem(at: IndexPath(item: far, section: 0)) == nil)
        let leaving = Self.topRow(h)
        scrolling(true)
        h.setHeight(ofRow: leaving, to: h.storedHeight(ofRow: leaving) + 50)
        h.setHeight(ofRow: far, to: h.storedHeight(ofRow: far) + 70)
        let leavingConfigured = h.configurations[leaving]
        // Far enough that the list keeps no cell for it (UIKit sometimes keeps a cell a while after
        // it leaves the screen; such a cell is re-configured at the flush, so it never shows old content).
        for step in 0..<40 where step < 12 || h.list.cellForItem(at: IndexPath(item: leaving, section: 0)) != nil {
            h.list.contentOffset.y += 100
            h.layout()
        }
        // UIKit may still keep a cell for it (it does not promise to let it go): then that cell is
        // configured once more at the flush, with the new height, so it never shows old content.
        let kept = h.list.cellForItem(at: IndexPath(item: leaving, section: 0)) != nil
        print("ReaderListLayoutTests.changesWaitForTheScrollsEnd \(window) \(motion): cell kept = \(kept)")
        #expect(h.controller.frame(of: far)!.height == h.storedHeight(ofRow: far), "\(window) \(motion): made with its new height")
        scrolling(false)
        scrollEnded()
        if kept {
            #expect(h.configurations[leaving] == leavingConfigured.map { $0 + 1 }, "\(window) \(motion): kept cell re-configured once")
            #expect(h.controller.frame(of: leaving)!.height == h.storedHeight(ofRow: leaving), "\(window) \(motion): kept cell's new height")
        } else {
            #expect(h.configurations[leaving] == leavingConfigured, "\(window) \(motion): not re-configured off screen")
        }
    }

    @Test("a row below the top edge grows: nothing on screen above it moves, no offset is written, the reported position does not change",
          arguments: windows)
    func rowBelowGrows(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 20, visible: 100)
        let below = row + 2
        let tops = [row, row + 1, below].map { h.screenTop(of: $0)! }
        let offset = h.list.contentOffset.y
        let writes = h.controller.place.offsetWrites
        let place = h.controller.currentPosition()
        let reports = h.positions.count
        h.setHeight(ofRow: below, to: h.storedHeight(ofRow: below) + 90)
        h.layout()
        #expect(h.controller.frame(of: below)!.height == h.storedHeight(ofRow: below))
        #expect(h.list.contentOffset.y == offset)
        #expect(h.controller.place.offsetWrites == writes)
        #expect([row, row + 1, below].map { h.screenTop(of: $0)! } == tops)
        clock.advance(1)
        #expect(h.controller.currentPosition() == place)
        #expect(h.positions.count == reports)
    }

    @Test("at the very end of the book the row on top shrinks: the offset stays within the content, no blank space below the end",
          arguments: windows)
    func shrinkAtTheEnd(window: String) async {
        let clock = ManualClock()
        let book = makeBook([(title: "C", paragraphs: prose(20), images: [ChapterImage]())])
        let h = ReaderListHarness(
            content: await Self.content(book, showIllustrations: false),
            size: window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone, clock: clock,
            rowHeight: { _ in 120 })
        defer { h.close() }
        h.controller.startAtTop()
        for _ in 0..<5 where h.list.contentOffset.y != h.maxOffset {
            h.drag(by: h.maxOffset - h.list.contentOffset.y)  // rows measured on the way shrink the end
        }
        #expect(h.list.contentOffset.y == h.maxOffset)
        let row = Self.topRow(h)
        h.setHeight(ofRow: row, to: 60)
        h.layout()
        #expect(h.controller.frame(of: row)!.height == 60)
        #expect(h.list.contentOffset.y <= h.maxOffset + 0.25, "\(window): offset \(h.list.contentOffset.y), end \(h.maxOffset)")
        let last = h.controller.frame(of: h.controller.content.index.rows.count - 1)!
        #expect(abs(last.maxY - (h.list.contentOffset.y + h.list.bounds.height)) <= 0.5, "\(window): blank below the end")
        // The place the clamp moved to is what is read and reported.
        clock.advance(1)
        #expect(h.controller.currentPosition() == topOnScreen(h))
        #expect(h.positions.last == topOnScreen(h), "\(window): reported \(h.positions)")
    }

    @Test("three rows above the top edge change height at once: the text on top does not move, nor when they come back in from above",
          arguments: windows)
    func rowsAboveChange(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 20, visible: 100)
        let top = h.screenTop(of: row)!
        let place = h.controller.currentPosition()
        h.setHeights([
            row - 1: h.storedHeight(ofRow: row - 1) + 30,
            row - 2: h.storedHeight(ofRow: row - 2) + 50,
            row - 3: h.storedHeight(ofRow: row - 3) - 20,
        ])
        h.layout()
        #expect(abs(h.screenTop(of: row)! - top) <= 0.5, "\(window): \(top) → \(h.screenTop(of: row)!)")
        clock.advance(1)
        #expect(h.controller.currentPosition() == place)
        // Back up through them in 20 pt steps: each moves the text by the step.
        for step in 0..<30 {
            let anchor = Self.topRow(h)
            let before = h.screenTop(of: anchor)!
            h.drag(by: -20)
            #expect(abs(h.screenTop(of: anchor)! - before - 20) <= 0.5,
                    "\(window) step \(step): row \(anchor) moved \(h.screenTop(of: anchor)! - before)")
        }
        for above in [row - 1, row - 2, row - 3] {
            #expect(h.controller.frame(of: above)!.height == h.storedHeight(ofRow: above), "row \(above) measured")
        }
    }

    @Test("ruling R2: 60 pt into a 75 pt row on top that becomes 35 pt — its last point at the top edge, the next row right below, the same paragraph reported at offset 34",
          arguments: windows)
    func anchorShrinksPastWhatWasScrolledInto(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let place = h.controller.currentPosition()
        #expect(place.offset == 60)
        h.setHeight(ofRow: row, to: 35)
        h.layout()
        let top = h.list.contentOffset.y
        #expect(h.controller.frame(of: row)!.height == 35)
        #expect(abs(h.controller.frame(of: row)!.maxY - top - 1) <= 0.5, "\(window): bottom \(h.controller.frame(of: row)!.maxY - top)")
        #expect(abs(h.controller.frame(of: row + 1)!.minY - top - 1) <= 0.5)
        clock.advance(1)
        var shrunk = place
        shrunk.offset = 34
        #expect(h.controller.currentPosition() == shrunk)
        #expect(h.positions.last == shrunk, "\(window): reported \(h.positions)")
    }

    @Test("a finger resting on the list (no drag, no scroll callback): the rows that waited are re-configured once the touch ends, the top kept",
          arguments: windows)
    func rowsWaitForTheTouchToEnd(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let top = h.screenTop(of: row)!
        let configured = h.configurations[row, default: 0]
        h.controller.place.trackingOverride = true
        h.setHeight(ofRow: row, to: h.storedHeight(ofRow: row) + 86)
        h.layout()
        #expect(h.configurations[row, default: 0] == configured)
        h.controller.place.trackingOverride = nil  // the finger lifts: no drag ended, no tap
        h.list.touchesEnded([], with: nil)
        h.layout()
        #expect(h.configurations[row, default: 0] == configured + 1, "\(window): re-configured at the touch's end")
        #expect(h.controller.frame(of: row)!.height == h.storedHeight(ofRow: row))
        #expect(abs(h.screenTop(of: row)! - top) <= 0.5)
    }

    @Test("rows that wait with no end callback at all are re-configured by the retry: every 250 ms while waiting, at once when nothing scrolls any more",
          arguments: windows)
    func rowsWaitForTheRetry(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let top = h.screenTop(of: row)!
        let configured = h.configurations[row, default: 0]
        h.controller.place.trackingOverride = true
        h.setHeight(ofRow: row, to: h.storedHeight(ofRow: row) + 86)
        clock.advance(0.3)  // one retry while the finger is still down: still waiting
        h.layout()
        #expect(h.configurations[row, default: 0] == configured)
        h.controller.place.trackingOverride = nil  // the flags clear; no callback, no touch end
        clock.advance(0.15)  // 0.45 s: the retry re-armed at 0.25 s is due at 0.5 s
        h.layout()
        #expect(h.configurations[row, default: 0] == configured, "\(window): not before the next retry")
        clock.advance(0.1)
        h.layout()
        #expect(h.configurations[row, default: 0] == configured + 1, "\(window): re-configured by the retry")
        #expect(abs(h.screenTop(of: row)! - top) <= 0.5)
    }

    @Test("a scroll's end callback flushes the waiting rows even while the list's flags still say it scrolls",
          arguments: windows, motions)
    func scrollEndFlushesWhateverTheFlags(window: String, motion: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let top = h.screenTop(of: row)!
        let configured = h.configurations[row, default: 0]
        if motion == "tracking" { h.controller.place.trackingOverride = true } else { h.controller.place.deceleratingOverride = true }
        h.setHeight(ofRow: row, to: h.storedHeight(ofRow: row) + 86)
        if motion == "tracking" {
            h.controller.scrollViewDidEndDragging(h.list, willDecelerate: false)
        } else {
            h.controller.scrollViewDidEndDecelerating(h.list)
        }
        h.controller.place.trackingOverride = nil
        h.controller.place.deceleratingOverride = nil
        h.layout()
        #expect(h.configurations[row, default: 0] == configured + 1, "\(window) \(motion)")
        #expect(abs(h.screenTop(of: row)! - top) <= 0.5)
    }

    @Test("rowsChanged called inside a layout pass waits for the next turn, then re-configures with the top kept",
          arguments: windows)
    func rowsChangedInsideALayoutPass(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let top = h.screenTop(of: row)!
        let configured = h.configurations[row, default: 0]
        var waitingInPass: Set<Int> = []
        let list = h.controller.collectionView!
        list.insideLayoutPass = { [unowned list] in
            list.insideLayoutPass = nil
            h.setHeight(ofRow: row, to: h.storedHeight(ofRow: row) + 86)
            waitingInPass = h.controller.waitingRows
        }
        list.setNeedsLayout()
        h.layout()
        #expect(waitingInPass == [row], "\(window): waited inside the pass")
        #expect(h.configurations[row, default: 0] == configured + 1)
        #expect(h.controller.frame(of: row)!.height == h.storedHeight(ofRow: row))
        #expect(abs(h.screenTop(of: row)! - top) <= 0.5)
    }

    @Test("a theme change while rows wait re-colours the others and leaves the waiting rows to the scroll's end",
          arguments: windows)
    func recolourLeavesWaitingRows(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let top = h.screenTop(of: row)!
        let configured = h.configurations
        h.controller.place.trackingOverride = true
        h.setHeight(ofRow: row, to: h.storedHeight(ofRow: row) + 86)
        var sepia = ReadingAppearance.defaults
        sepia.theme = .SEPIA
        h.update(appearance: sepia)
        #expect(h.configurations[row] == configured[row], "\(window): the waiting row was not re-configured")
        #expect(h.configurations[row + 1] == configured[row + 1].map { $0 + 1 }, "\(window): another row was re-coloured")
        #expect(abs(h.screenTop(of: row)! - top) <= 0.5)
        h.controller.place.trackingOverride = nil
        h.controller.scrollViewDidEndDragging(h.list, willDecelerate: false)
        h.layout()
        #expect(h.configurations[row] == configured[row].map { $0 + 1 })
        #expect(abs(h.screenTop(of: row)! - top) <= 0.5)
    }

    @Test("rows waiting when the rows themselves change (same book, other rows) are forgotten, also when no jump follows (a list not placed yet)",
          arguments: windows)
    func waitingRowsDroppedWithTheRows(window: String) async {
        let book = makeBook((0..<10).map { c in (title: "C\(c)", paragraphs: prose(60, chapter: c), images: [ChapterImage]()) })
        let h = ReaderListHarness(
            content: await Self.content(book, showIllustrations: false),
            size: window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone, clock: ManualClock(),
            rowHeight: { _ in 120 })
        defer { h.close() }
        let row = 2
        h.controller.place.trackingOverride = true
        h.setHeight(ofRow: row, to: h.storedHeight(ofRow: row) + 86)
        #expect(h.controller.waitingRows == [row])
        var longer = book
        longer.chapters[0] = Chapter(index: 0, title: book.chapters[0].title, paragraphs: book.chapters[0].paragraphs + ["One more."], images: [])
        h.update(content: await Self.content(longer, showIllustrations: false), appearance: h.controller.appearance)
        #expect(h.controller.waitingRows.isEmpty, "\(window): \(h.controller.waitingRows)")
        h.controller.place.trackingOverride = nil
    }

    @Test("rows that changed inside a layout pass while a finger rests on the list are not left waiting: the next-turn flush that cannot run arms the 250 ms retry",
          arguments: windows)
    func aFlushThatCannotRunArmsTheRetry(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let top = h.screenTop(of: row)!
        let configured = h.configurations[row, default: 0]
        h.controller.place.trackingOverride = true
        let list = h.controller.collectionView!
        list.insideLayoutPass = { [unowned list] in
            list.insideLayoutPass = nil
            h.setHeight(ofRow: row, to: h.storedHeight(ofRow: row) + 86)
        }
        list.setNeedsLayout()
        h.layout()  // the next turn's flush finds the finger on the list
        #expect(h.controller.waitingRows == [row], "\(window)")
        h.controller.place.trackingOverride = nil  // it lifts without any callback
        clock.advance(ReaderListController.queueRetrySeconds)
        h.layout()
        #expect(h.configurations[row, default: 0] == configured + 1, "\(window): re-configured by the retry")
        #expect(h.controller.frame(of: row)!.height == h.storedHeight(ofRow: row))
        #expect(abs(h.screenTop(of: row)! - top) <= 0.5)
    }

    @Test("waiting rows forgotten with the rows lose their cached heights: a height a waiting cell cached for its old content is not used after the reload",
          arguments: windows)
    func waitingRowsLoseTheirCachedHeights(window: String) async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let picture = files.picture("late.png", width: 300, height: 200)
        let book = makeBook((0..<10).map { c in
            (title: "C\(c)", paragraphs: prose(60, chapter: c), images: c == 9 ? [ChapterImage(anchorParagraph: 5, path: picture)] : [])
        })
        let content = await Self.content(book, showIllustrations: true)
        let h = ReaderListHarness(
            content: content, size: window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone, clock: ManualClock(),
            rowHeight: { _ in 120 })
        defer { h.close() }
        let row = 2
        h.controller.place.trackingOverride = true
        h.setHeight(ofRow: row, to: 206)
        #expect(h.controller.waitingRows == [row])
        // The waiting cell on screen measures again and caches its old content's height.
        _ = h.controller.heights.height(content.index.rows[row], width: h.list.bounds.width) { 120 }
        h.update(content: content.with(showIllustrations: false), appearance: h.controller.appearance)
        h.controller.place.trackingOverride = nil
        h.layout()
        #expect(h.controller.waitingRows.isEmpty)
        #expect(h.controller.frame(of: row)!.height == 206, "\(window): \(h.controller.frame(of: row)!.height)")
    }

    @Test("one clamp for a row shorter than the part scrolled past, at rest and in a hold: a fractional height gives the same whole-point offset into the row",
          arguments: windows)
    func oneClampAtRestAndInAHold(window: String) async {
        let clock = ManualClock()
        let h = await Self.reading(window, clock: clock)
        defer { h.close() }
        let row = Self.top(h, clock, into: 60, visible: 15)
        let place = h.controller.currentPosition()
        h.setHeight(ofRow: row, to: 35.6)
        h.layout()
        let height = h.controller.frame(of: row)!.height
        #expect(height != height.rounded(), "\(window): a fractional height (\(height))")
        let expected = CGFloat(Int(height) - 1)
        let atRest = h.list.contentOffset.y - h.controller.frame(of: row)!.minY
        #expect(atRest == expected, "\(window): at rest \(atRest)")
        h.jump(ReadingPosition(chapter: place.chapter, paragraph: place.paragraph, offset: 60))
        #expect(h.controller.isHolding)
        let held = h.list.contentOffset.y - h.controller.frame(of: row)!.minY
        #expect(held == expected, "\(window): in the hold \(held)")
    }
}
