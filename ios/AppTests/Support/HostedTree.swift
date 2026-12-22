import Foundation
import Testing
import UIKit

/// The accessibility elements of a hosted window — what VoiceOver and the UI tests see — for
/// hosted SwiftUI tests that check what a screen shows.
///
/// SwiftUI builds its accessibility nodes only while an accessibility client is attached, so the
/// first use turns on the simulator's automation flag (`_AXSSetAutomationEnabled`, what XCUITest
/// and KIF set; test target only) and puts it back when the test process exits.
@MainActor
struct HostedTree {
    struct Element: CustomStringConvertible {
        let identifier: String?
        let label: String?
        let value: String?
        let traits: UIAccessibilityTraits
        let actions: [String]
        /// The identifiers of the containers around it, outermost first.
        let containers: [String]
        let node: NSObject

        var enabled: Bool { !traits.contains(.notEnabled) }
        var description: String {
            "id=\(identifier ?? "-") label=\(label ?? "-") value=\(value ?? "-") enabled=\(enabled) actions=\(actions) in=\(containers)"
        }
    }

    let window: UIWindow

    /// A window over `rootView`'s controller, sized `size`, shown (not made key over the host app's
    /// window); `body` gets its tree, and the window goes afterwards.
    static func host(
        _ controller: UIViewController, size: CGSize, _ body: (HostedTree) async throws -> Void
    ) async throws {
        enableAccessibility()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        try await body(HostedTree(window: window))
    }

    /// Lays the window out until `condition` holds over its elements (bounded: about 10 s), then a
    /// few more passes — the hosted-view settle of the existing tests (`LanguagePickerTests`).
    /// Stops at the first pass where the condition holds. Returns whether the condition held.
    @discardableResult
    func settle(until condition: ([Element]) -> Bool = { _ in false }, passes: Int = 2_000) async -> Bool {
        for _ in 0..<passes {
            if condition(elements()) { break }
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(5))
        }
        for _ in 0..<10 {
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition(elements())
    }

    func elements() -> [Element] {
        var found: [Element] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ node: NSObject, _ containers: [String]) {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return }
            let identifier = Self.identifier(of: node)
            if node.isAccessibilityElement {
                found.append(Element(
                    identifier: identifier, label: node.accessibilityLabel, value: node.accessibilityValue,
                    traits: node.accessibilityTraits, actions: (node.accessibilityCustomActions ?? []).map(\.name),
                    containers: containers, node: node))
                return
            }
            let inner = containers + [identifier].compactMap { $0 }.filter { !$0.isEmpty }
            if let children = node.accessibilityElements as? [NSObject] {
                children.forEach { visit($0, inner) }
            } else {
                let count = node.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    for index in 0..<count {
                        if let child = node.accessibilityElement(at: index) as? NSObject { visit(child, inner) }
                    }
                }
            }
            if let view = node as? UIView, !view.isHidden {
                view.subviews.forEach { visit($0, inner) }
            }
        }
        visit(window, [])
        return found
    }

    /// A node's accessibility identifier: a view's or an element's own property, else through
    /// key-value coding (SwiftUI's accessibility nodes). Seen on the iPad: the hosted Catalog's
    /// `UISegmentedControl` read nil through key-value coding while its `accessibilityIdentifier`
    /// held "catalog_source_picker", so its segments were found outside the picker.
    static func identifier(of node: NSObject) -> String? {
        if let view = node as? UIView { return view.accessibilityIdentifier }
        if let element = node as? UIAccessibilityElement { return element.accessibilityIdentifier }
        return node.responds(to: NSSelectorFromString("accessibilityIdentifier"))
            ? node.value(forKey: "accessibilityIdentifier") as? String : nil
    }

    /// The element whose identifier is `identifier`.
    func element(_ identifier: String) -> Element? {
        elements().first { $0.identifier == identifier }
    }

    /// The elements inside the container `identifier`.
    func inside(_ identifier: String) -> [Element] {
        elements().filter { $0.containers.contains(identifier) }
    }

    func labels() -> [String] {
        elements().compactMap(\.label)
    }

    private static var enabled = false

    private static func enableAccessibility() {
        guard !enabled else { return }
        enabled = true
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        guard let library = dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_LAZY),
              let get = dlsym(library, "_AXSAutomationEnabled"),
              let set = dlsym(library, "_AXSSetAutomationEnabled") else {
            Issue.record("the accessibility library cannot be loaded: hosted trees will be empty")
            return
        }
        automationWasEnabled = unsafeBitCast(get, to: AutomationEnabled.self)()
        setAutomationEnabled = unsafeBitCast(set, to: SetAutomationEnabled.self)
        setAutomationEnabled?(1)
        atexit { setAutomationEnabled?(automationWasEnabled) }
    }
}

private typealias AutomationEnabled = @convention(c) () -> Int32
private typealias SetAutomationEnabled = @convention(c) (Int32) -> Void
nonisolated(unsafe) private var automationWasEnabled: Int32 = 0
nonisolated(unsafe) private var setAutomationEnabled: SetAutomationEnabled?
