import XCTest

/// Elements by identifier, one or many in one snapshot, and the polls on them.
extension ReaderSmokeTestCase {
    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    /// The elements whose identifier passes `wanted`, read in one snapshot: id → frame, label, value.
    func snapshotElements(
        _ app: XCUIApplication, _ wanted: (String) -> Bool
    ) -> [String: (frame: CGRect, label: String, value: String)] {
        guard let root = try? app.snapshot() else { return [:] }
        var found: [String: (frame: CGRect, label: String, value: String)] = [:]
        func visit(_ node: any XCUIElementSnapshot) {
            if wanted(node.identifier) { found[node.identifier] = (node.frame, node.label, node.value as? String ?? "") }
            for child in node.children { visit(child) }
        }
        visit(root)
        return found
    }

    /// Polls `condition` every `every` seconds until it holds or `timeout` ends.
    func waitUntil(timeout: TimeInterval, every: TimeInterval = 0.25, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            Thread.sleep(forTimeInterval: every)
        } while Date() < deadline
        return condition()
    }

    /// Waits until `element`'s label is `label` (looks first, as `isThere`).
    func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 5) -> Bool {
        if element.exists, element.label == label { return true }
        let matches = expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
        return XCTWaiter().wait(for: [matches], timeout: timeout) == .completed
    }
}
