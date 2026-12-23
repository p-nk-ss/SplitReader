import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// Hosted SwiftUI views drawn to images (pixel checks and the screenshots some tests save).
@MainActor
enum HostedImage {
    /// `view` drawn in a window at its fitting size, as on screen, in sRGB at scale 1.
    static func image<V: View>(_ view: V, size: CGSize? = nil, dark: Bool) async throws -> UIImage {
        let controller = UIHostingController(rootView: view)
        let fitting = size ?? controller.sizeThatFits(in: CGSize(width: 600, height: 400))
        var drawn: UIImage?
        try await HostedTree.host(controller, size: fitting) { tree in
            tree.window.overrideUserInterfaceStyle = dark ? .dark : .light
            await tree.settle(passes: 20)
            let format = UIGraphicsImageRendererFormat()
            format.scale = size == nil ? 1 : 2
            format.preferredRange = .standard
            drawn = UIGraphicsImageRenderer(size: fitting, format: format).image { _ in
                tree.window.drawHierarchy(in: CGRect(origin: .zero, size: fitting), afterScreenUpdates: true)
            }
        }
        return try #require(drawn)
    }


    /// `TEST_RUNNER_MIRROLIT_SCREENSHOT_DIR` (seen as `MIRROLIT_SCREENSHOT_DIR`), when set: the screenshot
    /// tests run only then (`.enabled(if:)`), so without it they report skipped.
    nonisolated static var screenshotFolder: String? {
        ProcessInfo.processInfo.environment["MIRROLIT_SCREENSHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Saves `view` drawn at `size` as `<name>.png` into `screenshotFolder`.
    static func save<V: View>(_ view: V, size: CGSize, dark: Bool, name: String) async throws {
        let folder = try #require(screenshotFolder)
        let image = try await image(view, size: size, dark: dark)
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #require(image.pngData()).write(to: url)
    }
}
