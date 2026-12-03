import Foundation

/// At the end of the book or not; the anchor is the scroll position (top row, offset into it)
/// where the end was last seen. A port of `BookEnd` (ReaderScreen.kt).
public enum BookEnd: Equatable, Sendable {
    case notAtEnd
    case atEnd(anchorIndex: Int, anchorOffset: Int)
}

/// What the end-of-book check reads from the reader list. Kotlin scans the visible items for row
/// `totalItems - 2` (the row before the end padding); here the caller passes that row's bottom edge.
public struct BookEndView: Equatable, Sendable {
    /// The bottom of row `totalItems - 2` in viewport coordinates; nil when that row is not visible.
    public var lastRowBottom: Double?
    public var totalItems: Int
    public var viewportEnd: Double
    /// The list can scroll back: it is not at its very top.
    public var scrolledDown: Bool
    public var firstIndex: Int
    public var firstOffset: Int

    public init(
        lastRowBottom: Double?,
        totalItems: Int,
        viewportEnd: Double,
        scrolledDown: Bool,
        firstIndex: Int = 0,
        firstOffset: Int = 0
    ) {
        self.lastRowBottom = lastRowBottom
        self.totalItems = totalItems
        self.viewportEnd = viewportEnd
        self.scrolledDown = scrolledDown
        self.firstIndex = firstIndex
        self.firstOffset = firstOffset
    }
}

/// Whether the reader is at the end of the book, after `previous`. A port of `bookEndAfter`
/// (ReaderScreen.kt).
///
/// It arrives when the bottom of the last row (the one before the end padding) is on screen after
/// scrolling, not merely its first line. It leaves only when the reader scrolls back from where it
/// arrived, so a smaller viewport alone keeps it. `scrolledDown` guards against a book that fits
/// one screen, or was merely opened.
public func bookEndAfter(_ previous: BookEnd, _ view: BookEndView) -> BookEnd {
    if !view.scrolledDown || view.totalItems < 2 { return .notAtEnd }
    if let bottom = view.lastRowBottom, bottom <= view.viewportEnd {
        return .atEnd(anchorIndex: view.firstIndex, anchorOffset: view.firstOffset)
    }
    guard case let .atEnd(anchorIndex, anchorOffset) = previous else { return .notAtEnd }
    let scrolledBack = view.firstIndex < anchorIndex ||
        (view.firstIndex == anchorIndex && view.firstOffset < anchorOffset)
    return scrolledBack ? .notAtEnd : previous
}
