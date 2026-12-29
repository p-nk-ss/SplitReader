import XCTest

/// Touches on the text and turns of the device.
extension ReaderSmokeTestCase {
    /// Turns the device and waits until the app's window has turned: everything read before that is
    /// the old orientation's. The window's frame flips at the turn's start: what is read next must wait
    /// for the turn's end itself (`settledPosition`, or `rotate(_:to:settling:)`).
    func rotate(_ app: XCUIApplication, to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        XCTAssertTrue(waitUntil(timeout: 5, every: 0.1) {
            let frame = app.windows.firstMatch.frame
            return (frame.width > frame.height) == orientation.isLandscape
        }, "precondition: the window turned: \(app.windows.firstMatch.frame)")
    }

    /// `rotate`, then waits until `element` has another frame than before the turn and has kept it for a
    /// second: the turn is over, and what it might do to `element`'s screen a moment later has had its
    /// time. Fails when `element` is gone.
    func rotate(
        _ app: XCUIApplication, to orientation: UIDeviceOrientation, settling element: XCUIElement,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let before = element.frame
        rotate(app, to: orientation)
        var last: CGRect?
        var since = Date()
        let settled = waitUntil(timeout: 10) {
            let now = element.exists ? (try? element.snapshot())?.frame : nil
            if now == nil || now == before || now != last {
                last = now
                since = Date()
                return false
            }
            return Date().timeIntervalSince(since) >= 1
        }
        XCTAssertTrue(settled, "after the turn \(element) is there and stands still: \(before) → \(last.map { "\($0)" } ?? "gone")",
                      file: file, line: line)
    }

    /// A drag of the text by `dy` points (negative: forward). With `hold`, the finger rests before it
    /// lifts, so a long drag does not fling (a short one is kept from flinging by its speed, below).
    /// `x`: where across the window (0.5, the middle, is the divider's strip in two columns).
    func dragText(_ app: XCUIApplication, by dy: CGFloat, hold: Bool, x: CGFloat = 0.5) {
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: -dy / 2))
        // After a short press the text follows the finger, less the touch slop (10 pt on the iPhone,
        // about 12 pt slow and 17 pt at 300 pt/s on the iPad). The press must stay well under the
        // list's long press (UIKit's 0.5 s): a still finger for 0.5 s on a word selects it, and that
        // touch then never scrolls (as in iOS's own text views). A drag shorter than 100 pt moves at
        // 100 pt/s: at 300 pt/s one of 15–50 pt flung the list 70–180 pt on both simulators whatever
        // the press (0.2 or 0.5 s), the start or the final hold (0.5 or 1 s); at 100 pt/s it follows
        // the finger. Longer drags keep 300 pt/s, the speed the yardsticks were measured at.
        let velocity: CGFloat = abs(dy) < 100 ? 100 : 300
        start.press(
            forDuration: Self.dragPressSeconds, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)),
            withVelocity: XCUIGestureVelocity(rawValue: velocity), thenHoldForDuration: hold ? 0.5 : 0)
    }

    /// `dragText`'s press before it moves: well under the long press's 0.5 s.
    static let dragPressSeconds: TimeInterval = 0.2

    /// The window's top-left corner.
    func window(_ app: XCUIApplication) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
    }
}
