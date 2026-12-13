import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// `ReaderList` in a SwiftUI host: one controller, a pending jump passed once and consumed, the hold
/// outliving the update that clears it, a flush token.
@MainActor
struct ReaderListRepresentableTests {
    @Observable
    final class Model {
        var jump: ReaderJump?
        var appearance = ReadingAppearance.defaults
        var flush = 0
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

        var body: some View {
            if model.shown { list }
        }

        private var list: some View {
            ReaderList(
                content: model.content ?? content, appearance: model.appearance,
                translation: model.translation, sourceLanguage: model.sourceLanguage, pendingJump: model.jump,
                startsAtTop: model.startsAtTop,
                flushToken: model.flush,
                onJumpConsumed: {
                    model.consumed += 1
                    model.jump = nil
                },
                onPositionChanged: { model.positions.append($0) }, onBookEndChanged: { _ in },
                onVisibleRange: { _, _ in model.ranges += 1 }, onDownload: { model.downloads.append($0) },
                selection: model.selection, wordHighlightEnabled: model.wordHighlight,
                onWordPressed: { model.pressed.append([$0, $1, $2]) }, onSelectionDrag: { model.drags.append([$0, $1]) },
                onSelectionDragEnd: { model.dragEnds += 1 }, chromeFrames: model.chromeFrames, onTap: { model.taps += 1 })
        }
    }

    private static func controller(in view: UIViewController) -> ReaderListController? {
        if let c = view as? ReaderListController { return c }
        for child in view.children { if let c = controller(in: child) { return c } }
        return nil
    }

    @Test("a pending jump is applied once and consumed; the hold survives the update that clears it; one controller; a new flush token reports at once")
    func pendingJump() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let content = await ReaderContent.make(book: generatedBook(files: files), showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: Host(model: model, content: content))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() async {
            for _ in 0..<20 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))  // the main run loop turns meanwhile
            }
        }
        await settle()
        let list = try #require(Self.controller(in: host))
        #expect(model.positions.isEmpty)

        let target = ReadingPosition(chapter: 25, paragraph: 60, offset: 37)
        model.jump = ReaderJump(position: target)
        await settle()
        #expect(model.consumed == 1)
        #expect(model.jump == nil)
        #expect(Self.controller(in: host) === list)
        #expect(list.isHolding)  // the update that cleared the jump did not end it
        let row = content.index.itemIndexOf(chapter: 25, paragraph: 60)
        #expect(abs(list.frame(of: row)!.minY + 37 - list.collectionView.contentOffset.y) <= 1)

        // The same appearance again: no reload, no new jump.
        model.appearance = .defaults
        await settle()
        #expect(model.consumed == 1)

        // A drag, then a flush token: the waiting position is reported at once.
        list.scrollViewWillBeginDragging(list.collectionView)
        list.collectionView.contentOffset.y += 200
        await settle()
        model.flush += 1
        await settle()
        #expect(model.positions.last == list.currentPosition())
        #expect(model.positions.last != target)
    }

    @Test("a list taken off the screen reports its waiting position at once")
    func dismantleFlushes() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let content = await ReaderContent.make(book: generatedBook(files: files), showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: Host(model: model, content: content))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() async {
            for _ in 0..<20 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await settle()
        model.jump = ReaderJump(position: ReadingPosition(chapter: 3, paragraph: 10, offset: 0))
        await settle()
        let list = try #require(Self.controller(in: host))
        list.scrollViewWillBeginDragging(list.collectionView)
        list.collectionView.contentOffset.y += 300
        await settle()
        let shown = list.currentPosition()
        let reportedBefore = model.positions.count

        model.shown = false
        await settle()

        #expect(model.positions.count == reportedBefore + 1)
        #expect(model.positions.last == shown)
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
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: Host(model: model, content: content))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() async {
            for _ in 0..<20 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await settle()
        model.flush += 1
        await settle()
        #expect(model.positions == [.START])

        model.content = otherContent
        await settle()
        model.flush += 1
        await settle()
        #expect(model.positions == [.START, .START])
    }

    @Test("the snapshot, the source language and the two callbacks reach the controller, and follow the model")
    func translationPassesThrough() async throws {
        let book = makeBook([("One", prose(20), [])])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        model.startsAtTop = true
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: Host(model: model, content: content))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() async {
            for _ in 0..<20 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await settle()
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
        await settle()
        #expect(list.translation == snapshot)
        #expect(list.sourceLanguage == "en")
        let cell = try #require(list.collectionView.cellForItem(at: IndexPath(item: 1, section: 0)) as? ParagraphCell)
        cell.noteView.button.sendActions(for: .touchUpInside)
        #expect(model.downloads == [.german])
    }

    @Test("the selection, the word highlight switch and the selection callbacks reach the controller, and follow the model")
    func selectionPassesThrough() async throws {
        let book = makeBook([("One", prose(20), [])])
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let model = Model()
        model.startsAtTop = true
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: ReaderListHarness.phone)
        let host = UIHostingController(rootView: Host(model: model, content: content))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() async {
            for _ in 0..<20 {
                window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await settle()
        let list = try #require(Self.controller(in: host))

        let selected = ListSelection(chapter: 0, paragraph: 2, range: 0..<4)
        model.selection = selected
        model.wordHighlight = false
        let footer = CGRect(x: 0, y: 700, width: 390, height: 60)
        model.chromeFrames = [footer]
        await settle()
        #expect(list.selection == selected)
        #expect(!list.wordHighlightEnabled)
        #expect(list.chromeFrames == [footer], "the chrome's frames reach the list")
        let cell = try #require(list.collectionView.cellForItem(at: IndexPath(item: content.index.itemIndexOf(chapter: 0, paragraph: 2), section: 0)) as? ParagraphCell)
        #expect(cell.textBlock.highlight == 0..<4, "drawn on the selected row")

        model.selection = nil
        model.wordHighlight = true
        model.chromeFrames = []
        await settle()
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
