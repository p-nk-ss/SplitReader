import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The Bookmarks sheet (`ReaderDialogs.kt:621-730`) hosted at phone size: what it shows, what each
/// control calls, and a long list (Review Focus 5).
@MainActor
struct BookmarksSheetTests {
    private static let size = CGSize(width: 393, height: 852)
    private static let toggle = "bookmarks_toggle"
    private static let empty = "bookmarks_empty"

    /// What the sheet's closures were called with, in order.
    final class Calls {
        enum Call: Equatable {
            case toggle
            case remove(Int, Int)
            case jump(Int, Int)
        }

        var all: [Call] = []
    }

    private static let first = BookmarkRow(
        id: 1, chapterIndex: 0, paragraphIndex: 0, caption: "Chapter 1 · ¶ 1", preview: "It was a dark and stormy night.")
    private static let second = BookmarkRow(
        id: 2, chapterIndex: 2, paragraphIndex: 4, caption: "Chapter 3 · ¶ 5", preview: "")

    private func withSheet(
        rows: [BookmarkRow], bookmarked: Bool, calls: Calls = Calls(), _ body: (HostedTree) async throws -> Void
    ) async throws {
        let sheet = BookmarksSheet(
            bookTitle: "A Title", rows: rows, isCurrentBookmarked: bookmarked, palette: ReaderPalette.of(.PAPER),
            onToggle: { calls.all.append(.toggle) },
            onRemove: { calls.all.append(.remove($0, $1)) },
            onJump: { calls.all.append(.jump($0, $1)) })
        try await HostedTree.host(UIHostingController(rootView: sheet), size: Self.size, body)
    }

    @Test("with no bookmarks: the toggle reads Bookmark this page, the empty text is Android's, no row is listed")
    func noBookmarks() async throws {
        try await withSheet(rows: [], bookmarked: false) { tree in
            await tree.settle { _ in tree.element(Self.empty) != nil }

            #expect(tree.element(Self.toggle)?.label == "Bookmark this page")
            #expect(tree.element(Self.empty)?.label == "No bookmarks yet. Tap \u{201C}Bookmark this page\u{201D} to add one.")
            #expect(!tree.elements().contains { $0.identifier?.hasPrefix("bookmark_row_") == true })
            #expect(tree.labels().contains("A TITLE"))
            #expect(tree.labels().contains("Bookmarks"))
        }
    }

    @Test("with two bookmarks, the one on top bookmarked: Remove bookmark here; the rows in order with their captions, the second without a preview")
    func twoBookmarks() async throws {
        try await withSheet(rows: [Self.first, Self.second], bookmarked: true) { tree in
            await tree.settle { _ in tree.element("bookmark_row_2_4") != nil }

            #expect(tree.element(Self.toggle)?.label == "Remove bookmark here")
            #expect(tree.element(Self.empty) == nil)
            let first = try #require(tree.element("bookmark_row_0_0"))
            let second = try #require(tree.element("bookmark_row_2_4"))
            #expect(first.label == "Chapter 1 · ¶ 1")
            #expect(first.value == "It was a dark and stormy night.")
            #expect(second.label == "Chapter 3 · ¶ 5")
            #expect((second.value ?? "").isEmpty)
            let toggle = try #require(tree.element(Self.toggle))
            #expect(toggle.node.accessibilityFrame.maxY <= first.node.accessibilityFrame.minY)
            #expect(first.node.accessibilityFrame.maxY <= second.node.accessibilityFrame.minY)
            #expect(tree.element("bookmark_remove_0_0")?.label == "Remove")
            #expect(tree.element("bookmark_remove_2_4")?.label == "Remove")
        }
    }

    @Test("the toggle calls onToggle once; a × calls onRemove with its place and never onJump; a row calls onJump with its place")
    func controlsCallTheirClosures() async throws {
        let calls = Calls()
        try await withSheet(rows: [Self.first, Self.second], bookmarked: false, calls: calls) { tree in
            await tree.settle { _ in tree.element("bookmark_remove_2_4") != nil }

            _ = try #require(tree.element(Self.toggle)).node.accessibilityActivate()
            #expect(calls.all == [.toggle])

            _ = try #require(tree.element("bookmark_remove_2_4")).node.accessibilityActivate()
            #expect(calls.all == [.toggle, .remove(2, 4)])

            _ = try #require(tree.element("bookmark_row_0_0")).node.accessibilityActivate()
            #expect(calls.all == [.toggle, .remove(2, 4), .jump(0, 0)])

            // Not symmetric: chapter first, then paragraph.
            _ = try #require(tree.element("bookmark_row_2_4")).node.accessibilityActivate()
            #expect(calls.all == [.toggle, .remove(2, 4), .jump(0, 0), .jump(2, 4)])
        }
    }

    @Test("with 1,000 bookmarks the sheet settles, the toggle stays inside the window, the first row is there and the last is not made")
    func thousandBookmarks() async throws {
        let rows = (0..<1_000).map {
            BookmarkRow(
                id: Int64($0 + 1), chapterIndex: 0, paragraphIndex: $0, caption: "Chapter 1 · ¶ \($0 + 1)",
                preview: "Paragraph \($0 + 1) of a long book.")
        }
        try await withSheet(rows: rows, bookmarked: false) { tree in
            let settled = await tree.settle { _ in tree.element("bookmark_row_0_0") != nil }
            #expect(settled)

            let toggle = try #require(tree.element(Self.toggle))
            #expect(tree.window.bounds.contains(toggle.node.accessibilityFrame), "\(toggle.node.accessibilityFrame)")
            #expect(tree.element("bookmark_row_0_0") != nil)
            // Laid out lazily: the last row, far below the window, has not been made.
            #expect(tree.element("bookmark_row_0_999") == nil)
        }
    }
}
