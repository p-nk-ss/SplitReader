import Foundation

/// A picture file's own size in pixels.
public struct PixelSize: Equatable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// The vertical padding above and below a picture row (Illustration.kt `VerticalPadding`).
private let illustrationVerticalPadding: Double = 16

/// A book picture's size on the page, as browsers and e-readers size it: one image pixel is one
/// point, at most `maxWidth` (the page between the margins) and `maxHeight`, shape kept, never
/// upscaled. A port of `illustrationSize` (Illustration.kt). A picture with no area is 0 x 0.
public func illustrationSize(pixels: PixelSize, maxWidth: Double, maxHeight: Double) -> (width: Double, height: Double) {
    guard pixels.width > 0, pixels.height > 0 else { return (0, 0) }
    let ratio = Double(pixels.width) / Double(pixels.height)
    var width = min(Double(pixels.width), maxWidth)
    if width / ratio > maxHeight { width = maxHeight * ratio }
    return (width, width / ratio)
}

/// The tallest a picture may be: its pane's share of the reading height, minus the picture's own
/// padding, never below 120 points; unbounded when the height is not known (not a positive finite
/// number). A port of `illustrationMaxHeight` (Illustration.kt).
public func illustrationMaxHeight(readingHeight: Double, paneShare: Double = 1) -> Double {
    guard readingHeight.isFinite, readingHeight > 0 else { return .infinity }
    return max(readingHeight * paneShare - illustrationVerticalPadding * 2, 120)
}
