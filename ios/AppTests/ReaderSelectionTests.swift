import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// Plan 2D Task 4: the list's long press on a word and the selection it draws. The long press is
/// driven through `longPressed(_:at:)` (no synthetic touches exist); expected characters come from
/// a TextKit stack of the tests' own (`TextSelectionGeometryTests.Oracle`).
@MainActor
struct ReaderSelectionTests {
    /// Chapter 0: 40 paragraphs of prose, a picture anchored at paragraph 3; chapter 1: 10 more.
    /// `replacing` puts other text in chapter 0's paragraphs it names.
    static func book(_ files: ReaderTestFiles, replacing: [Int: String] = [:]) -> Book {
        let picture = files.picture("p.png", width: 300, height: 200)
        var first = prose(40, chapter: 0)
        for (paragraph, text) in replacing { first[paragraph] = text }
        return makeBook([
            ("One", first, [ChapterImage(anchorParagraph: 3, path: picture)]),
            ("Two", prose(10, chapter: 1), []),
        ])
    }

    /// The list, its long presses and haptics counted, opened at the book's start.
    @MainActor
    final class Reading {
        let files: ReaderTestFiles
        let book: Book
        let content: ReaderContent
        let clock = ManualClock()
        let h: ReaderListHarness
        var pressed: [(chapter: Int, paragraph: Int, offset: Int)] = []
        var haptics = 0

        init(
            translated: Bool = true, showIllustrations: Bool = true, size: CGSize = ReaderListHarness.phone,
            notes: [Int: [Int: ParagraphNote]] = [:], replacing: [Int: String] = [:], sourceLanguage: String = "en"
        ) async throws {
            files = try ReaderTestFiles()
            book = ReaderSelectionTests.book(files, replacing: replacing)
            content = await ReaderContent.make(book: book, showIllustrations: showIllustrations, sizes: PictureSizes())
            var snapshot = translated ? TwoColumnRowTests.snapshot(book) : .off
            snapshot.notes = notes
            h = ReaderListHarness(
                content: content, size: size, translation: snapshot, sourceLanguage: sourceLanguage, clock: clock)
            h.controller.onWordPressed = { [unowned self] c, p, o in pressed.append((c, p, o)) }
            h.controller.selectionHaptic = { [unowned self] in haptics += 1 }
            h.jump(ReadingPosition(chapter: 0, paragraph: 0, offset: 0))
            clock.advance(11)  // the hold over
            h.layout()
        }

        var controller: ReaderListController { h.controller }

        func item(_ chapter: Int, _ paragraph: Int) -> Int {
            controller.content.index.itemIndexOf(chapter: chapter, paragraph: paragraph)
        }

        /// The cell of paragraph `paragraph` of `chapter`, scrolled to when it has none.
        func cell(_ chapter: Int, _ paragraph: Int) -> ParagraphCell {
            h.cell(item(chapter, paragraph)) as! ParagraphCell
        }

        /// The cell the list has now for the paragraph, without scrolling.
        func shownCell(_ chapter: Int, _ paragraph: Int) -> ParagraphCell? {
            h.list.cellForItem(at: IndexPath(item: item(chapter, paragraph), section: 0)) as? ParagraphCell
        }

        /// The centre of the original's character `index` in `cell`, in the list's coordinates.
        func point(of index: Int, in cell: ParagraphCell) -> CGPoint {
            let box = TextSelectionGeometryTests.Oracle(cell.textBlock).box(index)
            return cell.convert(TextSelectionGeometryTests.inCell(cell, TextSelectionGeometryTests.centre(box)), to: h.list)
        }

        /// `point` of `view` in the list's coordinates.
        func inList(_ point: CGPoint, of view: UIView) -> CGPoint { view.convert(point, to: h.list) }

        func centre(of view: UIView) -> CGPoint { inList(CGPoint(x: view.bounds.midX, y: view.bounds.midY), of: view) }

        func close() {
            h.close()
            files.close()
        }
    }

    /// Records each value the list's pan's `isEnabled` is set to.
    @MainActor
    final class EnabledRecorder {
        var values: [Bool] = []
        var observation: NSKeyValueObservation?

        init(_ recognizer: UIGestureRecognizer) {
            observation = recognizer.observe(\.isEnabled, options: [.new]) { [unowned self] _, change in
                MainActor.assumeIsolated {
                    if let value = change.newValue { values.append(value) }
                }
            }
        }
    }

    /// An alpha as the layer stores it (a Float) equals `value`.
    static func alpha(_ view: UIView, is value: CGFloat) -> Bool { abs(view.alpha - value) < 1e-6 }

    /// The ids of the handles among a two-column cell's accessibility elements, in order.
    static func handleIDs(_ cell: ParagraphCell) -> [String] {
        (cell.accessibilityElements ?? []).compactMap { ($0 as? SelectionHandleView)?.accessibilityIdentifier }
    }

    // MARK: The long press

    @Test("a long press on a word reports its chapter, paragraph and UTF-16 offset once, with one haptic tap, and stops the list's pan following that touch — in two columns and in one")
    func longPressOnWord() async throws {
        for translated in [true, false] {
            let r = try await Reading(translated: translated)
            defer { r.close() }
            let pan = r.h.list.panGestureRecognizer
            let recorder = EnabledRecorder(pan)
            let text = r.book.chapters[0].paragraphs[1] as NSString
            let cell = r.cell(0, 1)
            let indices = [0, text.range(of: "river").location + 2, text.range(of: "daughter").location, text.length - 2]
            for (n, index) in indices.enumerated() {
                let point = r.point(of: index, in: cell)
                r.controller.longPressed(.began, at: point)
                #expect(r.pressed.count == n + 1, "\(translated) \(index)")
                if let last = r.pressed.last {
                    #expect(last.chapter == 0 && last.paragraph == 1 && last.offset == index, "\(translated): \(last) for \(index)")
                }
                #expect(r.haptics == n + 1)
                #expect(recorder.values == Array(repeating: [false, true], count: n + 1).flatMap { $0 }, "\(recorder.values)")
                #expect(pan.isEnabled)
                // The other states of the same press report nothing more.
                for state in [UIGestureRecognizer.State.changed, .ended, .cancelled] {
                    r.controller.longPressed(state, at: point)
                }
                #expect(r.pressed.count == n + 1 && r.haptics == n + 1)
            }
            // A paragraph of another chapter.
            let other = r.cell(1, 4)
            r.controller.longPressed(.began, at: r.point(of: 5, in: other))
            #expect(r.pressed.last.map { $0.chapter == 1 && $0.paragraph == 4 && $0.offset == 5 } == true)
        }
    }

    @Test("a long press reports nothing — no haptic, the pan untouched, the recognizer does not begin — on the translation column, the note and its button, a masthead, a picture, the end padding, the margin, the paragraph spacing, the divider's strip, and a character of the original that selects no word (a lone dash, \"…\", \"*\")")
    func longPressOffWords() async throws {
        let r = try await Reading(
            notes: [0: [6: .needsModel(.german, .bergamot)]],
            replacing: [2: "Before the bridge — after it … and a star * here, then the end of the line."])
        defer { r.close() }
        let pan = r.h.list.panGestureRecognizer
        let recorder = EnabledRecorder(pan)
        let rows = r.controller.content.index.rows
        /// Each place is tried while its row is on screen (a point of a row without a cell hits nothing).
        func check(_ name: String, _ point: CGPoint, row: Int) {
            let path = r.h.list.indexPathForItem(at: point)
            #expect(path?.item == row && r.h.list.cellForItem(at: path!) != nil, "\(name): the row is on screen under the point")
            #expect(r.controller.word(at: point) == nil, "\(name)")
            r.controller.longPressed(.began, at: point)
            #expect(r.pressed.isEmpty, "\(name): \(r.pressed)")
        }
        let cell = r.cell(0, 1)
        let row1 = r.item(0, 1)
        #expect(r.controller.word(at: r.point(of: 0, in: cell)) != nil, "the row's own text is a word")
        check("translation", r.centre(of: cell.translationBlock), row: row1)
        check("margin", r.inList(CGPoint(x: 4, y: cell.textBlock.frame.midY), of: cell), row: row1)
        check("spacing", r.inList(CGPoint(x: cell.textBlock.frame.midX, y: cell.bounds.maxY - 1), of: cell), row: row1)
        let strip = r.controller.divider.strip
        check("divider strip", CGPoint(x: r.inList(CGPoint(x: strip.bounds.midX, y: 0), of: strip).x, y: r.point(of: 0, in: cell).y), row: row1)
        let noted = r.cell(0, 6)
        #expect(!noted.noteView.isHidden && !noted.noteView.button.isHidden)
        check("note", r.centre(of: noted.noteView.label), row: r.item(0, 6))
        check("note's button", r.centre(of: noted.noteView.button), row: r.item(0, 6))
        let marks = r.cell(0, 2)
        let marked = r.book.chapters[0].paragraphs[2] as NSString
        #expect(r.controller.word(at: r.point(of: marked.range(of: "bridge").location, in: marks)) != nil,
                "a word of the same paragraph is one")
        for mark in ["—", "…", "*"] {
            check("\"\(mark)\"", r.point(of: marked.range(of: mark).location, in: marks), row: r.item(0, 2))
        }
        let picture = try #require(rows.firstIndex(of: .image(chapter: 0, image: 0)))
        for (name, item) in [("masthead", 0), ("picture", picture), ("second masthead", rows.firstIndex(of: .masthead(chapter: 1))!),
                             ("end padding", rows.count - 1)] {
            let view = try #require(r.h.cell(item), "\(name)")
            check(name, r.centre(of: view), row: item)
        }
        #expect(r.haptics == 0)
        #expect(recorder.values.isEmpty, "\(recorder.values)")
    }

    /// A scripted tokenizer for the list: every call's language recorded; a word except on "。".
    final class ListTokenizer: WordTokenizer, @unchecked Sendable {
        private let lock = NSLock()
        private var _languages: [String] = []
        var languages: [String] { lock.withLock { _languages } }

        func word(in text: String, at utf16Offset: Int, language: String) -> Range<Int>? {
            lock.withLock { _languages.append(language) }
            return (text as NSString).character(at: utf16Offset) == 0x3002 ? nil : utf16Offset..<(utf16Offset + 1)
        }
    }

    @Test("in a Chinese book the list asks the tokenizer in Chinese: a press on \"。\" is no word, one on a character is; a note's language wins")
    func chineseWordAt() async throws {
        let chinese = "我今天去北京大学看朋友。"
        let r = try await Reading(
            notes: [0: [2: .translatedFrom(.japanese)]], replacing: [1: chinese, 2: chinese], sourceLanguage: "zh")
        defer { r.close() }
        let tokenizer = ListTokenizer()
        r.controller.wordTokenizer = tokenizer
        let cell = r.cell(0, 1)

        #expect(r.controller.word(at: r.point(of: 11, in: cell)) == nil, "the full stop")
        #expect(r.controller.word(at: r.point(of: 9, in: cell))?.offset == 9)
        #expect(r.controller.word(at: r.point(of: 9, in: r.cell(0, 2))) != nil)
        #expect(tokenizer.languages == ["zh", "zh", "ja"])
    }

    @Test("in an English book the list never asks the tokenizer")
    func latinWordAtSkipsTheTokenizer() async throws {
        let r = try await Reading()
        defer { r.close() }
        let tokenizer = ListTokenizer()
        r.controller.wordTokenizer = tokenizer

        #expect(r.controller.word(at: r.point(of: 0, in: r.cell(0, 1))) != nil, "precondition: a word")
        #expect(tokenizer.languages.isEmpty)
    }

    @Test("with the word highlight off a long press on a word reports nothing and does not begin")
    func disabled() async throws {
        let r = try await Reading()
        defer { r.close() }
        let recorder = EnabledRecorder(r.h.list.panGestureRecognizer)
        let point = r.point(of: 3, in: r.cell(0, 1))
        #expect(r.controller.word(at: point) != nil)
        r.controller.wordHighlightEnabled = false
        #expect(r.controller.word(at: point) == nil)
        r.controller.longPressed(.began, at: point)
        #expect(r.pressed.isEmpty && r.haptics == 0 && recorder.values.isEmpty)
        r.controller.wordHighlightEnabled = true
        r.controller.longPressed(.began, at: point)
        #expect(r.pressed.count == 1)
    }

    @Test("the long press is the list's: on the collection view, UIKit's 0.5 s and movement allowance, the controller its delegate; it begins only over a word; the one tap recognizer and the list's pan do not wait for it, nor it for them; the divider's grip does not wait for it")
    func recognizerRelations() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        let lp = c.longPressRecognizer
        let list = r.h.list
        #expect(lp.view === list)
        // UIKit's own recognizers of a collection view are there too; the list adds one of each kind.
        // The handles' drag (Task 5) is the controller's other one.
        let ours = (list.gestureRecognizers ?? []).filter { $0.delegate === c && $0 !== c.handleRecognizer }
        #expect(ours.count == 1 && ours.first === lp, "\(ours)")
        let taps = (list.gestureRecognizers ?? []).filter { $0 is UITapGestureRecognizer && $0.isEnabled }
        #expect(taps.count == 1 && taps.first === c.tapRecognizer, "\(taps)")
        #expect(lp.minimumPressDuration == UILongPressGestureRecognizer().minimumPressDuration)
        #expect(lp.allowableMovement == UILongPressGestureRecognizer().allowableMovement)
        #expect(lp.isEnabled)
        #expect(lp.delegate === c)
        let delegate: any UIGestureRecognizerDelegate = c
        let tap = c.tapRecognizer, listPan = list.panGestureRecognizer, grip = c.divider.dragRecognizer
        for other in [tap, listPan, grip] as [UIGestureRecognizer] {
            #expect(delegate.gestureRecognizer?(lp, shouldRequireFailureOf: other) != true)
            #expect(delegate.gestureRecognizer?(lp, shouldBeRequiredToFailBy: other) != true)
            #expect(delegate.gestureRecognizer?(lp, shouldRecognizeSimultaneouslyWith: other) != true)
        }
        #expect(c.divider.gestureRecognizer(grip, shouldBeRequiredToFailBy: lp) == false)
        #expect(tap.delegate == nil)
        // Begins only over a word (its location is where the finger is).
        let word = PressAt(r.point(of: 2, in: r.cell(0, 1)), in: list)
        #expect(c.gestureRecognizerShouldBegin(word))
        let margin = PressAt(r.inList(CGPoint(x: 4, y: 40), of: r.cell(0, 1)), in: list)
        #expect(!c.gestureRecognizerShouldBegin(margin))
        // Other recognizers are not held back by the controller.
        #expect(c.gestureRecognizerShouldBegin(UITapGestureRecognizer()))
    }

    /// A long press whose location the test sets.
    final class PressAt: UILongPressGestureRecognizer {
        let at: CGPoint
        weak var list: UIView?
        init(_ point: CGPoint, in list: UIView) {
            at = point
            self.list = list
            super.init(target: nil, action: nil)
        }
        override func location(in view: UIView?) -> CGPoint { list.flatMap { view?.convert(at, from: $0) } ?? at }
    }

    // MARK: The selection

    @Test("setSelection draws on the visible cell in the same turn while a finger is down: highlight and handles, nothing queued, no re-configure, no reload, no offset written; clearing likewise")
    func selectionWhileFingerDown() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        let cell = r.cell(0, 2)
        r.h.layout()
        let writes = c.place.offsetWrites
        let reloads = c.reloads
        c.place.trackingOverride = true
        let range = 4..<9
        c.setSelection(ListSelection(chapter: 0, paragraph: 2, range: range))
        #expect(c.selection == ListSelection(chapter: 0, paragraph: 2, range: range))
        #expect(r.shownCell(0, 2) === cell)
        #expect(cell.textBlock.highlight == range)
        #expect(cell.handles.isShowing)
        #expect(c.waitingRows.isEmpty)
        #expect(c.place.offsetWrites == writes)
        #expect(c.reloads == reloads)
        c.setSelection(nil)
        #expect(c.selection == nil)
        #expect(cell.textBlock.highlight == nil && !cell.handles.isShowing)
        #expect(c.waitingRows.isEmpty)
        #expect(c.place.offsetWrites == writes)
        #expect(c.reloads == reloads)
        c.place.trackingOverride = nil
    }

    @Test("willDisplay draws the selection as it is now on a cell configured without it: cleared behind its back, set to another range, and dimmed for another paragraph")
    func willDisplayApplies() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        let cell = r.cell(0, 2)
        let path = IndexPath(item: r.item(0, 2), section: 0)
        c.setSelection(ListSelection(chapter: 0, paragraph: 2, range: 4..<9))
        #expect(cell.textBlock.highlight == 4..<9)
        // The list's state changes without the cell being told (a cell UIKit prepared earlier).
        c.selected = nil
        c.collectionView(r.h.list, willDisplay: cell, forItemAt: path)
        #expect(cell.textBlock.highlight == nil && !cell.handles.isShowing)
        #expect(Self.alpha(cell.translationColumn, is: 1))
        c.selected = ListSelection(chapter: 0, paragraph: 2, range: 10..<14)
        c.collectionView(r.h.list, willDisplay: cell, forItemAt: path)
        #expect(cell.textBlock.highlight == 10..<14 && cell.handles.isShowing)
        #expect(Self.alpha(cell.translationColumn, is: 0.25))
        c.selected = ListSelection(chapter: 0, paragraph: 3, range: 0..<3)
        c.collectionView(r.h.list, willDisplay: cell, forItemAt: path)
        #expect(cell.textBlock.highlight == nil)
        #expect(Self.alpha(cell.translationColumn, is: 0.2))
    }

    /// The snapshot `r` shows, with paragraph `paragraph` of chapter 0 translated as `text`.
    static func translating(_ r: Reading, paragraph: Int, as text: String) -> TranslationSnapshot {
        var next = r.controller.translation
        next.translations[0]![paragraph] = text
        return next
    }

    @Test("a long press that selected a word holds the row queue like a finger on the list until it ends or is cancelled: rows changed meanwhile wait, no offset is written, the retry does not flush them; they are re-configured when it ends")
    func heldLongPressQueuesRows() async throws {
        for end in [UIGestureRecognizer.State.ended, .cancelled] {
            let r = try await Reading()
            defer { r.close() }
            let c = r.controller
            // Paragraph 2 on top, scrolled 250 pt into: a shorter translation shrinks it below that
            // point, so re-configuring it at rest would write the offset (ruling R2's clamp).
            r.h.jump(ReadingPosition(chapter: 0, paragraph: 2, offset: 250))
            r.clock.advance(11)
            r.h.layout()
            let item = r.item(0, 2)
            let top = try #require(c.frame(of: item))
            try #require(top.height > 250)
            let pressed = try #require(r.shownCell(0, 3))
            let point = r.point(of: 5, in: pressed)
            let writes = c.place.offsetWrites
            c.longPressed(.began, at: point)
            #expect(r.pressed.count == 1)
            c.touchesEnded()  // UIKit cancels the touch when the long press begins
            let short = "S."
            r.h.show(Self.translating(r, paragraph: 2, as: short))
            #expect(c.waitingRows.contains(item), "\(end)")
            r.clock.advance(1)  // the 250 ms retry runs and finds the finger still down
            r.h.layout()
            #expect(c.waitingRows.contains(item), "\(end): the retry flushed under the finger")
            #expect(c.place.offsetWrites == writes, "\(end)")
            #expect(r.shownCell(0, 2)?.translationText != short, "\(end)")
            c.longPressed(.changed, at: point)
            r.h.layout()
            #expect(c.waitingRows.contains(item), "\(end): a move is not an end")
            c.longPressed(end, at: point)
            r.h.layout()
            #expect(c.waitingRows.isEmpty, "\(end)")
            #expect(r.shownCell(0, 2)?.translationText == short, "\(end)")
            #expect(try #require(c.frame(of: item)).height < 250, "\(end): the fixture shrank the row")
            // Released: the next change is configured at once.
            r.h.show(Self.translating(r, paragraph: 2, as: "Again."))
            #expect(c.waitingRows.isEmpty && r.shownCell(0, 2)?.translationText == "Again.", "\(end)")
        }
    }

    @Test("a long press that hit nothing holds nothing: a row changed after it is configured at once")
    func missedLongPressHoldsNothing() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        let cell = r.cell(0, 1)
        c.longPressed(.began, at: r.inList(CGPoint(x: 4, y: cell.textBlock.frame.midY), of: cell))
        #expect(r.pressed.isEmpty)
        r.h.show(Self.translating(r, paragraph: 2, as: "Changed."))
        #expect(c.waitingRows.isEmpty)
        #expect(r.shownCell(0, 2)?.translationText == "Changed.")
        c.longPressed(.ended, at: .zero)
        #expect(c.waitingRows.isEmpty)
    }

    @Test("another book drops the selection: the same paragraph of the new book is plain")
    func anotherBookDropsSelection() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        _ = r.cell(0, 2)
        c.setSelection(ListSelection(chapter: 0, paragraph: 2, range: 4..<9))
        var book = makeBook([("Other", prose(30), [])])
        book.filePath = "another-book"
        let other = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        r.h.update(content: other, appearance: c.appearance)
        #expect(c.selection == nil)
        let cell = try #require(r.h.cell(other.index.itemIndexOf(chapter: 0, paragraph: 2)) as? ParagraphCell)
        #expect(cell.textBlock.highlight == nil && !cell.handles.isShowing)
    }

    @Test("setting and clearing a selection changes no row's height, nor the content offset, nor the place read")
    func selectionKeepsPlace() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        r.h.jump(ReadingPosition(chapter: 0, paragraph: 5, offset: 30))
        r.clock.advance(11)
        r.h.layout()
        func snapshot() -> ([CGRect], CGFloat, ReadingPosition, CGSize) {
            (c.visibleRows.compactMap { c.frame(of: $0) }, r.h.list.contentOffset.y, c.currentPosition(), r.h.list.contentSize)
        }
        let before = snapshot()
        let positions = r.h.positions
        let selected = try #require(c.visibleRows.first { if case .paragraph = c.content.index.rows[$0] { true } else { false } })
        guard case let .paragraph(chapter, paragraph) = c.content.index.rows[selected] else { return }
        for s in [ListSelection(chapter: chapter, paragraph: paragraph, range: 0..<40), nil] {
            c.setSelection(s)
            r.h.layout()
            r.clock.advance(1)
            let after = snapshot()
            #expect(after.0 == before.0, "row frames")
            #expect(after.1 == before.1, "offset")
            #expect(after.2 == before.2, "place")
            #expect(after.3 == before.3, "content size")
            #expect(r.h.positions == positions)
        }
    }

    @Test("while a selection is shown every translation column is at 0.2 and the selected row's at 0.25, back to 1 when cleared; a row with no translation column is left alone")
    func dimming() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        _ = r.cell(0, 1)
        let cells = r.h.list.visibleCells.compactMap { $0 as? ParagraphCell }
        #expect(cells.count >= 3)
        c.setSelection(ListSelection(chapter: 0, paragraph: 2, range: 0..<5))
        let selected = try #require(r.shownCell(0, 2))
        for cell in cells {
            #expect(Self.alpha(cell.translationColumn, is: cell === selected ? 0.25 : 0.2))
        }
        c.setSelection(nil)
        for cell in cells { #expect(cell.translationColumn.alpha == 1) }

        let one = try await Reading(translated: false)
        defer { one.close() }
        one.controller.setSelection(ListSelection(chapter: 0, paragraph: 2, range: 0..<5))
        for case let cell as ParagraphCell in one.h.list.visibleCells {
            #expect(cell.translation == nil && cell.translationColumn.alpha == 1)
        }
    }

    @Test("a row below the screen when the selection was set shows it when scrolled into view")
    func rowBelowPicksUpSelection() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        let rows = c.content.index.rows
        let list = r.h.list
        /// The first paragraph row starting below the screen, and the drag that shows 20 pt of it.
        func belowScreen() throws -> (item: Int, chapter: Int, paragraph: Int, drag: CGFloat) {
            let bottom = list.contentOffset.y + list.bounds.height
            for item in rows.indices {
                guard case let .paragraph(chapter, paragraph) = rows[item], let frame = c.frame(of: item),
                      frame.minY >= bottom else { continue }
                return (item, chapter, paragraph, frame.minY - bottom + 20)
            }
            throw CancellationError()
        }
        let below = try belowScreen()
        c.setSelection(ListSelection(chapter: below.chapter, paragraph: below.paragraph, range: 0..<4))
        r.h.drag(by: below.drag)
        let cell = try #require(list.cellForItem(at: IndexPath(item: below.item, section: 0)) as? ParagraphCell)
        #expect(cell.textBlock.highlight == 0..<4)
        #expect(Self.alpha(cell.translationColumn, is: 0.25))
    }

    @Test("a selected row scrolled away and back is highlighted again; cells shown meanwhile are dimmed and not highlighted")
    func scrollAwayAndBack() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        let range = 10..<16
        _ = r.cell(0, 2)
        c.setSelection(ListSelection(chapter: 0, paragraph: 2, range: range))
        _ = r.cell(1, 8)
        #expect(r.shownCell(0, 2) == nil, "scrolled away")
        let away = r.h.list.visibleCells.compactMap { $0 as? ParagraphCell }
        #expect(!away.isEmpty)
        for cell in away {
            #expect(cell.textBlock.highlight == nil && !cell.handles.isShowing)
            #expect(Self.alpha(cell.translationColumn, is: 0.2))
        }
        let back = r.cell(0, 2)
        #expect(back.textBlock.highlight == range)
        #expect(back.handles.isShowing)
        #expect(Self.handleIDs(back) == ["selection_handle_start", "selection_handle_end"], "VoiceOver finds the handles")
        #expect(Self.alpha(back.translationColumn, is: 0.25))
    }

    @Test("a brand-new two-column cell given the selection before its first layout lists the handles for VoiceOver once laid out")
    func freshCellListsHandles() async throws {
        let r = try await Reading(size: CGSize(width: 393, height: 120))
        defer { r.close() }
        let c = r.controller
        #expect(r.shownCell(0, 14) == nil)
        c.setSelection(ListSelection(chapter: 0, paragraph: 14, range: 3..<8))
        // A list many times taller needs many more cells than the few the short one made.
        r.h.resize(to: CGSize(width: 393, height: 3200))
        let cell = r.cell(0, 14)
        #expect(cell.handles.isShowing)
        #expect(Self.handleIDs(cell) == ["selection_handle_start", "selection_handle_end"], "VoiceOver finds the handles")
    }

    @Test("a resize, an appearance change and a theme change keep the selection on its paragraph, in the new palette")
    func survivesReloads() async throws {
        let r = try await Reading()
        defer { r.close() }
        let c = r.controller
        let range = 6..<12
        _ = r.cell(0, 2)
        c.setSelection(ListSelection(chapter: 0, paragraph: 2, range: range))
        let reloads = c.reloads
        r.h.resize(to: CGSize(width: 600, height: 700))
        #expect(c.reloads > reloads)
        #expect(r.cell(0, 2).textBlock.highlight == range)
        var a = c.appearance
        a.textSize += 4
        r.h.update(appearance: a)
        #expect(c.reloads > reloads + 1)
        let cell = r.cell(0, 2)
        #expect(cell.textBlock.highlight == range)
        #expect(Self.alpha(cell.translationColumn, is: 0.25))
        a.theme = .NIGHT
        r.h.update(appearance: a)
        let night = r.cell(0, 2)
        #expect(night.textBlock.highlight == range)
        let colour = night.textBlock.attributedText.attribute(.foregroundColor, at: range.lowerBound, effectiveRange: nil) as? UIColor
        #expect(colour == ReaderPalette.of(.NIGHT).accent)
        #expect(c.selection == ListSelection(chapter: 0, paragraph: 2, range: range))
    }

    @Test("the illustrations toggle shifts the rows: the selection stays on its paragraph, the row now at its old index is plain")
    func illustrationsToggle() async throws {
        let r = try await Reading(showIllustrations: false)
        defer { r.close() }
        let c = r.controller
        let range = 2..<7
        let oldItem = r.item(0, 5)
        _ = r.cell(0, 5)
        c.setSelection(ListSelection(chapter: 0, paragraph: 5, range: range))
        r.h.update(content: r.content.with(showIllustrations: true), appearance: c.appearance)
        let newItem = r.item(0, 5)
        #expect(newItem == oldItem + 1, "the picture's row comes before")
        #expect(r.cell(0, 5).textBlock.highlight == range)
        let atOld = try #require(r.h.cell(oldItem) as? ParagraphCell)
        #expect(atOld.textBlock.highlight == nil && !atOld.handles.isShowing)
        #expect(Self.alpha(atOld.translationColumn, is: 0.2))
    }

    @Test("the list's hit test finds nothing under the reader's chrome — not the text (the tap, the long press, the handles, the scroll), not a note's download button, not the divider's strip (its grip) — and finds each of them beside it; the chrome gone, the text again")
    func hitTestUnderChrome() async throws {
        let r = try await Reading(notes: [0: [6: .needsModel(.german, .bergamot)]])
        defer { r.close() }
        let list = r.h.list
        let cell = r.cell(0, 6)
        let button = r.centre(of: cell.noteView.button)
        let word = r.point(of: 3, in: cell)
        let strip = r.controller.divider.strip
        let onStrip = CGPoint(x: r.inList(CGPoint(x: strip.bounds.midX, y: 0), of: strip).x, y: word.y)
        #expect(list.hitTest(word, with: nil)?.isDescendant(of: cell.textBlock) == true, "the text")
        #expect(list.hitTest(button, with: nil)?.isDescendant(of: cell.noteView.button) == true, "the button")
        #expect(list.hitTest(onStrip, with: nil)?.isDescendant(of: list) == true, "the strip, the list's")
        func around(_ p: CGPoint) -> CGRect {
            let w = list.convert(p, to: nil)
            return CGRect(x: w.x - 10, y: w.y - 5, width: 20, height: 10)
        }
        r.controller.chromeFrames = [around(word), around(button), around(onStrip)]
        #expect(list.hitTest(word, with: nil) == nil, "the text under the chrome")
        #expect(list.hitTest(button, with: nil) == nil, "the download button under the chrome")
        #expect(list.hitTest(onStrip, with: nil) == nil, "the strip under the chrome")
        // The divider lies over the list as its sibling: the guard covers its grip only because the
        // divider takes no touch itself (the grip's recognizer is on the list).
        let divider: SplitDivider = r.controller.divider
        let overStrip = r.controller.view.hitTest(r.controller.view.convert(onStrip, from: list), with: nil)
        #expect(overStrip?.isDescendant(of: divider) != true, "the divider under the chrome: \(String(describing: overStrip))")
        r.controller.chromeFrames = []
        #expect(list.hitTest(word, with: nil)?.isDescendant(of: cell.textBlock) == true, "the chrome gone")
    }
}
