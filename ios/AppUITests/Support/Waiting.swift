import XCTest

extension XCUIElement {
    /// Whether the element is there within `timeout`: looks first, and only waits when it is not there
    /// yet (`waitForExistence` alone looks for the first time after about a second, also for an
    /// element already on screen). Used by every UI test class.
    ///
    /// It answers "is it there", never "is it the new one": right after an action that replaces an
    /// element, or changes its label or value, wait for that change instead (a label, a value, the old
    /// one gone).
    @MainActor
    func isThere(within timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
    }
}
