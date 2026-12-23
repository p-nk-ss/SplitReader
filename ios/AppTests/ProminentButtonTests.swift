import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The system prominent buttons (Library's "Open book" and "Continue reading", Catalog's "Retry"s, the
/// Debug probe) through `prominentButton(_:)`: drawn on every palette, the label's colour against the
/// button's ground reads at least 4.5:1, and the ground is still the accent (the user's answer of
/// 2026-12-23; white on Night's accent read about 2.6:1).
@MainActor
@Suite(.serialized)
struct ProminentButtonTests {
    /// A button whose label has solid glyph cores (heavy, large) so its colour can be read from pixels.
    private struct Sample: View {
        /// The page under the button: magenta, unlike every palette's colours (Night's label is its bg).
        static let page = UIColor(red: 1, green: 0, blue: 1, alpha: 1)
        let palette: ReaderPalette
        let title: String

        var body: some View {
            Button {} label: {
                Text(title).font(.system(size: 34, weight: .black))
            }
            .prominentButton(palette)
            .padding(24)
            .background(Color(Self.page))
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
        }
    }

    @Test("the label reads ≥ 4.5:1 on the button's ground, which is the accent", arguments: ReaderThemeKey.allCases)
    func labelContrast(_ key: ReaderThemeKey) async throws {
        let palette = ReaderPalette.of(key)
        let (pixels, _) = try await Self.render(Sample(palette: palette, title: "WMW"), dark: palette.isDark)
        // The button's ground: the commonest colour that is not the page's.
        let page = Pixel(Sample.page)
        let onButton = pixels.filter { !$0.near(page, 40) }
        let ground = try #require(
            Dictionary(onButton.map { ($0, 1) }, uniquingKeysWith: +).max { $0.value < $1.value }?.key)
        #expect(ground.near(Pixel(palette.accent), 6), "\(key): ground \(ground), accent \(Pixel(palette.accent))")
        // The label: the commonest colour off the page that stands out from the ground (> 2:1) — the
        // glyphs' cores; their antialiased edges and the page's edge (it blends toward magenta, which
        // reads close to every accent) are each a few pixels of many colours.
        let standing = onButton.filter { $0.contrast(ground) > 2 }
        let label = try #require(
            Dictionary(standing.map { ($0, 1) }, uniquingKeysWith: +).max { $0.value < $1.value }?.key)
        let ratio = label.contrast(ground)
        print("ProminentButtonTests: \(key) label \(label) on \(ground): \(ratio)")
        #expect(ratio >= 4.5, "\(key): label \(label) on \(ground) reads \(ratio):1")
        // Exactly `onAccent` (the one place the pairing is decided); the system's own label is white.
        #expect(label.near(Pixel(palette.onAccent), 3), "\(key): label \(label), onAccent \(Pixel(palette.onAccent))")
    }

    /// Saves hosted screenshots of Library's "Continue reading" card on Paper and Night into
    /// `TEST_RUNNER_MIRROLIT_SCREENSHOT_DIR` when it is set (nothing is checked).
    @Test("screenshots of a prominent button on Paper and Night (only with TEST_RUNNER_MIRROLIT_SCREENSHOT_DIR)")
    func screenshots() async throws {
        guard let folder = ProcessInfo.processInfo.environment["MIRROLIT_SCREENSHOT_DIR"], !folder.isEmpty else { return }
        for key in [ReaderThemeKey.PAPER, .NIGHT] {
            let palette = ReaderPalette.of(key)
            let book = BookItem(
                uri: "k", title: "A Room with a View", author: "E. M. Forster", coverPath: nil, chapterCount: 20,
                excerpt: "It was pleasant to wake up in Florence.", progress: 0.3)
            let card = ContinueReadingCard(book: book, todayLine: "+12 MIN TODAY", palette: palette) {}
                .padding()
                .background(Color(palette.bg))
                .environment(\.colorScheme, palette.isDark ? .dark : .light)
            let image = try await Self.image(card, size: CGSize(width: 393, height: 260), dark: palette.isDark)
            let url = URL(fileURLWithPath: folder).appendingPathComponent("prominent-button-\(palette.displayName.lowercased()).png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #require(image.pngData()).write(to: url)
        }
    }

    // MARK: - Pixels

    struct Pixel: Hashable, CustomStringConvertible {
        let r: Int, g: Int, b: Int

        init(r: Int, g: Int, b: Int) {
            self.r = r
            self.g = g
            self.b = b
        }

        init(_ colour: UIColor) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            colour.getRed(&r, green: &g, blue: &b, alpha: &a)
            self.init(r: Int((r * 255).rounded()), g: Int((g * 255).rounded()), b: Int((b * 255).rounded()))
        }

        func near(_ other: Pixel, _ tolerance: Int) -> Bool {
            abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
        }

        /// WCAG relative luminance.
        var luminance: Double {
            func linear(_ v: Int) -> Double {
                let v = Double(v) / 255
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        func contrast(_ other: Pixel) -> Double {
            let (a, b) = (luminance, other.luminance)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }

        var description: String { String(format: "#%02X%02X%02X", r, g, b) }
    }

    /// `view` drawn in a window at its fitting size, as on screen, in sRGB at scale 1.
    private static func image<V: View>(_ view: V, size: CGSize? = nil, dark: Bool) async throws -> UIImage {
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

    /// Every pixel of `view` rendered (`image`), as sRGB bytes, row by row; and the width.
    private static func render<V: View>(_ view: V, dark: Bool) async throws -> ([Pixel], Int) {
        let image = try await image(view, dark: dark)
        let cg = try #require(image.cgImage)
        let (w, h) = (cg.width, cg.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var pixels: [Pixel] = []
        pixels.reserveCapacity(w * h)
        for i in 0..<(w * h) {
            let o = i * 4
            pixels.append(Pixel(r: Int(bytes[o]), g: Int(bytes[o + 1]), b: Int(bytes[o + 2])))
        }
        return (pixels, w)
    }
}
