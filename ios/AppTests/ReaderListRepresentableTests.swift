import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// `ReaderList` in a SwiftUI host: one controller, a pending jump passed once and consumed, the hold
/// outliving the update that clears it, the flush handle, the clock it is given. Tests of the position's
/// reports pass a manual clock: no debounce elapses unless the test advances it, so a report is the
/// flush's.
@MainActor
struct ReaderListRepresentableTests {
    @MainActor
    @Observable
    final class Model {
        var jump: ReaderJump?
        var appearance = ReadingAppearance.defaults
        /// The owner's handle to the list (`ReaderList.flush`); replaced: the list moves to the new one.
        var flush = ReaderListFlush()
        /// Another value makes SwiftUI replace the list by a new one.
        var generation = 0
        var consumed = 0
        var positions: [ReadingPosition] = []
        var shown = true
        var startsAtTop = false
        /// Replaces the host's content (another book).
        var content: ReaderContent?
        var translation = TranslationSnapshot.off
        var sourceLanguage: String?
        var ranges = 0
        var downloads: [Language] = []
        var selection: ListSelection?
        var wordHighlight = true
        var pressed: [[Int]] = []
        var drags: [[Int]] = []
        var dragEnds = 0
        var taps = 0
        var chromeFrames: [CGRect] = []
    }

    struct Host: View {
        let model: Model
        let content: ReaderContent
        var clock: (any ReaderListClock)?

        var body: some View {
            if model.shown { list.id(model.generation) }
        }

        private var list: some View {
            ReaderList(
                content: model.content ?? content, appearance: model.appearance,
                translation: model.translation, sourceLanguage: model.sourceLanguage, pendingJump: model.jump,
                startsAtTop: model.startsAtTop,
                flush: model.flush,
                onJumpConsumed: {
                    model.consumed += 1
                    model.jump = nil
                },
                onPositionChanged: { model.positions.append($0) }, onBookEndChanged: { _ in },
                onVisibleRange: { _, _ in model.ranges += 1 }, onDownload: { model.downloads.append($0) },
                selection: model.selection, wordHighlightEnabled: model.wordHighlight,
                onWordPressed: { model.pressed.append([$0, $1, $2]) }, onSelectionDrag: { model.drags.append([$0, $1]) },
                onSelectionDragEnd: { model.dragEnds += 1 }, chromeFrames: model.chromeFrames, onTap: { model.taps += 1 },
                clock: clock)
        }
    }

    private static func controller(in view: UIViewController) -> ReaderListController? {
        if let c = view as? ReaderListController { return c }
        for child in view.children { if let c = controller(in: child) { return c } }
        return nil
    }

    @Test("a pending jump is applied once and consumed; the hold survives the update that clears it; one controller; a flush reports within the call")
    func pendingJump() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let content = await ReaderContent.make(book: generatedBook(files: files), showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        let host = UIHostingController(rootView: Host(model: model, content: content, clock: ManualClock()))

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            await tree.pump(passes: 20)
            let list = try #require(Self.controller(in: host))
            #expect(model.positions.isEmpty)

            let target = ReadingPosition(chapter: 25, paragraph: 60, offset: 37)
            model.jump = ReaderJump(position: target)
            await tree.pump(passes: 20)
            #expect(model.consumed == 1)
            #expect(model.jump == nil)
            #expect(Self.controller(in: host) === list)
            #expect(list.isHolding)  // the update that cleared the jump did not end it
            let row = content.index.itemIndexOf(chapter: 25, paragraph: 60)
            #expect(abs(list.frame(of: row)!.minY + 37 - list.collectionView.contentOffset.y) <= 1)

            // The same appearance again: no reload, no new jump.
            model.appearance = .defaults
            await tree.pump(passes: 20)
            #expect(model.consumed == 1)

            // A drag, then a flush: the position is reported before the call returns.
            list.scrollViewWillBeginDragging(list.collectionView)
            list.collectionView.contentOffset.y += 200
            await tree.pump(passes: 20)
            #expect(model.positions.isEmpty, "no time passed on the list's clock: nothing reported yet")
            model.flush.flush()
            #expect(model.positions == [list.currentPosition()])
            #expect(model.positions.last != target)
        }
    }

    @Test("a list taken off the screen reports its waiting position at once")
    func dismantleFlushes() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let content = await ReaderContent.make(book: generatedBook(files: files), showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        let host = UIHostingController(rootView: Host(model: model, content: content, clock: ManualClock()))

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            await tree.pump(passes: 20)
            model.jump = ReaderJump(position: ReadingPosition(chapter: 3, paragraph: 10, offset: 0))
            await tree.pump(passes: 20)
            let list = try #require(Self.controller(in: host))
            list.scrollViewWillBeginDragging(list.collectionView)
            list.collectionView.contentOffset.y += 300
            await tree.pump(passes: 20)
            let shown = list.currentPosition()
            let reportedBefore = model.positions.count

            model.shown = false
            await tree.pump(passes: 20)

            #expect(model.positions.count == reportedBefore + 1)
            #expect(model.positions.last == shown)
        }
    }

    @Test("a book opened at its start: startAtTop from the first update (before the view loads) reports the start; another book starts at its top again")
    func startsAtTop() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let content = await ReaderContent.make(book: generatedBook(files: files), showIllustrations: true, sizes: PictureSizes())
        var other = makeBook([("Other", prose(40), [])])
        other.filePath = "other-book"
        let otherContent = await ReaderContent.make(book: other, showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        model.startsAtTop = true
        let host = UIHostingController(rootView: Host(model: model, content: content, clock: ManualClock()))

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            await tree.pump(passes: 20)
            #expect(model.positions.isEmpty)
            model.flush.flush()
            #expect(model.positions == [.START])

            model.content = otherContent
            await tree.pump(passes: 20)
            model.flush.flush()
            #expect(model.positions == [.START, .START])
        }
    }

    /// Scrolls `list` by `points` as a finger does, with no pass of the run loop.
    private static func drag(_ list: ReaderListController, by points: CGFloat) {
        list.scrollViewWillBeginDragging(list.collectionView)
        list.collectionView.contentOffset.y += points
        list.scrollViewDidEndDragging(list.collectionView, willDecelerate: false)
    }

    @Test("a flush before the list exists and after it has gone does nothing; the list's going still reports its place itself")
    func flushWithoutList() async throws {
        let book = makeBook([("One", prose(60), [])])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        model.startsAtTop = true
        model.shown = false
        let host = UIHostingController(rootView: Host(model: model, content: content, clock: ManualClock()))

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            await tree.pump(passes: 20)
            model.flush.flush()
            #expect(model.positions.isEmpty)

            model.shown = true
            await tree.pump(passes: 20)
            // Held here: the handle's weak reference alone would not make the calls below do nothing.
            let list = try #require(Self.controller(in: host))
            Self.drag(list, by: 300)
            let shown = list.currentPosition()
            model.shown = false
            await tree.pump(passes: 20)
            #expect(model.positions == [shown], "the list's going reported its place, once")

            Self.drag(list, by: 300)
            try #require(list.currentPosition() != shown, "precondition: the gone list has something to report")
            model.flush.flush()
            #expect(model.positions == [shown], "a flush reached a list that has gone")
        }
    }

    @Test("a list SwiftUI replaces by a new one: the old one reports its place as it goes, and a flush then reaches the new one")
    func replacedListKeepsTheHandle() async throws {
        let book = makeBook([("One", prose(60), [])])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        model.startsAtTop = true
        let host = UIHostingController(rootView: Host(model: model, content: content, clock: ManualClock()))

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            await tree.pump(passes: 20)
            let old = try #require(Self.controller(in: host))
            Self.drag(old, by: 300)
            let oldPlace = old.currentPosition()

            model.generation += 1
            await tree.pump(passes: 20)
            let new = try #require(Self.controller(in: host))
            try #require(new !== old, "precondition: another list")
            #expect(model.positions == [oldPlace])
            Self.drag(new, by: 600)
            let newPlace = new.currentPosition()
            try #require(newPlace != oldPlace)
            model.flush.flush()
            #expect(model.positions == [oldPlace, newPlace])
        }
    }

    @Test("two lists alive, each with its own handle: a flush reaches its own list only; a list given another handle answers that one only")
    func twoListsFlushTheirOwn() async throws {
        let book = makeBook([("One", prose(60), [])])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let (a, b) = (Model(), Model())
        a.startsAtTop = true
        b.startsAtTop = true
        let host = UIHostingController(rootView: HStack(spacing: 0) {
            Host(model: a, content: content, clock: ManualClock())
            Host(model: b, content: content, clock: ManualClock())
        })

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            await tree.pump(passes: 20)
            a.flush.flush()
            #expect(a.positions == [.START])
            #expect(b.positions.isEmpty, "a's flush reached b's list")
            b.flush.flush()
            #expect(b.positions == [.START])
            #expect(a.positions == [.START])

            let list = try #require(Self.controller(in: host))
            Self.drag(list, by: 300)
            let owner = a.positions.count
            let before = a.flush
            a.flush = ReaderListFlush()
            await tree.pump(passes: 20)
            before.flush()
            #expect(a.positions.count == owner, "the handle taken away still reaches the list")
            a.flush.flush()
            #expect(a.positions == [.START, list.currentPosition()])
        }
    }

    @Test("the list's reports run on the clock it is given (spec D3b)")
    func clockReachesList() async throws {
        let book = makeBook([("One", prose(60), [])])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        model.startsAtTop = true
        let clock = ManualClock()
        let host = UIHostingController(rootView: Host(model: model, content: content, clock: clock))

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            await tree.pump(passes: 20)
            let list = try #require(Self.controller(in: host))
            #expect(model.positions.isEmpty)
            clock.advance(ReaderListReports.positionDelay)
            #expect(model.positions == [.START])

            list.scrollViewWillBeginDragging(list.collectionView)
            list.collectionView.contentOffset.y += 300
            await tree.pump(passes: 20)
            #expect(model.positions == [.START])
            clock.advance(ReaderListReports.positionDelay)
            #expect(model.positions == [.START, list.currentPosition()])
        }
    }

    @Test("the snapshot, the source language and the two callbacks reach the controller, and follow the model")
    func translationPassesThrough() async throws {
        let book = makeBook([("One", prose(20), [])])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        model.startsAtTop = true
        let host = UIHostingController(rootView: Host(model: model, content: content))

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            await tree.pump(passes: 20)
            let list = try #require(Self.controller(in: host))
            #expect(list.translation == .off && list.sourceLanguage == nil)
            #expect(model.ranges == 1, "the range after the place was decided")
            var snapshot = TranslationSnapshot.off
            snapshot.shown = true
            snapshot.target = .russian
            snapshot.translations = [0: prose(20).map { _ in "Перевод." }]
            snapshot.notes = [0: [0: .needsModel(.german, .bergamot)]]
            model.translation = snapshot
            model.sourceLanguage = "en"
            await tree.pump(passes: 20)
            #expect(list.translation == snapshot)
            #expect(list.sourceLanguage == "en")
            let cell = try #require(list.collectionView.cellForItem(at: IndexPath(item: 1, section: 0)) as? ParagraphCell)
            cell.noteView.button.sendActions(for: .touchUpInside)
            #expect(model.downloads == [.german])
        }
    }

    @Test("the selection, the word highlight switch and the selection callbacks reach the controller, and follow the model")
    func selectionPassesThrough() async throws {
        let book = makeBook([("One", prose(20), [])])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        model.startsAtTop = true
        let host = UIHostingController(rootView: Host(model: model, content: content))

        try await HostedTree.host(host, size: ReaderListHarness.phone, key: true) { tree in
            await tree.pump(passes: 20)
            let list = try #require(Self.controller(in: host))

            let selected = ListSelection(chapter: 0, paragraph: 2, range: 0..<4)
            model.selection = selected
            model.wordHighlight = false
            let footer = CGRect(x: 0, y: 700, width: 390, height: 60)
            model.chromeFrames = [footer]
            await tree.pump(passes: 20)
            #expect(list.selection == selected)
            #expect(!list.wordHighlightEnabled)
            #expect(list.chromeFrames == [footer], "the chrome's frames reach the list")
            let cell = try #require(list.collectionView.cellForItem(at: IndexPath(item: content.index.itemIndexOf(chapter: 0, paragraph: 2), section: 0)) as? ParagraphCell)
            #expect(cell.textBlock.highlight == 0..<4, "drawn on the selected row")

            model.selection = nil
            model.wordHighlight = true
            model.chromeFrames = []
            await tree.pump(passes: 20)
            #expect(list.selection == nil)
            #expect(list.wordHighlightEnabled)
            #expect(list.chromeFrames.isEmpty, "… and their going")

            list.onWordPressed?(0, 2, 5)
            list.onSelectionDrag?(1, 9)
            list.onSelectionDragEnd?()
            list.onTap?()
            #expect(model.pressed == [[0, 2, 5]])
            #expect(model.drags == [[1, 9]])
            #expect(model.dragEnds == 1)
            #expect(model.taps == 1)
        }
    }
}
