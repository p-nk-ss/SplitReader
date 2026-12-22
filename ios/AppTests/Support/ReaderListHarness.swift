import Foundation
import ImageIO
import MirrolitCore
import UIKit
import UniformTypeIdentifiers
@testable import Mirrolit

/// A `ReaderListController` in a window of a fixed size (393 × 852, or 1210 × 834 for the tablet
/// case), in the test host's scene. `layout()` runs the run loop until the list is idle.
@MainActor
final class ReaderListHarness {
    nonisolated static let phone = CGSize(width: 393, height: 852)
    nonisolated static let tablet = CGSize(width: 1210, height: 834)

    let window: UIWindow
    let controller: ReaderListController
    private(set) var taps = 0

    /// What the list reported, in order.
    private(set) var positions: [ReadingPosition] = []
    private(set) var bookEnds: [Bool] = []
    /// The visible ranges reported, in order, with the clock's time of each.
    private(set) var ranges: [(first: ReadingPosition, last: ReadingPosition, at: TimeInterval)] = []
    /// The languages "Download and translate" asked for, in order.
    private(set) var downloads: [Language] = []

    init(
        content: ReaderContent, appearance: ReadingAppearance = .defaults, size: CGSize = phone,
        translation: TranslationSnapshot = .off, sourceLanguage: String? = nil, reduceMotion: Bool? = nil,
        pictures: PictureSizes = PictureSizes(), clock: any ReaderListClock = SystemReaderListClock(),
        rowHeight: ((Int) -> CGFloat)? = nil
    ) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        controller = ReaderListController(
            content: content, appearance: appearance, translation: translation, sourceLanguage: sourceLanguage,
            pictures: pictures, clock: clock)
        controller.reduceMotionOverride = reduceMotion
        if let rowHeight { storeHeights(rowHeight) }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.onTap = { [unowned self] in taps += 1 }
        controller.onPositionChanged = { [weak self] in self?.positions.append($0) }
        controller.onBookEndChanged = { [weak self] in self?.bookEnds.append($0) }
        controller.onVisibleRange = { [weak self, unowned clock] in self?.ranges.append(($0, $1, clock.now)) }
        controller.onDownload = { [weak self] in self?.downloads.append($0) }
        layout()
    }

    /// Shows `translation` the way the reader will (Task 7) and lays out.
    func show(_ translation: TranslationSnapshot) {
        controller.update(translation: translation)
        layout()
    }

    /// Gives the window a new size (a rotation, split view) and lays out.
    func resize(to size: CGSize) {
        window.frame = CGRect(origin: .zero, size: size)
        layout()
    }

    /// Jumps and lays out.
    func jump(_ position: ReadingPosition, atChapterStart: Bool = false) {
        controller.jump(ReaderJump(position: position, atChapterStart: atChapterStart))
        layout()
    }

    /// Scrolls by `dy` as a finger would (the hold ends at the drag's start) and lays out.
    func drag(by dy: CGFloat) {
        controller.scrollViewWillBeginDragging(list)
        list.contentOffset.y += dy
        layout()
    }

    /// The top of row `row` on screen, relative to the list's top (nil when not laid out).
    func screenTop(of row: Int) -> CGFloat? {
        guard let frame = controller.frame(of: row) else { return nil }
        return frame.minY - list.contentOffset.y
    }

    /// The bottom of the scrollable range.
    var maxOffset: CGFloat { max(0, list.contentSize.height - list.bounds.height) }

    var list: UICollectionView { controller.collectionView }

    /// Lays out until nothing is pending: no layout needed after a Core Animation flush and one
    /// run-loop turn (at most 50 rounds). False when layout was still pending after them.
    @discardableResult
    func layout() -> Bool {
        for _ in 0..<50 {
            window.layoutIfNeeded()
            CATransaction.flush()
            RunLoop.main.run(until: Date())
            if !needsLayout(window) { return true }
        }
        return false
    }

    private func needsLayout(_ view: UIView) -> Bool {
        view.layer.needsLayout() || view.subviews.contains(where: needsLayout)
    }

    /// Waits until `condition` holds (a bitmap decoded off the main actor), at most `seconds`. It
    /// yields the main actor between checks (a nested run loop would not run its queued work).
    func wait(seconds: Double = 10, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
            layout()
        }
        return true
    }

    func update(content: ReaderContent? = nil, appearance: ReadingAppearance) {
        controller.update(content: content ?? controller.content, appearance: appearance)
        layout()
    }

    /// Scrolls (test only) so row `row` is shown, and returns its cell. "Shown" is
    /// `indexPathsForVisibleItems`, not `cellForItem`: UIKit also hands out a cell it prepared ahead
    /// for a row below the screen (hidden, at the estimated height), and a re-configure of that row
    /// reaches such a cell only when it is shown — read before, it still has its old content (the
    /// iPad flake of `TwoColumnRowTests`' download button).
    func cell(_ row: Int) -> UICollectionViewCell? {
        let path = IndexPath(item: row, section: 0)
        if !list.indexPathsForVisibleItems.contains(path) {
            list.scrollToItem(at: path, at: .top, animated: false)
            layout()
        }
        return list.cellForItem(at: path)
    }

    /// The row `row` in window coordinates (laid out first).
    func windowFrame(of row: Int) -> CGRect? {
        guard let cell = cell(row) else { return nil }
        return cell.convert(cell.bounds, to: window)
    }

    /// With `rowHeight`, every row is a `StoredHeightCell` of that height until `setHeight` changes it.
    private var rowHeight: ((Int) -> CGFloat)?
    private var storedHeights: [Int: CGFloat] = [:]
    /// How many times each row's cell was configured (dequeued for it, or re-configured).
    private(set) var configurations: [Int: Int] = [:]

    /// Draws every row as a `StoredHeightCell` of `rowHeight(row)` (cached in the controller's
    /// `RowHeights` like a paragraph's), so `setHeight` can change one. Before the first layout.
    private func storeHeights(_ rowHeight: @escaping (Int) -> CGFloat) {
        self.rowHeight = rowHeight
        controller.loadViewIfNeeded()
        list.register(StoredHeightCell.self, forCellWithReuseIdentifier: StoredHeightCell.reuseIdentifier)
        controller.cellOverride = { [unowned self] list, path in
            let cell = list.dequeueReusableCell(
                withReuseIdentifier: StoredHeightCell.reuseIdentifier, for: path) as! StoredHeightCell
            cell.bind(controller.content.index.rows[path.item], heights: controller.heights)
            cell.stored = storedHeight(ofRow: path.item)
            configurations[path.item, default: 0] += 1
            return cell
        }
    }

    /// The height row `row` has in the data (a harness made with `rowHeight`); its cell shows it
    /// once configured.
    func storedHeight(ofRow row: Int) -> CGFloat {
        storedHeights[row] ?? rowHeight!(row)
    }

    /// Gives row `row` the height `height` the way a translation arriving will (Task 4): the data
    /// changes, then `ReaderListController.rowsChanged([row])`. Lays out no more than
    /// `rowsChanged` does itself.
    func setHeight(ofRow row: Int, to height: CGFloat) {
        setHeights([row: height])
    }

    /// `setHeight` for several rows, told in one `rowsChanged` call.
    func setHeights(_ heights: [Int: CGFloat]) {
        precondition(rowHeight != nil, "setHeight needs a harness made with rowHeight")
        storedHeights.merge(heights) { $1 }
        controller.rowsChanged(Array(heights.keys))
    }

    /// Moves the offset by `dy` inside the list's next layout pass, as UIKit moves it itself while
    /// cells size themselves, and lays out.
    func moveInsideLayoutPass(by dy: CGFloat) {
        let list = controller.collectionView!
        list.insideLayoutPass = { [unowned list] in
            list.insideLayoutPass = nil
            list.contentOffset.y += dy
        }
        list.setNeedsLayout()
        layout()
    }

    func close() {
        controller.cellOverride = nil
        window.isHidden = true
        window.rootViewController = nil
    }
}

/// A row whose measured height is a stored number, set when the cell is configured
/// (`ReaderListHarness.setHeight`): like a paragraph, it shows a new height only once configured again.
final class StoredHeightCell: ReaderRowCell {
    static let reuseIdentifier = "storedHeight"
    var stored: CGFloat = 0

    override func measure(width: CGFloat) -> CGFloat { stored }
}

/// A clock the test moves: timers fire, in order, when `advance` passes their time.
@MainActor
final class ManualClock: ReaderListClock {
    private(set) var now: TimeInterval = 1_000
    private var timers: [Timer] = []

    final class Timer: ReaderListTimer {
        let due: TimeInterval
        let action: @MainActor () -> Void
        var cancelled = false
        init(due: TimeInterval, action: @escaping @MainActor () -> Void) {
            self.due = due
            self.action = action
        }
        func cancel() { cancelled = true }
    }

    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any ReaderListTimer {
        let timer = Timer(due: now + seconds, action: action)
        timers.append(timer)
        return timer
    }

    func advance(_ seconds: TimeInterval) {
        let end = now + seconds
        while let next = timers.filter({ !$0.cancelled && $0.due <= end }).min(by: { $0.due < $1.due }) {
            now = next.due
            next.cancelled = true
            next.action()
        }
        timers.removeAll { $0.cancelled }
        now = end
    }
}

/// A per-test temp folder (removed by `close`) for parsed books and generated pictures.
final class ReaderTestFiles {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// A fixture of `e2e/books` through the real `ParseBookUseCase`, into this folder's `filesDir`.
    func parse(_ name: String) async throws -> Book {
        let environment = ParserEnvironment(
            filesDir: root.appendingPathComponent("files", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true))
        let parse = ParseBookUseCase(
            parsers: ParseBookUseCase.standardParsers(crashReporter: .none), environment: environment,
            crashReporter: .none)
        let url = fixture(name)
        guard case let .success(book) = try await parse(BookSource(file: url, fileName: name, key: name)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return book
    }

    /// A picture of `width` × `height` pixels in `type`, written to this folder: solid grey, or
    /// seeded noise (`noise`), whose pixel data does not compress away, so cutting the file cuts it.
    @discardableResult
    func picture(
        _ name: String, width: Int, height: Int, type: UTType = .png, orientation: Int? = nil, noise: Bool = false
    ) -> String {
        let url = root.appendingPathComponent(name)
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if noise {
            let pixels = context.data!.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
            var seed: UInt32 = 12_345
            for i in 0..<(context.bytesPerRow * height) {
                seed = seed &* 1_103_515_245 &+ 12_345
                pixels[i] = UInt8(truncatingIfNeeded: seed >> 16)
            }
        }
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return url.path
    }

    /// A file with `data` (a truncated picture, an SVG) in this folder.
    func file(_ name: String, _ data: Data) throws -> String {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url.path
    }

    func close() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// A book built in code: `chapters` of (title, paragraphs, pictures).
func makeBook(_ chapters: [(title: String, paragraphs: [String], images: [ChapterImage])]) -> Book {
    Book(
        title: "Test", author: "Tester",
        chapters: chapters.enumerated().map { i, c in
            Chapter(index: i, title: c.title, paragraphs: c.paragraphs, images: c.images)
        },
        filePath: "test-book")
}

/// `n` paragraphs of English prose, each a few sentences, numbered.
func prose(_ n: Int, chapter: Int = 0) -> [String] {
    (0..<n).map { i in
        "Paragraph \(chapter).\(i): the river ran slowly past the mill, and the miller's daughter watched "
            + "the water carry leaves toward the sea while the evening light turned the stones to gold."
    }
}

/// The generated book of the place tests: 40 chapters of 125 paragraphs (5,000), one to six
/// sentences each by a seeded pattern (heights far from and around the 160 pt estimate), and 50
/// pictures of different sizes written to `files`, at seeded anchors.
func generatedBook(files: ReaderTestFiles) -> Book {
    let sentence = "The river ran slowly past the mill while the miller's daughter watched the water carry leaves. "
    var seed: UInt32 = 7
    func next(_ n: UInt32) -> Int {
        seed = seed &* 1_103_515_245 &+ 12_345
        return Int((seed >> 16) % n)
    }
    var images: [[ChapterImage]] = Array(repeating: [], count: 40)
    for i in 0..<50 {
        let path = files.picture("g\(i).png", width: 200 + 7 * i, height: 120 + 11 * i)
        images[(i * 4) % 40].append(ChapterImage(anchorParagraph: next(125), path: path))
    }
    return makeBook((0..<40).map { c in
        let paragraphs = (0..<125).map { p in
            "\(c):\(p) " + String(repeating: sentence, count: 1 + next(6))
        }
        return (title: "Chapter \(c + 1)", paragraphs: paragraphs, images: images[c])
    })
}
