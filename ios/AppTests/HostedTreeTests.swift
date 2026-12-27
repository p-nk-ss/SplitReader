import SwiftUI
import Testing
import UIKit

/// The bench itself: what `HostedTree.host` and its pumps promise the hosted-view tests.
@MainActor
struct HostedTreeTests {
    @Test("a key host's window is key; a plain host's window is shown and not key")
    func keyWindow() async throws {
        try await HostedTree.host(UIHostingController(rootView: Color.clear), size: CGSize(width: 200, height: 200), key: true) { tree in
            #expect(tree.window.isKeyWindow)
            #expect(!tree.window.isHidden)
        }
        try await HostedTree.host(UIHostingController(rootView: Color.clear), size: CGSize(width: 200, height: 200)) { tree in
            #expect(!tree.window.isKeyWindow)
            #expect(!tree.window.isHidden)
        }
    }

    @Test("the window has the size asked for; without one, the scene's bounds; it goes after the body")
    func sizeAndTeardown() async throws {
        var kept: UIWindow?
        try await HostedTree.host(UIHostingController(rootView: Color.clear), size: CGSize(width: 300, height: 120)) { tree in
            #expect(tree.window.frame == CGRect(x: 0, y: 0, width: 300, height: 120))
            kept = tree.window
        }
        #expect(kept?.isHidden == true)
        #expect(kept?.rootViewController == nil)
        try await HostedTree.host(UIHostingController(rootView: Color.clear), key: true) { tree in
            let scene = try #require(tree.window.windowScene)
            #expect(tree.window.frame == scene.coordinateSpace.bounds)
        }
    }

    @Test("the condition pump stops before the first pass at which its condition holds and says whether it held")
    func conditionPump() async throws {
        try await HostedTree.host(UIHostingController(rootView: Color.clear), size: CGSize(width: 200, height: 200)) { tree in
            var checks = 0
            let held = await tree.pump(until: { checks += 1; return checks == 4 }, passes: 100)
            #expect(held)
            #expect(checks == 4, "it ran on after the condition held")

            checks = 0
            let never = await tree.pump(until: { checks += 1; return false }, passes: 5)
            #expect(!never)
            #expect(checks == 6, "five checks before the passes, one at the end")
        }
    }

    @Test("the fixed pump runs its count: at least 5 ms a pass, and a pending layout is done")
    func fixedPump() async throws {
        let counter = LayoutCounter()
        try await HostedTree.host(counter, size: CGSize(width: 200, height: 200)) { tree in
            await tree.pump(passes: 1)
            let before = counter.layouts
            counter.view.setNeedsLayout()
            let start = ContinuousClock.now
            await tree.pump(passes: 40)
            #expect(ContinuousClock.now - start >= .milliseconds(200))
            #expect(counter.layouts > before)
        }
    }

    final class LayoutCounter: UIViewController {
        var layouts = 0
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            layouts += 1
        }
    }
}
