import MirrolitCore
import UIKit

/// The reader's list (FINDINGS "Decision"): one `UICollectionView` of the book's rows — chapter
/// mastheads, TextKit paragraphs (one column, or two with the translation beside the original),
/// pictures and the end padding — each row sizing itself for the width offered, drawn in the
/// appearance's palette. The list fills the reader's
/// safe area, so the viewport's top is the content offset. A tap anywhere on it calls `onTap` once.
/// Where the list is (jumps, holding a place, the end of the book) is `ReaderListController+Jump`.
@MainActor
final class ReaderListController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, ReaderPlaceReporting {
    static let endPadding: CGFloat = 48
    static let estimatedRowHeight: CGFloat = 160

    private(set) var content: ReaderContent
    private(set) var appearance: ReadingAppearance
    /// What the translation column draws (`.off`: one column).
    private(set) var translation: TranslationSnapshot
    /// The book's language code (`OriginalLanguage.code`: also a language the translators lack, such
    /// as "fi"): the originals' hyphenation language and the side of the original
    /// column (a right-to-left book puts it on the right). nil: none known.
    private(set) var sourceLanguage: String?
    var onTap: (() -> Void)?
    /// The first and last paragraph at least partly on screen, 120 ms after they last changed and
    /// once after each jump (`ReaderListController+VisibleRange`).
    var onVisibleRange: ((ReadingPosition, ReadingPosition) -> Void)?
    /// "Download and translate" was tapped for a paragraph in this language.
    var onDownload: ((Language) -> Void)?
    /// The divider's grip was let go, or stepped by VoiceOver, at this split ratio (once each).
    var onSplitRatio: ((Float) -> Void)?
    /// The reader's bars are up: the divider's grip is drawn prominent.
    var barsVisible = true { didSet { divider?.barsVisible = barsVisible } }
    /// Test hook: Reduce Motion as the list reads it (nil: the system's setting).
    var reduceMotionOverride: Bool?
    /// How many times the divider asked which rows are under its band (tests).
    var coverChecks = 0
    /// How many times every row was reloaded to keep the place (tests).
    private(set) var reloads = 0
    /// The Reading position at the top, 300 ms after it last changed (`ReaderListController+Jump`).
    var onPositionChanged: ((ReadingPosition) -> Void)?
    /// True on entering the end-of-book state, false on leaving it.
    var onBookEndChanged: ((Bool) -> Void)?
    /// A long press began on the original's character at this UTF-16 offset (`+Selection`).
    var onWordPressed: ((_ chapter: Int, _ paragraph: Int, _ utf16Offset: Int) -> Void)?
    /// A long press on a word reports it; false: a long press does nothing.
    var wordHighlightEnabled = true
    /// Finds the pressed word in a Chinese or Japanese paragraph (`SelectionText.word(in:at:language:tokenizer:)`,
    /// as the model's `wordTokenizer` does); tests put a scripted one here.
    var wordTokenizer: any WordTokenizer = SystemWordTokenizer()
    /// The selection drawn; written by `setSelection` (`+Selection`), and dropped with the old book
    /// when another one is shown (`update(content:appearance:)`).
    var selected: ListSelection?
    /// The list's one long press (`+Selection`), on the collection view.
    let longPressRecognizer = UILongPressGestureRecognizer()
    /// Test hook: called in place of the light haptic tap of a long press on a word.
    var selectionHaptic: (() -> Void)?
    /// The long press selected a word and holds the row queue until it ends (`+Selection`).
    var longPressHolds = false
    /// The selection's handles' one drag recognizer (`+Selection`), on the collection view.
    let handleRecognizer: UIPanGestureRecognizer = HandleDragRecognizer()
    /// A handle was dragged: the selection's ends after snapping (UTF-16), once per change (`+Selection`).
    var onSelectionDrag: ((_ start: Int, _ end: Int) -> Void)?
    /// A handle drag ended: released or cancelled — always, once per drag (`+Selection`).
    var onSelectionDragEnd: (() -> Void)?
    /// The handle drag under way, nil when none; while set it holds the row queue (`+Selection`).
    var handleDrag: HandleDrag?

    private(set) var collectionView: ReaderCollectionView!
    /// The grip between the columns, over the list (`SplitDivider`).
    private(set) var divider: SplitDivider!
    /// The list's one tap recognizer: no row has its own, so a tap anywhere toggles once.
    let tapRecognizer = UITapGestureRecognizer()
    /// The reader's chrome over the list (the bars, the banners, the word bubble) in window
    /// coordinates, from `ReaderList`, handed to the collection view, whose hit test finds nothing
    /// under it (`ReaderCollectionView.hitTest`).
    var chromeFrames: [CGRect] = [] {
        didSet { if isViewLoaded { collectionView.chromeFrames = chromeFrames } }
    }
    let pictures: PictureSizes
    /// Measured paragraph and masthead heights for the current layout style.
    let heights = RowHeights()
    private var heightStyle: HeightStyle
    /// The list size the rows were last laid out for; a different one re-jumps to the place.
    private(set) var laidOutSize: CGSize = .zero
    /// The time source of the hold's deadline, of the reports' debounces and of the row queue's retry.
    let clock: any ReaderListClock
    /// Where the list is and how it writes its offset: the place decided, the jump's hold, the row
    /// queue, the last place seen (`+Jump`).
    var place = ReaderListPlace()
    /// What the list reports outward — the position, the visible range, the end of the book — from
    /// the observations `+Jump` makes (`ReaderListReports`).
    let reports: ReaderListReports

    /// Everything a cached height depends on besides the row, the width and what the row's own
    /// translation column draws (the cells' `heightVariant`).
    private struct HeightStyle: Equatable {
        var appearance: ReadingAppearance
        var sourceLanguage: String?
        var book: String
        var contentSize: UIContentSizeCategory?
        /// The columns' layout: shown, their ratio, the translation's language.
        var shown: Bool
        var splitRatio: Float
        var target: Language?
        /// The screen's points per pixel: the columns sit on its pixels.
        var displayScale: CGFloat

        init(
            _ content: ReaderContent, _ appearance: ReadingAppearance, _ translation: TranslationSnapshot,
            _ sourceLanguage: String?, _ contentSize: UIContentSizeCategory?, _ displayScale: CGFloat = 0
        ) {
            self.displayScale = displayScale
            var a = appearance
            a.theme = .PAPER  // colours never change a height
            a.showIllustrations = false  // rows are keyed by what they show, not by their index
            // The list draws the columns the snapshot says (`shown`, `splitRatio` below).
            a.showTranslation = ReadingDefaults.SHOW_TRANSLATION
            a.splitRatio = ReadingDefaults.SPLIT_RATIO
            self.appearance = a
            self.sourceLanguage = sourceLanguage
            book = content.book.filePath
            self.contentSize = contentSize
            shown = translation.shown
            splitRatio = translation.shown ? translation.splitRatio : ReadingDefaults.SPLIT_RATIO
            target = translation.shown ? translation.target : nil
        }
    }

    init(
        content: ReaderContent, appearance: ReadingAppearance, translation: TranslationSnapshot = .off,
        sourceLanguage: String? = nil, pictures: PictureSizes = PictureSizes(),
        clock: any ReaderListClock = SystemReaderListClock()
    ) {
        self.content = content
        self.appearance = appearance
        self.translation = translation
        self.sourceLanguage = sourceLanguage
        self.pictures = pictures
        self.clock = clock
        reports = ReaderListReports(clock: clock)
        heightStyle = HeightStyle(content, appearance, translation, sourceLanguage, nil)
        super.init(nibName: nil, bundle: nil)
        // The owner's callbacks are read when a report is made (`ReaderList` sets them on every update).
        reports.onPosition = { [weak self] in self?.onPositionChanged?($0) }
        reports.onRange = { [weak self] in self?.onVisibleRange?($0.first, $0.last) }
        reports.onBookEnd = { [weak self] in self?.onBookEndChanged?($0) }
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
        list.chromeFrames = chromeFrames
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
            for case let cell as ParagraphCell in list.visibleCells { cell.updateBands() }
            self?.dividerFollow()
            self?.listDidLayout()
        }
        collectionView = list
        // The divider lies over the list, takes no touch, and adds its drag to the list's recognizers.
        let divider = SplitDivider()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.barsVisible = barsVisible
        divider.onCommit = { [weak self] ratio in self?.onSplitRatio?(ratio) }
        view.addSubview(divider)
        NSLayoutConstraint.activate([
            divider.topAnchor.constraint(equalTo: list.topAnchor),
            divider.bottomAnchor.constraint(equalTo: list.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: list.trailingAnchor),
        ])
        divider.listPan = list.panGestureRecognizer
        divider.clock = clock
        list.addGestureRecognizer(divider.dragRecognizer)
        self.divider = divider
        installLongPress()
        installHandleDrag()
        heightStyle = currentHeightStyle()
        // Dynamic Type changes the chrome fonts; another display scale moves the columns to its pixels.
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitDisplayScale.self]) { (controller: Self, _) in
            controller.restyle(before: controller.placeBeforeChange())
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(reduceMotionChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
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
        if !sameBook {
            forgetPlace()
            selected = nil  // the old book's paragraph; the reload below draws the cells without it
        }
        let before = isViewLoaded ? placeBeforeChange() : nil
        let sameRows = sameBook && content.index.rows == self.content.index.rows
        if !sameRows { dropWaitingRows() }  // their indices name other rows now
        self.content = content
        self.appearance = appearance
        guard isViewLoaded else { return }
        restyle(rowsChanged: !sameRows, before: before)
    }

    /// Shows `translation`. A change of the columns' layout (shown, their ratio, the translation's
    /// language) re-lays every row out and keeps the place, as an appearance change does. Otherwise
    /// only the rows whose translation column draws something else are configured again, through
    /// `rowsChanged`: the text on top stays where it is, nothing jumps. No full comparison of the two
    /// snapshots is made: the diff walks only the chapters whose arrays are not the same storage.
    func update(translation: TranslationSnapshot) {
        update(translation: translation, sourceLanguage: sourceLanguage)
    }

    /// `update(translation:)` and `update(sourceLanguage:)` at once: when both change the layout,
    /// one re-layout and one re-jump.
    func update(translation: TranslationSnapshot, sourceLanguage: String?) {
        defer {
            if isViewLoaded {
                divider.translationUpdated()
                dividerFollow()
            }
        }
        let old = self.translation
        let layoutChanged = translation.shown != old.shown
            || (translation.shown && (translation.splitRatio != old.splitRatio || translation.target != old.target))
            || sourceLanguage != self.sourceLanguage
        guard isViewLoaded, !layoutChanged else {
            let before = isViewLoaded ? placeBeforeChange() : nil
            self.translation = translation
            self.sourceLanguage = sourceLanguage
            if isViewLoaded, layoutChanged { restyle(before: before) }
            return
        }
        guard translation.shown else {
            self.translation = translation  // nothing of it is drawn
            return
        }
        let book = content.book
        let changed = translation.changedParagraphs(from: old) { chapter, paragraph in
            guard book.chapters.indices.contains(chapter),
                  book.chapters[chapter].paragraphs.indices.contains(paragraph) else { return nil }
            return book.chapters[chapter].paragraphs[paragraph]
        }
        self.translation = translation  // the data first: `rowsChanged` configures from it
        let index = content.index
        rowsChanged(changed.compactMap { chapter, paragraph -> Int? in
            let item = index.itemIndexOf(chapter: chapter, paragraph: paragraph)
            guard index.rows.indices.contains(item),
                  index.rows[item] == .paragraph(chapter: chapter, paragraph: paragraph) else { return nil }
            return item
        })
    }

    /// The book's language changed (detected or corrected): the originals' hyphenation and the
    /// columns' sides follow, the place kept.
    func update(sourceLanguage: String?) {
        update(translation: translation, sourceLanguage: sourceLanguage)
    }

    private func currentHeightStyle() -> HeightStyle {
        HeightStyle(
            content, appearance, translation, sourceLanguage, traitCollection.preferredContentSizeCategory,
            traitCollection.displayScale)
    }

    private func restyle(rowsChanged: Bool = false, before: ReaderJump?) {
        let style = currentHeightStyle()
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
        // A selection gesture counts as a finger on the list and would end the jump's hold at once:
        // a handle drag ends here, as cancelled (the rows it reads are re-laid anyway); a held long
        // press stops holding (`+Selection`).
        cancelHandleDrag()
        releaseLongPressHold()
        reloads += 1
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
        dividerFollow()
    }

    /// Reduce Motion was switched: the placeholders on screen start or stop their sweep. Nothing a
    /// row's height depends on changes, so no row is configured again; cells made later read it.
    @objc func reduceMotionChanged() {
        for case let cell as ParagraphCell in collectionView.visibleCells {
            cell.placeholder.setMotionAllowed(!reduceMotion)
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let cell = cell as? ParagraphCell else { return }
        cell.placeholder.setShimmerRunning(true)
        applySelection(to: cell, item: indexPath.item, always: false)  // a cell made ahead of a change
    }

    func collectionView(
        _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath
    ) {
        (cell as? ParagraphCell)?.placeholder.setShimmerRunning(false)
    }

    /// A tap recognizer (a discrete gesture) calls its action once, when the tap is recognized.
    @objc func tapped(_ recognizer: UITapGestureRecognizer) {
        tapped(at: recognizer.location(in: collectionView))
    }

    /// A tap at `point` (the collection view's coordinates). A tap on a selection's handle is the
    /// handle's (`+Selection`; its recognizer has already prevented this one): it does not reach
    /// `onTap`, so the popup stays.
    func tapped(at point: CGPoint) {
        flushQueuedRows()  // rows that changed while the finger was down
        guard !handleReceives(at: point) else { return }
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
            let original = content.book.chapters[chapter].paragraphs[paragraph]
            let input = ParagraphStyleInput(
                appearance: appearance, palette: appearance.theme, language: sourceLanguage)
            cell.onDownload = { [weak self] language in self?.onDownload?(language) }
            cell.configure(
                text: ParagraphLayout.attributed(original, input),
                margin: margin, spacing: ParagraphLayout.bottomSpacing(appearance),
                chapter: chapter, paragraph: paragraph,
                translation: translationDrawing(chapter, paragraph, original: original))
            applySelection(to: cell, item: indexPath.item, always: true)  // in this palette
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

    /// What paragraph `paragraph` of `chapter`'s translation column draws now; nil for one column.
    private func translationDrawing(_ chapter: Int, _ paragraph: Int, original: String) -> TranslationDrawing? {
        guard let column = translation.column(chapter, paragraph, original: original) else { return nil }
        let target = translation.target
        let content: TranslationDrawing.Content
        var language = target?.code
        switch column {
        case .placeholder:
            content = .placeholder(TranslationPlaceholderView.Metrics(appearance))
        case let .text(text, note, download):
            // A paragraph shown as it is (`original`, `needsModel`) is in its own language.
            switch note {
            case let .original(code)?: language = code
            case let .needsModel(own, _)?: language = own.code
            case .translatedFrom?, nil: break
            }
            let input = ParagraphStyleInput(appearance: appearance, palette: appearance.theme, language: language)
            content = .text(
                ParagraphLayout.attributed(text, input, ink: .translation),
                note: note.map {
                    ParagraphNoteView.Drawing(
                        note: $0, target: target, download: download, palette: palette, traits: traitCollection,
                        rightToLeft: ParagraphLayout.writingDirection(of: text) == .rightToLeft)
                })
        }
        return TranslationDrawing(
            ratio: CGFloat(translation.splitRatio), originalOnRight: Self.isRightToLeft(sourceLanguage),
            content: content, language: language, palette: palette, reduceMotion: reduceMotion,
            scale: traitCollection.displayScale > 0 ? traitCollection.displayScale : 1)
    }

    /// Whether the system's Reduce Motion is on (or the test hook's value).
    var reduceMotion: Bool {
        reduceMotionOverride ?? UIAccessibility.isReduceMotionEnabled
    }

    /// A language written right to left: the book's original column is then on the right.
    static func isRightToLeft(_ language: String?) -> Bool {
        guard let language else { return false }
        return Locale.Language(identifier: language).characterDirection == .rightToLeft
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

    /// The reader's chrome over the list, in window coordinates (`ReaderListController.chromeFrames`).
    var chromeFrames: [CGRect] = []

    /// Nothing of the list — its text, a note's button, its recognizers (the tap, the long press,
    /// the handles', the divider's grip, the scroll) — takes a touch under the reader's chrome. On
    /// the iPad simulator UIKit's hit test went through the SwiftUI chrome (the top bar, the footer)
    /// to the list's text view (Plan 2D Task 8): a press on the footer selected a word hidden under
    /// it. With no view here the touch goes to the chrome's own host, as on the iPhone.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if underChrome(point) { return nil }
        return super.hitTest(point, with: event)
    }

    /// Whether `point` (this view's coordinates) lies under the reader's chrome.
    func underChrome(_ point: CGPoint) -> Bool {
        guard !chromeFrames.isEmpty else { return false }
        let p = convert(point, to: nil)
        return chromeFrames.contains { $0.contains(p) }
    }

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
