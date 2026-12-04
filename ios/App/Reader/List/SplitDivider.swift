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
/// its middle. The overlay takes no touch itself; a movement is decided once, by the grip's
/// `dragRecognizer` (added to the list):
/// - it follows only touches that start on the strip (`receives(at:)`), so a touch elsewhere never
///   involves it;
/// - it begins only for a horizontal movement (`gestureRecognizerShouldBegin`) and otherwise fails
///   at once;
/// - the list's own pan waits for it to fail (`shouldBeRequiredToFailBy`), so a vertical movement on
///   the strip scrolls the list as anywhere else (the content offset keeps its one writer);
/// - a tap on the strip reaches the list, whose one tap recognizer toggles the bars once.
///
/// While the grip is dragged only a preview moves (controller ruling R5): a 1 pt line on a device
/// pixel where the rule will be, and the grip with it; the rows stay as they are. On release a new
/// ratio is committed once (`onCommit`); an unchanged one commits nothing. The grip waits at the
/// committed ratio until the list's next translation update, or `previewSeconds` at most. A cancelled
/// drag commits nothing; hiding the columns cancels a drag. VoiceOver: an adjustable "Split
/// position", steps of 0.05.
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
    /// The longest the grip waits at a committed ratio for the rows to follow.
    static let previewSeconds: TimeInterval = 1

    /// What the divider draws from; equal inputs draw nothing again.
    struct Inputs: Equatable {
        var shown: Bool
        var ratio: Float
        var originalOnRight: Bool
        var theme: ReaderThemeKey
        var scale: CGFloat
        var reduceMotion: Bool
    }

    /// The strip: the accessibility element and where a drag must start.
    let strip = Strip()
    let grip = UIView()
    /// Where the rule will be while the grip is dragged (or until the rows follow a release).
    let previewLine = UIView()
    let dragRecognizer = UIPanGestureRecognizer()
    /// The list's own pan: it waits for the grip's recognizer to fail.
    weak var listPan: UIPanGestureRecognizer?
    /// The clock of the wait at a committed ratio.
    var clock: any ReaderListClock = SystemReaderListClock()

    /// Called once per release that changed the ratio and once per VoiceOver step, with the new ratio.
    var onCommit: ((Float) -> Void)?

    private(set) var inputs = Inputs(
        shown: false, ratio: ReadingDefaults.SPLIT_RATIO, originalOnRight: false, theme: .PAPER, scale: 1,
        reduceMotion: false)
    private var shown: Bool { inputs.shown }
    private var ratio: Float { inputs.ratio }
    private var originalOnRight: Bool { inputs.originalOnRight }
    private var scale: CGFloat { inputs.scale > 0 ? inputs.scale : 1 }
    var barsVisible = false { didSet { if barsVisible != oldValue { updateAlpha() } } }
    /// A full-width row crosses mid-height ± `coverBand`.
    private(set) var covered = false
    /// The ratio under the finger, nil when no drag runs.
    private var dragRatio: Float?
    /// The ratio last committed, shown until the rows follow it.
    private var committedRatio: Float?
    private var previewTimer: (any ReaderListTimer)?
    /// How many times the strip, grip and preview were placed (tests: nothing is redone per frame).
    private(set) var placements = 0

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

    /// The list's columns now; nothing is redone when they are what they were. Hiding the columns
    /// cancels a drag under way.
    func show(_ inputs: Inputs) {
        guard inputs != self.inputs else { return }
        let old = self.inputs
        self.inputs = inputs
        if inputs.ratio != old.ratio || inputs.shown != old.shown || inputs.originalOnRight != old.originalOnRight {
            endPreview()
        }
        if !inputs.shown, dragRatio != nil {
            dragRatio = nil
            // Cancels the gesture: its later moves and its release arrive as `.cancelled`.
            dragRecognizer.isEnabled = false
            dragRecognizer.isEnabled = true
        }
        isHidden = !inputs.shown
        let palette = ReaderPalette.of(inputs.theme)
        grip.backgroundColor = palette.ink3
        previewLine.backgroundColor = palette.rule
        place()
        updateAlpha()
    }

    /// The list's translation was updated: a committed ratio has had its chance to reach the rows.
    func translationUpdated() {
        endPreview()
    }

    /// Whether a full-width row is under the grip's band.
    func setCovered(_ covered: Bool) {
        guard covered != self.covered else { return }
        self.covered = covered
        updateAlpha()
    }

    private var placedSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != placedSize else { return }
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
        placements += 1
        placedSize = bounds.size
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
        if inputs.reduceMotion || window == nil {
            grip.alpha = alpha
        } else {
            UIView.animate(withDuration: Self.alphaSeconds, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.grip.alpha = alpha
            }
        }
    }

    // MARK: The wait at a committed ratio

    private func startPreview(_ ratio: Float) {
        committedRatio = ratio
        previewTimer?.cancel()
        previewTimer = clock.after(Self.previewSeconds) { [weak self] in
            self?.previewTimer = nil
            self?.endPreview()
        }
    }

    private func endPreview() {
        previewTimer?.cancel()
        previewTimer = nil
        guard committedRatio != nil else { return }
        committedRatio = nil
        place()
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
            // A move with no drag under way (it was cancelled by hiding the columns) is ignored.
            guard pan.state == .began || dragRatio != nil else { return }
            if pan.state == .began { endPreview() }
            let start = dragRatio ?? shownRatio
            dragRatio = Self.ratio(after: start, dx: pan.translation(in: self).x, width: bounds.width, originalOnRight: originalOnRight)
            pan.setTranslation(.zero, in: self)
        case .ended:
            guard let ratio = dragRatio else { return }
            dragRatio = nil
            if ratio != self.ratio {
                startPreview(ratio)
                onCommit?(ratio)
            }
        default:  // cancelled, failed: nothing is committed
            dragRatio = nil
        }
        place()
        updateAlpha()
    }

    /// Whether a touch at `point` (in this view) is followed by the grip: on the strip of shown columns.
    func receives(at point: CGPoint) -> Bool {
        shown && !isHidden && strip.frame.contains(point)
    }

    /// The one decision: a movement on the strip is the grip's when it is horizontal — its
    /// translation, or its velocity when a recognizer reports no translation yet. Otherwise the grip
    /// fails at once and the list's pan, waiting for that, scrolls.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard shown, !isHidden else { return false }
        var moved = pan.translation(in: self)
        if moved == .zero { moved = pan.velocity(in: self) }
        return abs(moved.x) > abs(moved.y)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        receives(at: touch.location(in: self))
    }

    /// The list's pan waits for the grip's recognizer to fail (only for touches the grip follows).
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === dragRecognizer && listPan != nil && other === listPan
    }

    // MARK: VoiceOver

    private func step(_ direction: Float) {
        let range = ReadingDefaults.SPLIT_RATIO_RANGE
        let next = min(max(shownRatio + direction * Self.accessibilityStep, range.lowerBound), range.upperBound)
        guard next != shownRatio else { return }
        if next == ratio {
            endPreview()
        } else {
            startPreview(next)
            place()
        }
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
    /// and, while shown, whether a full-width row is under its band. Called after each layout pass
    /// of the list and after a translation update; with one column it does nothing after the first.
    func dividerFollow() {
        guard let divider else { return }
        divider.show(SplitDivider.Inputs(
            shown: translation.shown, ratio: translation.splitRatio,
            originalOnRight: Self.isRightToLeft(sourceLanguage), theme: appearance.theme,
            scale: traitCollection.displayScale, reduceMotion: reduceMotion))
        guard translation.shown else { return }
        divider.setCovered(fullWidthRowUnderGrip())
    }

    /// Android `isFullWidthItemUnder`: a masthead, a picture or the end padding, taller than 0,
    /// crossing the list's mid-height ± `SplitDivider.coverBand`.
    private func fullWidthRowUnderGrip() -> Bool {
        coverChecks += 1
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
