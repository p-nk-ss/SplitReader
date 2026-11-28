import UIKit

/// A collection view that reports every layout pass (after super has laid out).
final class LayoutReportingCollectionView: UICollectionView {
    var didLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }
}

/// One scrolling list of the book's rows.
final class Pane: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
    enum Role { case sideBySide, original, translation }

    let role: Role
    let book: Book
    let translations: Translations
    let collectionView: LayoutReportingCollectionView

    /// Called whenever the position at the top may have changed.
    var onPosition: ((Position) -> Void)?
    /// The translation pane's own top position (stacked layout; for `spike.position2`).
    var onPosition2: ((Position) -> Void)?
    var onLayout: (() -> Void)?
    var onScrollEnd: (() -> Void)?

    // The jump hold.
    private struct Hold {
        let target: Position
        let deadline: Date
        var follower: Bool { deadline == .distantFuture }
    }
    private var hold: Hold?
    /// Where the list came to rest (hold over, or a user scroll ended); kept until the next drag.
    private var rest: Position?
    private var applying = false
    private var laidOutSize: CGSize = .zero
    /// The last position seen at the current width (a width change re-anchors on it).
    private(set) var lastPosition: Position?

    init(role: Role, book: Book, translations: Translations) {
        self.role = role
        self.book = book
        self.translations = translations
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(160))
        let item = NSCollectionLayoutItem(layoutSize: size)
        let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
        let layout = UICollectionViewCompositionalLayout(section: NSCollectionLayoutSection(group: group))
        collectionView = LayoutReportingCollectionView(frame: .zero, collectionViewLayout: layout)
        super.init()
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.backgroundColor = .systemBackground
        collectionView.register(ParagraphCell.self, forCellWithReuseIdentifier: ParagraphCell.id)
        collectionView.register(MastheadCell.self, forCellWithReuseIdentifier: MastheadCell.id)
        collectionView.register(PictureCell.self, forCellWithReuseIdentifier: PictureCell.id)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.didLayout = { [weak self] in self?.layoutPassed() }
        if role != .translation { collectionView.accessibilityIdentifier = "spike.list" }
        translations.onArrive.append { [weak self] global in self?.translationArrived(global) }
    }

    // MARK: Data source

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { book.rows.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        switch book.rows[indexPath.item] {
        case .masthead(let c):
            let cell = cv.dequeueReusableCell(withReuseIdentifier: MastheadCell.id, for: indexPath) as! MastheadCell
            cell.configure(chapter: c)
            return cell
        case .picture(let g):
            let cell = cv.dequeueReusableCell(withReuseIdentifier: PictureCell.id, for: indexPath) as! PictureCell
            cell.configure(seed: g)
            return cell
        case .paragraph(let g):
            let cell = cv.dequeueReusableCell(withReuseIdentifier: ParagraphCell.id, for: indexPath) as! ParagraphCell
            configure(cell, g)
            return cell
        }
    }

    private func translationText(_ g: Int) -> NSAttributedString {
        if let t = translations.text(g) { return Typography.attributed(t) }
        return Typography.attributed("Translating…", placeholder: true)
    }

    private func configure(_ cell: ParagraphCell, _ g: Int) {
        let p = book.paragraphs[g]
        let id = "p.\(p.chapter).\(p.index)"
        switch role {
        case .sideBySide: cell.configure(left: Typography.attributed(p.text), right: translationText(g), id: id)
        case .original: cell.configure(left: Typography.attributed(p.text), right: nil, id: id)
        case .translation: cell.configure(left: translationText(g), right: nil, id: "t.\(p.chapter).\(p.index)")
        }
    }

    func collectionView(_ cv: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard role != .original, case .paragraph(let g) = book.rows[indexPath.item] else { return }
        translations.appeared(g)
        FrameMetrics.shared.firstRowShown()
    }

    private func translationArrived(_ g: Int) {
        guard role != .original else { return }
        let ip = IndexPath(item: book.rowOfParagraph[g], section: 0)
        guard let cell = collectionView.cellForItem(at: ip) as? ParagraphCell else { return }
        UIView.performWithoutAnimation {
            configure(cell, g)
            cell.invalidateIntrinsicContentSize()
            collectionView.layoutIfNeeded()
        }
        onLayout?()
    }

    // MARK: Position

    /// The first paragraph at least partly visible at the top; offset = viewport top − paragraph top.
    func currentPosition() -> Position? {
        let top = collectionView.contentOffset.y
        let visible = collectionView.indexPathsForVisibleItems.map(\.item).sorted()
        for row in visible {
            guard let a = collectionView.layoutAttributesForItem(at: IndexPath(item: row, section: 0)),
                  a.frame.maxY > top else { continue }
            guard let g = book.paragraphForRow(row),
                  let pa = collectionView.layoutAttributesForItem(at: IndexPath(item: book.rowOfParagraph[g], section: 0))
            else { continue }
            let p = book.paragraphs[g]
            return Position(chapter: p.chapter, paragraph: p.index, offset: top - pa.frame.minY)
        }
        return nil
    }

    /// Content offset that puts `p` at the top, clamped to the scrollable range.
    private func offset(for p: Position) -> CGFloat? {
        let row = book.rowOfParagraph[book.global(chapter: p.chapter, paragraph: p.paragraph)]
        guard let a = collectionView.layoutAttributesForItem(at: IndexPath(item: row, section: 0)) else { return nil }
        let maxY = max(0, collectionView.contentSize.height - collectionView.bounds.height)
        return min(max(0, a.frame.minY + p.offset), maxY)
    }

    private func setOffset(_ y: CGFloat) {
        guard abs(collectionView.contentOffset.y - y) > 0.25 else { return }
        applying = true
        UIView.performWithoutAnimation { collectionView.contentOffset.y = y }
        applying = false
    }

    // MARK: Jump + hold

    static let holdSeconds: TimeInterval = 10
    /// `-noRestAnchor` turns the rest anchor off (seen-failing runs only).
    static var restAnchorEnabled = true

    /// Scrolls to `p` and keeps re-anchoring on it for up to 10 s while row heights change; the
    /// first user drag ends it.
    func jump(to p: Position) {
        hold = Hold(target: p, deadline: Date().addingTimeInterval(Pane.holdSeconds))
        rest = nil
        // A far jump lands on estimated heights; the cells there size themselves on the first pass,
        // which moves the target. A few synchronous passes settle what is on screen now.
        for i in 0..<6 {
            collectionView.layoutIfNeeded()
            guard let y = offset(for: p) else { break }
            HoldStats.shared.jumpPass(i, from: collectionView.contentOffset.y, to: y)
            if abs(collectionView.contentOffset.y - y) <= 0.25 { break }
            setOffset(y)
        }
        lastPosition = p
        onPosition?(p)
    }

    /// Follows another pane (stacked layout): no deadline, re-applied on every pass.
    func follow(_ p: Position) {
        hold = Hold(target: p, deadline: .distantFuture)
        collectionView.layoutIfNeeded()
        if let y = offset(for: p) { setOffset(y) }
    }

    /// A jump's hold is running (not the stacked follower).
    var isHolding: Bool {
        guard let h = hold, !h.follower else { return false }
        return Date() <= h.deadline
    }

    private func layoutPassed() {
        let size = collectionView.bounds.size
        if size != laidOutSize {
            let resize = laidOutSize != .zero
            laidOutSize = size
            if resize, role != .translation, let p = lastPosition {
                // Rotation, or the bars taking/giving back height: UICollectionView does not keep
                // the first visible row (showing the bars moved 25:60:37 to 25:59:197), so hold
                // the paragraph we were on.
                jump(to: p)
                onLayout?()
                return
            }
        }
        if let h = hold {
            // Not `|| movedByOthers(h)`: UICollectionView itself moves contentOffset (~28 pt here)
            // while cells self-size, so an offset the hold did not set is not a user scroll on iOS.
            if Date() > h.deadline {
                hold = nil
                if !h.follower { rest = h.target }
            } else if !applying, let y = offset(for: h.target) {
                if abs(collectionView.contentOffset.y - y) > 0.25 { HoldStats.shared.fix(from: collectionView.contentOffset.y, to: y) }
                setOffset(y)   // the re-anchoring loop
            }
        }
        // The rest anchor: while nobody touches the list, keep the reader's place. Without it, a row
        // straddling the top that grows (its translation arriving) moved 25:60:37 to 25:60:65:
        // UIKit shifts contentOffset when a row that starts above the top changes height.
        if Pane.restAnchorEnabled, hold == nil, let r = rest, !applying, !collectionView.isTracking, !collectionView.isDragging,
           !collectionView.isDecelerating, let y = offset(for: r), abs(collectionView.contentOffset.y - y) > 0.25 {
            HoldStats.shared.restFix(from: collectionView.contentOffset.y, to: y)
            setOffset(y)
        }
        reportPosition()
        onLayout?()
    }

    private func reportPosition() {
        guard collectionView.bounds.size == laidOutSize, let p = currentPosition() else { return }
        if role == .translation { onPosition2?(p); return }
        lastPosition = p
        onPosition?(p)
    }

    // MARK: Scrolling

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        hold = nil
        rest = nil
    }

    /// The list came to rest after the user scrolled: anchor on where it stopped.
    private func cameToRest() {
        if role != .translation { rest = currentPosition() }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        reportPosition()
        FrameMetrics.shared.scrolling = scrollView.isDragging || scrollView.isDecelerating
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { cameToRest(); onScrollEnd?() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        FrameMetrics.shared.scrolling = false
        cameToRest()
        onScrollEnd?()
    }

    /// Global paragraph indices of the paragraph rows on screen.
    func visibleParagraphs() -> [Int] {
        let bounds = collectionView.bounds
        return collectionView.indexPathsForVisibleItems.compactMap { ip in
            guard case .paragraph(let g) = book.rows[ip.item],
                  let a = collectionView.layoutAttributesForItem(at: ip), a.frame.intersects(bounds) else { return nil }
            return g
        }
    }
}
