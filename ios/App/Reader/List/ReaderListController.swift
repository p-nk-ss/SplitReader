import MirrolitCore
import UIKit

/// The reader's list (FINDINGS "Decision"): one `UICollectionView` of the book's rows — chapter
/// mastheads, TextKit paragraphs, pictures and the end padding — in one column, each row sizing
/// itself for the width offered, drawn in the appearance's palette. The list fills the reader's
/// safe area, so the viewport's top is the content offset. A tap anywhere on it calls `onTap` once.
/// Where the list is (jumps, holding a place, the end of the book) is `ReaderListController+Jump`.
@MainActor
final class ReaderListController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    static let endPadding: CGFloat = 48
    static let estimatedRowHeight: CGFloat = 160

    private(set) var content: ReaderContent
    private(set) var appearance: ReadingAppearance
    var onTap: (() -> Void)?
    /// The Reading position at the top, 300 ms after it last changed (`ReaderListController+Jump`).
    var onPositionChanged: ((ReadingPosition) -> Void)?
    /// True on entering the end-of-book state, false on leaving it.
    var onBookEndChanged: ((Bool) -> Void)?

    private(set) var collectionView: ReaderCollectionView!
    /// The list's one tap recognizer: no row has its own, so a tap anywhere toggles once.
    let tapRecognizer = UITapGestureRecognizer()
    let pictures: PictureSizes
    /// Measured paragraph and masthead heights for the current layout style.
    let heights = RowHeights()
    private var heightStyle: HeightStyle
    /// The list size the rows were last laid out for; a different one re-jumps to the place.
    private(set) var laidOutSize: CGSize = .zero
    /// The time source of the hold's deadline and of the position reports' debounce.
    let clock: any ReaderListClock
    /// Where the list is: the jump's hold, the reports, the end of book (`+Jump`).
    var place = ReaderListPlace()

    /// Everything a cached height depends on besides the row and the width.
    private struct HeightStyle: Equatable {
        var appearance: ReadingAppearance
        var language: String?
        var book: String
        var contentSize: UIContentSizeCategory?

        init(_ content: ReaderContent, _ appearance: ReadingAppearance, _ contentSize: UIContentSizeCategory?) {
            var a = appearance
            a.theme = .PAPER  // colours never change a height
            a.showIllustrations = false  // rows are keyed by what they show, not by their index
            self.appearance = a
            language = content.hyphenationLanguage
            book = content.book.filePath
            self.contentSize = contentSize
        }
    }

    init(
        content: ReaderContent, appearance: ReadingAppearance, pictures: PictureSizes = PictureSizes(),
        clock: any ReaderListClock = SystemReaderListClock()
    ) {
        self.content = content
        self.appearance = appearance
        self.pictures = pictures
        self.clock = clock
        heightStyle = HeightStyle(content, appearance, nil)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var palette: ReaderPalette { ReaderPalette.of(appearance.theme) }

    override func viewDidLoad() {
        super.viewDidLoad()
        let size = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1), heightDimension: .estimated(Self.estimatedRowHeight))
        let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
        let layout = ReaderListLayout(section: NSCollectionLayoutSection(group: group))
        // A row measured above or across the top edge keeps the text below it still — except while
        // a jump places the list (the hold corrects that itself) or `rowsChanged` keeps the row on
        // top (it restores that row's place itself).
        layout.compensates = { [weak self] in
            guard let self else { return false }
            return !place.jumping && !place.anchoring && !isHolding
        }
        let list = ReaderCollectionView(frame: .zero, collectionViewLayout: layout)
        list.contentInsetAdjustmentBehavior = .never
        list.showsVerticalScrollIndicator = false
        list.showsHorizontalScrollIndicator = false
        list.scrollsToTop = false
        list.allowsSelection = false
        list.register(ParagraphCell.self, forCellWithReuseIdentifier: ParagraphCell.reuseIdentifier)
        list.register(MastheadCell.self, forCellWithReuseIdentifier: MastheadCell.reuseIdentifier)
        list.register(IllustrationCell.self, forCellWithReuseIdentifier: IllustrationCell.reuseIdentifier)
        list.register(EndPaddingCell.self, forCellWithReuseIdentifier: EndPaddingCell.reuseIdentifier)
        list.dataSource = self
        list.delegate = self
        tapRecognizer.addTarget(self, action: #selector(tapped(_:)))
        list.addGestureRecognizer(tapRecognizer)
        list.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(list)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: safe.topAnchor),
            list.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
        ])
        // After every layout pass of the list — any change of its bounds, by a scroll or by code —
        // the tall paragraphs on screen make their visible bands exist before the next display, then
        // a running hold re-applies its target and the place is read.
        list.touchesFinished = { [weak self] in self?.touchesEnded() }
        list.didLayout = { [weak self, unowned list] in
            for case let cell as ParagraphCell in list.visibleCells { cell.textBlock.updateBands() }
            self?.listDidLayout()
        }
        collectionView = list
        heightStyle = HeightStyle(content, appearance, traitCollection.preferredContentSizeCategory)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.restyle(before: controller.placeBeforeChange())
        }
        applyColors()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // A new size (rotation, split view, the safe area) changes the widths and the picture cap:
        // the rows are asked their heights again, and the list goes back to the place it showed
        // before — read from the last pass at the old size, while those frames were still there.
        let size = collectionView.bounds.size
        guard size != laidOutSize else { return }
        let resized = laidOutSize != .zero
        let before = resized ? placeBeforeChange() : nil
        laidOutSize = size
        if resized {
            reloadKeepingPlace(before)
        } else {
            performDeferredJump()
        }
    }

    /// Shows `content` in `appearance`: rows, heights and colours follow the new values. A change
    /// of the rows or of any height keeps the place (a jump to the position shown before); a change
    /// of colours only recolours the rows in place; another book starts unplaced.
    func update(content: ReaderContent, appearance: ReadingAppearance) {
        let sameBook = content.book.filePath == self.content.book.filePath
        if !sameBook { forgetPlace() }
        let before = isViewLoaded ? placeBeforeChange() : nil
        let sameRows = sameBook && content.index.rows == self.content.index.rows
        if !sameRows { dropWaitingRows() }  // their indices name other rows now
        self.content = content
        self.appearance = appearance
        guard isViewLoaded else { return }
        restyle(rowsChanged: !sameRows, before: before)
    }

    private func restyle(rowsChanged: Bool = false, before: ReaderJump?) {
        let style = HeightStyle(content, appearance, traitCollection.preferredContentSizeCategory)
        let heightsChanged = style != heightStyle
        if heightsChanged {
            heights.removeAll()
            heightStyle = style
        }
        applyColors()
        if rowsChanged || heightsChanged {
            reloadKeepingPlace(before)
        } else {
            recolourRows()
        }
    }

    /// Reloads every row; a placed list then jumps back to `before` with a fresh hold.
    private func reloadKeepingPlace(_ before: ReaderJump?) {
        collectionView.reloadData()
        if let before { jump(before) }
    }

    /// The rows on screen and those prepared around them take the new colours in place: no row is
    /// reloaded, so none returns to its estimate and no picture is decoded again.
    /// Rows still waiting for a scroll to end (`rowsChanged`) are left to that path: re-configured
    /// here they would change height without the place being kept.
    private func recolourRows() {
        flushQueuedRows()
        let visible = collectionView.indexPathsForVisibleItems.map(\.item)
        guard let first = visible.min(), let last = visible.max() else { return }
        let count = content.index.rows.count
        let waiting = waitingRows
        let around = (max(0, first - Self.recolourMargin)...min(count - 1, last + Self.recolourMargin))
            .filter { !waiting.contains($0) }
        UIView.performWithoutAnimation {
            collectionView.reconfigureItems(at: around.map { IndexPath(item: $0, section: 0) })
        }
    }

    /// Rows on each side of the visible ones recoloured with them (cells prepared ahead of display).
    private static let recolourMargin = 8

    private func applyColors() {
        view.backgroundColor = palette.bg
        collectionView.backgroundColor = palette.bg
    }

    /// A tap recognizer (a discrete gesture) calls its action once, when the tap is recognized.
    @objc func tapped(_ recognizer: UITapGestureRecognizer) {
        flushQueuedRows()  // rows that changed while the finger was down
        onTap?()
    }

    // MARK: Test hooks

    /// Test hook: a cell for `indexPath` in place of the row's own (nil: the row's own cell).
    var cellOverride: ((UICollectionView, IndexPath) -> UICollectionViewCell?)?

    /// The row's frame in the list's content, nil when the list has no such row.
    func frame(of row: Int) -> CGRect? {
        guard row >= 0, row < content.index.rows.count else { return nil }
        return collectionView.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame
    }

    /// The rows with a cell on screen, in order.
    var visibleRows: [Int] {
        collectionView.indexPathsForVisibleItems.map(\.item).sorted()
    }

    /// The reading height pictures are capped by: the safe area the list fills.
    var readingHeight: CGFloat {
        collectionView.bounds.height
    }

    // MARK: Data source

    func numberOfSections(in collectionView: UICollectionView) -> Int { 1 }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        content.index.rows.count
    }

    func collectionView(
        _ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        if let cell = cellOverride?(collectionView, indexPath) { return cell }
        let row = content.index.rows[indexPath.item]
        let margin = CGFloat(appearance.horizontalMargin)
        switch row {
        case let .masthead(chapter):
            let cell = dequeue(MastheadCell.self, MastheadCell.reuseIdentifier, indexPath)
            cell.bind(row, heights: heights)
            cell.configure(
                chapter: chapter, title: content.book.chapters[chapter].title, margin: margin, palette: palette)
            return cell
        case let .paragraph(chapter, paragraph):
            let cell = dequeue(ParagraphCell.self, ParagraphCell.reuseIdentifier, indexPath)
            cell.bind(row, heights: heights)
            let input = ParagraphStyleInput(
                appearance: appearance, palette: appearance.theme, language: content.hyphenationLanguage)
            cell.configure(
                text: ParagraphLayout.attributed(content.book.chapters[chapter].paragraphs[paragraph], input),
                margin: margin, spacing: ParagraphLayout.bottomSpacing(appearance),
                chapter: chapter, paragraph: paragraph)
            return cell
        case let .image(chapter, image):
            let cell = dequeue(IllustrationCell.self, IllustrationCell.reuseIdentifier, indexPath)
            cell.bind(row, heights: nil)  // the cap follows the reading height: never cached
            let path = content.book.chapters[chapter].images[image].path
            let pictures = pictures
            cell.configure(
                path: path, pixels: content.pictureSizes[path] ?? PixelSize(width: 0, height: 0), margin: margin,
                maxHeight: CGFloat(illustrationMaxHeight(readingHeight: Double(readingHeight))),
                load: { path, box, scale in await pictures.image(at: path, fitting: box, scale: scale) })
            return cell
        case .endPadding:
            let cell = dequeue(EndPaddingCell.self, EndPaddingCell.reuseIdentifier, indexPath)
            cell.bind(row, heights: nil)
            return cell
        }
    }

    private func dequeue<Cell: UICollectionViewCell>(_: Cell.Type, _ id: String, _ indexPath: IndexPath) -> Cell {
        collectionView.dequeueReusableCell(withReuseIdentifier: id, for: indexPath) as! Cell
    }
}

/// The empty space after the book's last row (Android `end_padding`, BookItems.kt:140).
final class EndPaddingCell: ReaderRowCell {
    static let reuseIdentifier = "endPadding"

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "end_padding"
    }

    override func measure(width: CGFloat) -> CGFloat { ReaderListController.endPadding }
}

/// The reader's collection view: reports each layout pass, after the cells are placed.
final class ReaderCollectionView: UICollectionView {
    var didLayout: (() -> Void)?
    /// Inside UIKit's own layout pass, or inside an invalidation of the layout (UIKit also sizes
    /// cells outside the pass — seen: from the focus system's `preferredFocusedView` — and applies
    /// its offset adjustment there): an offset change seen then is UIKit's, not a scroll.
    private(set) var isLayingOut = false

    /// Runs `body` as part of UIKit's layout (`isLayingOut`).
    func asLayout(_ body: () -> Void) {
        let was = isLayingOut
        isLayingOut = true
        body()
        isLayingOut = was
    }

    /// Test hook: runs inside the layout pass, where UIKit makes its own offset moves.
    var insideLayoutPass: (() -> Void)?
    /// A touch on the list ended or was cancelled (a finger resting without a drag sends no scroll
    /// callback when it lifts).
    var touchesFinished: (() -> Void)?

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        touchesFinished?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        touchesFinished?()
    }

    override func layoutSubviews() {
        asLayout {
            super.layoutSubviews()
            insideLayoutPass?()
            (collectionViewLayout as? ReaderListLayout)?.layoutPassEnded()
        }
        didLayout?()
    }
}
