import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// The list fed translation snapshots (plan 2B Task 4): only the rows whose column changed are
/// configured again, the text on top does not move, a layout change keeps the place through a
/// re-jump; the visible range the engine is told.
@MainActor
struct ReaderListTranslationTests {
    nonisolated static let windows = ["phone", "tablet"]

    static func size(_ window: String) -> CGSize {
        window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone
    }

    /// 10 chapters of 60 paragraphs of prose of different lengths.
    static let book = makeBook((0..<10).map { c in
        (title: "C\(c)", paragraphs: (0..<60).map { p in
            "\(c):\(p) " + String(repeating: "The river ran slowly past the mill while the miller's daughter watched. ", count: 1 + (p * 7) % 5)
        }, images: [ChapterImage]())
    })

    /// Every paragraph translated (a short line), but `awaited`.
    static func snapshot(awaiting awaited: [ReadingPosition] = []) -> TranslationSnapshot {
        var s = TranslationSnapshot.off
        s.shown = true
        s.target = .russian
        for (c, chapter) in book.chapters.enumerated() {
            s.translations[c] = chapter.paragraphs.indices.map { p in
                awaited.contains(ReadingPosition(chapter: c, paragraph: p, offset: 0)) ? "" : "Перевод \(c):\(p)."
            }
        }
        return s
    }

    /// A list of `book` with the translation shown, opened at 5:20 and read on by drags (the hold
    /// ended, the rows above measured); configurations counted per row.
    @MainActor
    final class Reading {
        let h: ReaderListHarness
        let clock: ManualClock
        var configured: [Int: Int] = [:]
        let content: ReaderContent

        init(_ window: String, snapshot: TranslationSnapshot) async {
            clock = ManualClock()
            content = await ReaderContent.make(book: ReaderListTranslationTests.book, showIllustrations: false, sizes: PictureSizes())
            h = ReaderListHarness(content: content, size: ReaderListTranslationTests.size(window), translation: snapshot, clock: clock)
            h.controller.cellOverride = { [unowned self] _, path in
                configured[path.item, default: 0] += 1
                return nil
            }
            h.jump(ReadingPosition(chapter: 5, paragraph: 20, offset: 0))
            for _ in 0..<20 { h.drag(by: 30) }
            clock.advance(1)
        }

        func row(_ c: Int, _ p: Int) -> Int { content.index.itemIndexOf(chapter: c, paragraph: p) }

        /// The row across the top edge.
        var topRow: Int {
            let top = h.list.contentOffset.y
            return h.controller.visibleRows.first { h.controller.frame(of: $0)!.maxY > top }!
        }

        func close() {
            h.controller.cellOverride = nil
            h.close()
        }
    }

    static func position(_ index: BookItemIndex, _ row: Int) -> ReadingPosition {
        index.positionAt(itemIndex: row, itemOffset: 0)
    }

    // MARK: The diff

    @Test("changedParagraphs: a new text, a note, the download of a noted language; nothing for equal content in fresh arrays, nor for a text a noted paragraph does not draw")
    func changedParagraphs() {
        let originals: (Int, Int) -> String? = { c, p in c < 2 && p < 3 ? "Original \(c):\(p)" : nil }
        var old = TranslationSnapshot.off
        old.shown = true
        old.target = .russian
        old.translations = [0: ["a", "", "c"], 1: ["x", "y", "z"]]
        old.notes = [1: [2: .needsModel(.german, .bergamot)]]
        func names(_ new: TranslationSnapshot) -> Set<String> {
            Set(new.changedParagraphs(from: old, originals: originals).map { "\($0.chapter):\($0.paragraph)" })
        }
        var same = old
        same.translations = [0: ["a", "", "c"].map { String($0) }, 1: Array(["x", "y", "z"])]
        #expect(names(same).isEmpty)
        var text = old
        text.translations[0]![1] = "b"
        #expect(names(text) == ["0:1"])
        var hidden = old
        hidden.translations[1]![2] = "not drawn: the paragraph shows its original"
        #expect(names(hidden).isEmpty)
        var noted = old
        noted.notes[0] = [0: .translatedFrom(.german)]
        #expect(names(noted) == ["0:0"])
        var download = old
        download.downloads = [.german: .running(0.5)]
        #expect(names(download) == ["1:2"])
        var other = old
        other.downloads = [.french: .failed]
        #expect(names(other).isEmpty)
        var longer = old
        longer.translations[0]!.append("d")
        #expect(names(longer).isEmpty, "a paragraph the book does not have")
        var gone = old
        gone.translations[0] = nil
        #expect(names(gone) == ["0:0", "0:2"])
    }

    @Test("a download's progress changes a row only when what it draws changes: 0.123 → 0.124 (both 12 %) none; 0.129 → 0.131 the rows of that language only; running → failed those rows")
    func downloadProgressChangesWhatIsDrawnOnly() {
        let originals: (Int, Int) -> String? = { c, p in "Original \(c):\(p)" }
        var base = TranslationSnapshot.off
        base.shown = true
        base.target = .russian
        base.translations = [0: ["a", "b", "c"], 1: ["x", "y"]]
        base.notes = [0: [1: .needsModel(.german, .bergamot)], 1: [0: .needsModel(.german, .bergamot), 1: .needsModel(.french, .bergamot)]]
        func names(_ from: [Language: LanguageDownload], _ to: [Language: LanguageDownload]) -> Set<String> {
            var old = base, new = base
            old.downloads = from
            new.downloads = to
            return Set(new.changedParagraphs(from: old, originals: originals).map { "\($0.chapter):\($0.paragraph)" })
        }
        #expect(names([.german: .running(0.123)], [.german: .running(0.124)]).isEmpty)
        #expect(names([.german: .running(0.129), .french: .running(0.5)], [.german: .running(0.131), .french: .running(0.5)]) == ["0:1", "1:0"])
        #expect(names([.german: .running(0.4)], [.german: .failed]) == ["0:1", "1:0"])
        #expect(names([.french: .running(nil)], [.french: .running(.nan)]).isEmpty, "both unknown")
    }

    @Test("the diff of a 5,000-paragraph chapter where one translation changed (the engine's copy-and-replace): one chapter walked, at most one text's bytes compared, the one row named; an untouched book walks nothing")
    func longChapterDiffIsBounded() {
        let texts = (0..<5_000).map { "Перевод абзаца \($0): " + String(repeating: "длинный текст перевода ", count: 4) }
        var old = TranslationSnapshot.off
        old.shown = true
        old.target = .russian
        old.translations = [0: texts, 1: Array(texts.prefix(100))]
        var new = old
        new.translations[0]![2_345] = "Новый перевод."
        let originals: (Int, Int) -> String? = { _, _ in "An original paragraph." }
        var cost = TranslationSnapshot.DiffCost()
        let changed = new.changedParagraphs(from: old, originals: originals, cost: &cost)
        #expect(changed.map { "\($0.chapter):\($0.paragraph)" } == ["0:2345"])
        #expect(cost.chaptersWalked == 1, "\(cost)")
        #expect(cost.textsCompared <= 1, "\(cost)")
        // The same length, other bytes: decided by comparing that one text.
        var same = old
        let replaced = texts[17].replacingOccurrences(of: "длинный", with: "краткий")
        #expect(replaced.utf8.count == texts[17].utf8.count)
        same.translations[0]![17] = replaced
        cost = TranslationSnapshot.DiffCost()
        #expect(same.changedParagraphs(from: old, originals: originals, cost: &cost).map(\.paragraph) == [17])
        #expect(cost == TranslationSnapshot.DiffCost(chaptersWalked: 1, textsCompared: 1), "\(cost)")
        cost = TranslationSnapshot.DiffCost()
        #expect(old.changedParagraphs(from: old, originals: originals, cost: &cost).isEmpty)
        #expect(cost == TranslationSnapshot.DiffCost(), "\(cost)")
    }

    // MARK: update(translation:)

    @Test("a translation arriving for the row on top (at rest, less than half on screen), for one above it and for one below: no other row is configured again, a row on screen is configured once and grows; the top paragraph stays within 0.5 pt; no jump, no hold, the position unchanged; the row above shows it when it comes back in",
          arguments: windows, ["top", "straddling", "above", "below"])
    func arrivalReconfiguresOnlyThatRow(window: String, which: String) async {
        let r = await Reading(window, snapshot: Self.snapshot())
        defer { r.close() }
        let h = r.h
        var top = r.topRow
        if which == "straddling" {
            // Scrolled into its last 15 pt: UIKit alone would move it by the whole change.
            h.drag(by: h.controller.frame(of: top)!.maxY - 15 - h.list.contentOffset.y)
            r.clock.advance(1)
            top = r.topRow
        }
        let target = switch which {
        case "above": top - 1
        case "below": top + 2
        default: top
        }
        guard case let .paragraph(c, p) = r.content.index.rows[target] else {
            Issue.record("row \(target) is not a paragraph")
            return
        }
        let screenTop = h.screenTop(of: top)!
        let place = h.controller.currentPosition()
        let reports = h.positions.count
        let before = r.configured
        var snapshot = h.controller.translation
        let long = String(repeating: "Длинный перевод абзаца, который втрое длиннее. ", count: 40)
        snapshot.translations[c]![p] = long
        let height = h.controller.frame(of: target)!.height
        h.controller.update(translation: snapshot)
        let label = "\(window) \(which)"
        var changed = r.configured.filter { before[$0.key] != $0.value }.map(\.key)
        if which == "above" {
            // Wholly above the top edge: UIKit leaves it to be measured when it comes back in.
            #expect(h.controller.frame(of: target)!.maxY <= h.list.contentOffset.y, "\(label)")
            #expect(changed.allSatisfy { $0 == target }, "\(label): configured \(changed)")
        } else {
            #expect(changed == [target], "\(label): configured \(changed)")
            #expect(r.configured[target] == (before[target] ?? 0) + 1, "\(label)")
            #expect(h.controller.frame(of: target)!.height > height + 100, "\(label): grew")
        }
        #expect(abs(h.screenTop(of: top)! - screenTop) <= 0.5, "\(label): \(screenTop) → \(h.screenTop(of: top)!)")
        h.layout()
        #expect(abs(h.screenTop(of: top)! - screenTop) <= 0.5, "\(label) after layout")
        #expect(!h.controller.isHolding, "\(label)")
        r.clock.advance(1)
        #expect(h.controller.currentPosition() == place, "\(label)")
        #expect(h.positions.count == reports, "\(label)")
        // The same content again, in fresh arrays: nothing is configured.
        let again = r.configured
        var fresh = snapshot
        fresh.translations = snapshot.translations.mapValues { $0.map { String($0) } }
        h.controller.update(translation: fresh)
        h.layout()
        changed = r.configured.filter { again[$0.key] != $0.value }.map(\.key)
        #expect(changed.isEmpty, "\(label): \(changed)")
        if which == "above" {
            // Back up to it, as a finger would: the new translation, the row's new height.
            for _ in 0..<200 where h.controller.frame(of: target)!.maxY <= h.list.contentOffset.y { h.drag(by: -40) }
            let cell = h.list.cellForItem(at: IndexPath(item: target, section: 0)) as? ParagraphCell
            #expect(cell?.translationText == long, "\(label)")
            #expect(h.controller.frame(of: target)!.height > height + 100, "\(label): grew")
        }
    }

    @Test("while a finger is on the list a translation waits; at the scroll's end the row is configured once and the top kept",
          arguments: windows)
    func arrivalWaitsForTheScroll(window: String) async {
        let r = await Reading(window, snapshot: Self.snapshot())
        defer { r.close() }
        let h = r.h
        let top = r.topRow
        guard case let .paragraph(c, p) = r.content.index.rows[top] else { return }
        let screenTop = h.screenTop(of: top)!
        let before = r.configured[top] ?? 0
        h.controller.place.trackingOverride = true
        var snapshot = h.controller.translation
        snapshot.translations[c]![p] = String(repeating: "Длинный перевод. ", count: 40)
        h.controller.update(translation: snapshot)
        h.layout()
        #expect(r.configured[top] ?? 0 == before, "\(window): waited")
        h.controller.place.trackingOverride = nil
        h.controller.scrollViewDidEndDragging(h.list, willDecelerate: false)
        h.layout()
        #expect(r.configured[top] ?? 0 == before + 1)
        #expect(abs(h.screenTop(of: top)! - screenTop) <= 0.5)
    }

    @Test("a translation for a row without a cell configures nothing now and is drawn when the row comes in",
          arguments: windows)
    func arrivalOffScreen(window: String) async {
        let r = await Reading(window, snapshot: Self.snapshot(awaiting: [ReadingPosition(chapter: 8, paragraph: 3, offset: 0)]))
        defer { r.close() }
        let h = r.h
        let before = r.configured
        var snapshot = h.controller.translation
        snapshot.translations[8]![3] = "Пришло."
        h.controller.update(translation: snapshot)
        h.layout()
        #expect(r.configured == before)
        let cell = h.cell(r.row(8, 3)) as! ParagraphCell
        #expect(cell.translationText == "Пришло.")
    }

    @Test("a change of the ratio, of shown or of the target re-lays every row out through the place-kept path: a re-jump to the place shown (a fresh hold), the position unchanged",
          arguments: windows, ["ratio", "hidden", "target", "source"])
    func layoutChangeKeepsThePlace(window: String, change: String) async {
        let r = await Reading(window, snapshot: Self.snapshot())
        defer { r.close() }
        let h = r.h
        let place = h.controller.currentPosition()
        #expect(!h.controller.isHolding)
        let row = r.row(place.chapter, place.paragraph + 2)
        let width = (h.cell(row) as! ParagraphCell).textBlock.textFrame.width
        h.jump(place)  // back to the place (the cell lookup may have scrolled)
        r.clock.advance(11)
        var snapshot = h.controller.translation
        switch change {
        case "ratio": snapshot.splitRatio = 0.7
        case "hidden": snapshot.shown = false
        case "target": snapshot.target = .german
        default: break
        }
        if change == "source" {
            h.controller.update(sourceLanguage: .english)
        } else {
            h.controller.update(translation: snapshot)
        }
        h.layout()
        #expect(h.controller.isHolding, "\(window) \(change): re-jumped")
        #expect(h.controller.currentPosition() == place, "\(window) \(change)")
        let cell = h.list.cellForItem(at: IndexPath(item: row, section: 0)) as? ParagraphCell
        switch change {
        case "ratio": #expect(cell.map { $0.textBlock.textFrame.width > width } == true)
        case "hidden": #expect(cell.map { $0.translationColumn.isHidden } == true)
        case "target": #expect(cell.map { $0.translationBlock.attributedText.attribute(.languageIdentifier, at: 0, effectiveRange: nil) as? String } == "de")
        default: #expect(cell.map { $0.textBlock.attributedText.attribute(.languageIdentifier, at: 0, effectiveRange: nil) as? String } == "en")
        }
    }

    @Test("the cached height of a row follows what it draws: a row measured with the placeholder is measured again with its text, and the same row hidden is 1C's height")
    func cachedHeightFollowsTheContent() async {
        let awaited = ReadingPosition(chapter: 0, paragraph: 2, offset: 0)
        var snapshot = Self.snapshot(awaiting: [awaited])
        let content = await ReaderContent.make(book: Self.book, showIllustrations: false, sizes: PictureSizes())
        let h = ReaderListHarness(content: content, translation: snapshot)
        defer { h.close() }
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 2)
        let waiting = h.controller.frame(of: row)!.height
        snapshot.translations[0]![2] = String(repeating: "Длинный перевод. ", count: 60)
        h.show(snapshot)
        let grown = h.controller.frame(of: row)!.height
        #expect(grown > waiting + 100)
        // Back to awaiting, then to the text: each height is its own, not a cached other one.
        snapshot.translations[0]![2] = ""
        h.show(snapshot)
        #expect(h.controller.frame(of: row)!.height == waiting)
        snapshot.translations[0]![2] = String(repeating: "Длинный перевод. ", count: 60)
        h.show(snapshot)
        #expect(h.controller.frame(of: row)!.height == grown)
    }

    @Test("a source and a target change in one update make one re-layout; a re-layout that shows the same paragraphs reports no range again",
          arguments: windows)
    func oneRelayoutAndNoRepeatedRange(window: String) async {
        let r = await Reading(window, snapshot: Self.snapshot())
        defer { r.close() }
        let h = r.h
        r.clock.advance(1)
        let reloads = h.controller.reloads
        let ranges = h.ranges.count
        var snapshot = h.controller.translation
        snapshot.target = .german
        h.controller.update(translation: snapshot, sourceLanguage: .english)
        h.layout()
        r.clock.advance(1)
        #expect(h.controller.reloads == reloads + 1, "\(window): \(h.controller.reloads - reloads) re-layouts")
        #expect(h.controller.translation.target == .german && h.controller.sourceLanguage == .english)
        #expect(h.ranges.count == ranges, "\(window): \(h.ranges.count - ranges) ranges")
    }

    @Test("another display scale (a move to another screen) re-lays the rows out on its pixels, the place kept",
          arguments: windows)
    func displayScaleChangeKeepsThePlace(window: String) async {
        let r = await Reading(window, snapshot: Self.snapshot())
        defer { r.close() }
        let h = r.h
        let place = h.controller.currentPosition()
        let reloads = h.controller.reloads
        let scale: CGFloat = h.list.traitCollection.displayScale == 2 ? 3 : 2
        h.controller.traitOverrides.displayScale = scale
        h.layout()
        #expect(h.controller.reloads == reloads + 1, "\(window): \(h.controller.reloads - reloads) re-layouts")
        #expect(h.controller.currentPosition() == place, "\(window)")
        let cells = h.list.visibleCells.compactMap { $0 as? ParagraphCell }
        #expect(!cells.isEmpty)
        for cell in cells {
            #expect(cell.translation?.scale == scale, "\(window)")
            let x = cell.rule.frame.minX * scale
            #expect(abs(x - x.rounded()) < 1e-6, "\(window): rule at \(cell.rule.frame.minX)")
        }
    }

    // MARK: Visible range

    @Test("the visible range of a screen with a masthead on top and a picture at the bottom: the paragraph below the masthead to the paragraph above the picture; reported at once after the jump and not before the place is decided")
    func visibleRangeMixedScreen() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let tall = files.picture("tall.png", width: 400, height: 2000)
        let book = makeBook([
            ("One", ["First, short.", "Second, short."], [ChapterImage(anchorParagraph: 2, path: tall)]),
            ("Two", prose(30, chapter: 1), []),
        ])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let clock = ManualClock()
        let h = ReaderListHarness(content: content, clock: clock)
        defer { h.close() }
        clock.advance(1)
        #expect(h.ranges.isEmpty, "nothing before the place is decided")
        h.jump(ReadingPosition(chapter: 0, paragraph: 0, offset: 0), atChapterStart: true)
        let picture = try #require(content.index.rows.firstIndex(of: .image(chapter: 0, image: 0)))
        let frame = h.controller.frame(of: picture)!
        let top = h.list.contentOffset.y
        #expect(frame.minY < top + h.list.bounds.height && frame.maxY > top + h.list.bounds.height, "the picture is the last row on screen")
        #expect(h.controller.frame(of: 0)!.minY == top, "the masthead is on top")
        #expect(h.ranges.count == 1, "at once after the jump: \(h.ranges.count)")
        #expect(h.ranges.first?.first == ReadingPosition(chapter: 0, paragraph: 0, offset: 0))
        #expect(h.ranges.first?.last == ReadingPosition(chapter: 0, paragraph: 1, offset: 0))
        #expect(h.ranges.first?.at == clock.now)
        clock.advance(1)
        #expect(h.ranges.count == 1, "the same range is not reported again")
    }

    @Test("the visible range is reported 120 ms after it last changed, on the injected clock",
          arguments: windows)
    func visibleRangeDebounce(window: String) async {
        let r = await Reading(window, snapshot: Self.snapshot())
        defer { r.close() }
        let h = r.h
        let reported = h.ranges.count
        let before = h.controller.visibleRange()
        h.drag(by: 400)
        let first = h.controller.visibleRange()
        #expect(first != before)
        r.clock.advance(0.1)
        #expect(h.ranges.count == reported, "\(window): not before 120 ms")
        h.drag(by: 400)
        let second = h.controller.visibleRange()!
        #expect(second != first)
        let changed = r.clock.now
        r.clock.advance(0.1)
        #expect(h.ranges.count == reported, "\(window): the wait starts again at each change")
        r.clock.advance(0.03)
        #expect(h.ranges.count == reported + 1, "\(window)")
        #expect(h.ranges.last.map { VisibleRange(first: $0.first, last: $0.last) } == second)
        #expect(h.ranges.last.map { abs($0.at - (changed + 0.12)) < 1e-9 } == true)
        let index = r.content.index
        let rows = h.controller.visibleRows.filter {
            let f = h.controller.frame(of: $0)!
            return f.maxY > h.list.contentOffset.y && f.minY < h.list.contentOffset.y + h.list.bounds.height
        }
        #expect(second.first == Self.position(index, rows.first!))
        #expect(second.last == Self.position(index, rows.last!))
    }
}
