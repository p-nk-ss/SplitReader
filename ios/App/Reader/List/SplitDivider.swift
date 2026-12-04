import MirrolitCore
import UIKit

/// Android `DividerDragMath` (the side-by-side divider; the stacked one comes with the stacked
/// layout): a horizontal drag delta over the list's width, as a new split ratio clamped to
/// `ReadingDefaults.SPLIT_RATIO_RANGE` — the range `ReadingAppearance.sanitized()` applies again on
/// write, so the grip and the stored value cannot drift.
enum DividerDragMath {
    static func newRatio(_ current: Float, _ deltaPx: Float, _ paneWidthPx: Float) -> Float {
        clamped(current, deltaPx, paneWidthPx, ReadingDefaults.SPLIT_RATIO_RANGE)
    }

    private static func clamped(_ current: Float, _ delta: Float, _ extent: Float, _ range: ClosedRange<Float>) -> Float {
        if extent <= 0 { return current }
        return min(max(current + delta / extent, range.lowerBound), range.upperBound)
    }
}

/// The divider grip over the two columns (Android `DividerHandle`, ReaderPane.kt:548-652): a 24 pt
/// wide, full-height strip centred on the rows' rule, with a 4 × 32 pt grip (radius 2, `ink3`) in
/// its middle. The overlay takes no touch itself:
/// - its `dragRecognizer` is added to the list and begins only for a movement that starts on the
///   strip and is more horizontal than vertical; the list's own pan yields to exactly that movement
///   (`ReaderCollectionView.panYields`), so a vertical movement on the strip scrolls the list as
///   anywhere else (the content offset keeps its one writer);
/// - a tap on the strip reaches the list, whose one tap recognizer toggles the bars once.
///
/// While the grip is dragged only a preview moves (controller ruling R5): a 1 pt line on a device
/// pixel where the rule will be, and the grip with it; the rows stay as they are. On release the
/// ratio is committed once (`onCommit`); the grip stays there until the list's ratio changes. A
/// cancelled drag commits nothing. VoiceOver: an adjustable "Split position", steps of 0.05.
@MainActor
final class SplitDivider: UIView, UIGestureRecognizerDelegate {
    /// `DividerHandle`'s strip width, grip size and corner.
    static let stripWidth: CGFloat = 24
    static let gripSize = CGSize(width: 4, height: 32)
    /// Alphas: hidden, at rest, prominent (bars up or dragging).
    static let hiddenAlpha: CGFloat = 0
    static let restAlpha: CGFloat = 0.25
    static let prominentAlpha: CGFloat = 0.9
    /// Half the band at mid-height where a full-width row hides the grip.
    static let coverBand: CGFloat = 24
    /// One VoiceOver step.
    static let accessibilityStep: Float = 0.05
    static let alphaSeconds: TimeInterval = 0.2

    /// The strip: the accessibility element and where a drag must start.
    let strip = Strip()
    let grip = UIView()
    /// Where the rule will be while the grip is dragged (or until the rows follow a release).
    let previewLine = UIView()
    let dragRecognizer = UIPanGestureRecognizer()

    /// Called once per release of a drag and once per VoiceOver step, with the new ratio.
    var onCommit: ((Float) -> Void)?

    /// What the rows draw now.
    private(set) var shown = false
    private(set) var ratio: Float = ReadingDefaults.SPLIT_RATIO
    private(set) var originalOnRight = false
    private var scale: CGFloat = 1
    var barsVisible = false { didSet { if barsVisible != oldValue { updateAlpha() } } }
    /// A full-width row crosses mid-height ± `coverBand`.
    private(set) var covered = false
    /// The ratio under the finger, nil when no drag runs.
    private var dragRatio: Float?
    /// The ratio last committed, shown until the rows follow it.
    private var committedRatio: Float?
    var reduceMotion = false
    /// The decision for the movement under way: where it started and whether it is the grip's.
    private var decision: (start: CGPoint, claims: Bool)?

    var isDragging: Bool { dragRatio != nil }

    /// The ratio the grip is drawn at.
    var shownRatio: Float { dragRatio ?? committedRatio ?? ratio }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        previewLine.isHidden = true
        addSubview(previewLine)
        addSubview(strip)
        strip.addSubview(grip)
        grip.layer.cornerRadius = 2
        grip.alpha = Self.restAlpha
        strip.isAccessibilityElement = true
        strip.accessibilityLabel = "Split position"
        strip.accessibilityTraits = .adjustable
        strip.accessibilityIdentifier = "split_divider"
        strip.step = { [weak self] direction in self?.step(direction) }
        dragRecognizer.addTarget(self, action: #selector(dragged(_:)))
        dragRecognizer.delegate = self
        dragRecognizer.maximumNumberOfTouches = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: What the list shows

    /// The list's columns now. A new ratio, or the columns hidden, ends the wait for a commit.
    func show(shown: Bool, ratio: Float, originalOnRight: Bool, palette: ReaderPalette, scale: CGFloat) {
        if ratio != self.ratio || shown != self.shown || originalOnRight != self.originalOnRight {
            committedRatio = nil
        }
        if !shown { dragRatio = nil }
        self.shown = shown
        self.ratio = ratio
        self.originalOnRight = originalOnRight
        self.scale = scale > 0 ? scale : 1
        isHidden = !shown
        grip.backgroundColor = palette.ink3
        previewLine.backgroundColor = palette.rule
        place()
        updateAlpha()
    }

    /// Whether a full-width row is under the grip's band.
    func setCovered(_ covered: Bool) {
        guard covered != self.covered else { return }
        self.covered = covered
        updateAlpha()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    /// The rule's frame for `ratio` in this width: the rows' own geometry (`ParagraphCell.columns`).
    private func ruleFrame(_ ratio: Float) -> CGRect {
        var rule = ParagraphCell.columns(
            width: bounds.width, ratio: CGFloat(ratio), originalOnRight: originalOnRight, margin: 0, scale: scale
        ).rule
        rule.size.height = bounds.height
        return rule
    }

    private func place() {
        let rule = ruleFrame(shownRatio)
        strip.frame = CGRect(x: rule.midX - Self.stripWidth / 2, y: 0, width: Self.stripWidth, height: bounds.height)
        let s = scale
        func pixel(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
        // The grip on device pixels of the screen (the strip itself is clear).
        grip.frame = CGRect(
            x: pixel(rule.midX - Self.gripSize.width / 2) - strip.frame.minX,
            y: pixel((bounds.height - Self.gripSize.height) / 2),
            width: Self.gripSize.width, height: Self.gripSize.height)
        previewLine.frame = rule
        previewLine.isHidden = dragRatio == nil && committedRatio == nil
        strip.accessibilityValue = AppearanceControls.splitLabel(shownRatio)
    }

    /// `DividerHandle`'s alpha: hidden over a full-width row unless prominent; prominent with the
    /// bars up or while dragged.
    var targetAlpha: CGFloat {
        let prominent = barsVisible || isDragging
        if covered && !prominent { return Self.hiddenAlpha }
        return prominent ? Self.prominentAlpha : Self.restAlpha
    }

    private func updateAlpha() {
        let alpha = targetAlpha
        guard grip.alpha != alpha else { return }
        if reduceMotion || window == nil {
            grip.alpha = alpha
        } else {
            UIView.animate(withDuration: Self.alphaSeconds, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.grip.alpha = alpha
            }
        }
    }

    // MARK: The drag

    /// The ratio after a horizontal move of `dx` on a list `width` wide: the original's share grows
    /// with the finger moving away from its side (Android flips the delta under right to left).
    nonisolated static func ratio(after current: Float, dx: CGFloat, width: CGFloat, originalOnRight: Bool) -> Float {
        DividerDragMath.newRatio(current, Float(originalOnRight ? -dx : dx), Float(width))
    }

    @objc func dragged(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began, .changed:
            let start = dragRatio ?? shownRatio
            dragRatio = Self.ratio(after: start, dx: pan.translation(in: self).x, width: bounds.width, originalOnRight: originalOnRight)
            pan.setTranslation(.zero, in: self)
            committedRatio = nil
        case .ended:
            if let ratio = dragRatio {
                dragRatio = nil
                committedRatio = ratio == self.ratio ? nil : ratio
                onCommit?(ratio)
            }
            decision = nil
        default:  // cancelled, failed: nothing is committed
            dragRatio = nil
            decision = nil
        }
        place()
        updateAlpha()
    }

    /// Whether `pan`'s movement is the grip's: the columns are shown, it started on the strip, and
    /// it is more horizontal than vertical. Decided once per movement, so the grip and the list's
    /// pan never both refuse or both take it.
    func claims(_ pan: UIPanGestureRecognizer) -> Bool {
        let location = pan.location(in: self)
        let moved = pan.translation(in: self)
        let start = CGPoint(x: location.x - moved.x, y: location.y - moved.y)
        if let decision, abs(decision.start.x - start.x) < 1, abs(decision.start.y - start.y) < 1 {
            return decision.claims
        }
        let claims = shown && !isHidden && strip.frame.contains(start) && abs(moved.x) > abs(moved.y)
        decision = (start, claims)
        return claims
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        return claims(pan)
    }

    /// A new touch: a new movement to decide. Touches off the strip are not followed at all.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        decision = nil
        return shown && !isHidden && strip.frame.contains(touch.location(in: self))
    }

    // MARK: VoiceOver

    private func step(_ direction: Float) {
        let range = ReadingDefaults.SPLIT_RATIO_RANGE
        let next = min(max(shownRatio + direction * Self.accessibilityStep, range.lowerBound), range.upperBound)
        guard next != shownRatio else { return }
        committedRatio = next == ratio ? nil : next
        place()
        onCommit?(next)
    }

    /// The strip as VoiceOver sees it: adjustable, one step per swipe.
    final class Strip: UIView {
        var step: ((Float) -> Void)?
        override func accessibilityIncrement() { step?(1) }
        override func accessibilityDecrement() { step?(-1) }
    }
}

extension ReaderListController {
    /// The divider follows what the rows draw: shown, the ratio, the original's side, the palette;
    /// and whether a full-width row is under its band. Called after each layout pass of the list
    /// and after a translation update; nothing runs while the list is idle.
    func dividerFollow() {
        guard let divider else { return }
        divider.reduceMotion = reduceMotion
        divider.show(
            shown: translation.shown, ratio: translation.splitRatio,
            originalOnRight: Self.isRightToLeft(sourceLanguage), palette: ReaderPalette.of(appearance.theme),
            scale: traitCollection.displayScale)
        divider.setCovered(translation.shown && fullWidthRowUnderGrip())
    }

    /// Android `isFullWidthItemUnder`: a masthead, a picture or the end padding, taller than 0,
    /// crossing the list's mid-height ± `SplitDivider.coverBand`.
    private func fullWidthRowUnderGrip() -> Bool {
        let bounds = collectionView.bounds
        let band = CGRect(
            x: bounds.minX, y: bounds.midY - SplitDivider.coverBand, width: bounds.width, height: 2 * SplitDivider.coverBand)
        let rows = content.index.rows
        let attributes = collectionView.collectionViewLayout.layoutAttributesForElements(in: band) ?? []
        return attributes.contains { a in
            guard a.representedElementCategory == .cell, rows.indices.contains(a.indexPath.item),
                  a.frame.height > 0, a.frame.minY < band.maxY, a.frame.maxY > band.minY else { return false }
            switch rows[a.indexPath.item] {
            case .masthead, .image, .endPadding: return true
            case .paragraph: return false
            }
        }
    }
}
