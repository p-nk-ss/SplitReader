import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The handles' drag (Plan 2D Task 5): a pan that begins the moment a touch reaches it — its
/// delegate lets only a touch on a handle reach it — instead of after some movement. So a handle
/// claims its press at once, as Android's handle detector does on its `Initial` pass: the list's
/// tap, its long press and its pan are prevented by a recognizer that has begun (UIKit's default
/// exclusion), and a tap or a still press on a handle neither toggles the bars nor selects a word.
class HandleDragRecognizer: UIPanGestureRecognizer {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if state == .possible { state = .began }
    }
}

/// The two ends of a selected word or phrase (plan 2D "Differs from Android" 1: Android draws nothing
/// there): under each end a short line in the accent colour going down from the end's anchor — the
/// bottom of its line, at the edge of its letter — to a dot, whose centre is where Android's invisible
/// hit centre is (`anchor + (0, dotRadius + lineHeight / 2)`, ReaderPane.kt:741-748). Drawn above the
/// text, not interactive (the list's recognizer drags them, Task 5); may reach below the cell.
///
/// Each handle is an accessibility element (`selection_handle_start` / `_end`, controller ruling P3), so
/// a UI test finds its frame.
final class SelectionHandlesView: UIView {
    /// Android `markerLineHeightPx` and `markerCircleRadiusPx` (12 dp, 6 dp).
    static let lineHeight: CGFloat = 12
    static let dotRadius: CGFloat = 6
    /// The line's width.
    static let lineWidth: CGFloat = 2
    /// Android `markerHitRadiusPx` (28 dp): a touch closer than this to a dot's centre catches it.
    static let hitRadius: CGFloat = 28

    let start = SelectionHandleView(id: "selection_handle_start", label: "Selection start")
    let end = SelectionHandleView(id: "selection_handle_end", label: "Selection end")

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        isUserInteractionEnabled = false
        addSubview(start)
        addSubview(end)
        hide()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The dot's centre for an end anchored at `anchor`.
    static func centre(forAnchor anchor: CGPoint) -> CGPoint {
        CGPoint(x: anchor.x, y: anchor.y + dotRadius + lineHeight / 2)
    }

    /// Shows the handles at the two anchors (in this view's coordinates), in `color`.
    func show(start a: CGPoint, end b: CGPoint, color: UIColor) {
        for (handle, anchor) in [(start, a), (end, b)] {
            handle.place(anchor: anchor, color: color)
            handle.isHidden = false
        }
        isHidden = false
    }

    func hide() {
        start.isHidden = true
        end.isHidden = true
        isHidden = true
    }

    /// Whether the handles show.
    var isShowing: Bool { !isHidden }
}

/// One handle: the line from its anchor down to the dot's centre, and the dot.
final class SelectionHandleView: UIView {
    private(set) var anchor: CGPoint = .zero
    private var color: UIColor = .clear

    init(id: String, label: String) {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = id
        accessibilityLabel = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The dot's centre in the superview's coordinates.
    var centre: CGPoint { SelectionHandlesView.centre(forAnchor: anchor) }

    func place(anchor: CGPoint, color: UIColor) {
        self.anchor = anchor
        let r = SelectionHandlesView.dotRadius
        let frame = CGRect(
            x: anchor.x - r, y: anchor.y, width: 2 * r, height: r + SelectionHandlesView.lineHeight / 2 + r)
        if self.frame != frame { self.frame = frame }
        if self.color != color {
            self.color = color
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        let r = SelectionHandlesView.dotRadius
        let centreY = r + SelectionHandlesView.lineHeight / 2
        color.setFill()
        let w = SelectionHandlesView.lineWidth
        UIBezierPath(rect: CGRect(x: r - w / 2, y: 0, width: w, height: centreY)).fill()
        UIBezierPath(ovalIn: CGRect(x: 0, y: centreY - r, width: 2 * r, height: 2 * r)).fill()
    }
}
