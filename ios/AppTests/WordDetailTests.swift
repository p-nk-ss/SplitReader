import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The saved word's detail (WordsDetailPane.kt `WordDetail`) and the note sheet (`NoteDialog`, a
/// sheet here: the plan's "Differs from Android" 10), hosted at phone size: what they show, what
/// their controls call, and Review Focus 5's book and long context.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WordDetailTests {
    private static let size = CGSize(width: 393, height: 852)

    /// What the closures were called with, in order.
    final class Calls {
        var all: [String] = []
    }

    private static func word(
        context: String = "Run, run", title: String = "The River Crossing", bookUri: String? = "book",
        note: String? = nil, partOfSpeech: String? = nil
    ) -> SavedWord {
        SavedWord(
            id: 2, word: "run", partOfSpeech: partOfSpeech, sourceLang: "en", targetLang: "ru", translation: "бежать",
            bookUri: bookUri, bookTitle: title, chapterIndex: 2, paragraphIndex: 7, contextSnippet: context,
            note: note, savedAt: 0)
    }

    private static func withDetail(
        _ word: SavedWord, palette: ReaderPalette = .of(.PAPER), calls: Calls = Calls(),
        _ body: (HostedTree) async throws -> Void
    ) async throws {
        let view = WordDetailView(
            word: word, palette: palette, onAddNote: { calls.all.append("note") },
            onPronounce: { calls.all.append("pronounce") }, onDelete: { calls.all.append("delete") })
        try await HostedTree.host(UIHostingController(rootView: view), size: size) { tree in
            await tree.settle { $0.contains { $0.identifier == "word_detail_delete" } }
            try await body(tree)
        }
    }

    private static func withSheet(
        note: String?, calls: Calls = Calls(), _ body: (HostedTree) async throws -> Void
    ) async throws {
        let sheet = WordNoteSheet(note: note, palette: .of(.PAPER)) { calls.all.append("save:\($0)") }
        try await HostedTree.host(UIHostingController(rootView: sheet), size: size) { tree in
            await tree.settle { $0.contains { $0.identifier == "word_note_save" } }
            try await body(tree)
        }
    }

    // MARK: - The detail

    @Test("a full word: EN, run, бежать under RU, the quoted context, the book line, no note, no part of speech")
    func fullWord() async throws {
        try await Self.withDetail(Self.word(partOfSpeech: "verb")) { tree in
            #expect(tree.element("word_detail_language")?.label == "EN")
            #expect(tree.element("word_detail_word")?.label == "run")
            let target = try #require(tree.element("word_detail_target_language"))
            let translation = try #require(tree.element("word_detail_translation"))
            #expect(target.label == "RU")
            #expect(translation.label == "бежать")
            #expect(target.node.accessibilityFrame.maxY <= translation.node.accessibilityFrame.minY)
            #expect(tree.element("word_detail_context")?.label == "\"Run, run\"")
            #expect(tree.element("word_detail_book")?.label == "The River Crossing · ch. 3")
            #expect(tree.element("word_detail_note") == nil)
            #expect(!tree.labels().contains { $0.contains("verb") })
        }
    }

    @Test("the language chip is the palette's onAccent on its accent, for every palette")
    func chipColors() {
        for key in ReaderThemeKey.allCases {
            let palette = ReaderPalette.of(key)
            let colors = WordDetailView.chipColors(palette)
            #expect(colors.text == palette.onAccent, "\(key)")
            #expect(colors.fill == palette.accent, "\(key)")
        }
    }

    /// The user's answer of 2026-12-19: on Paper the chip's text is white (the bg read 3.95:1).
    @Test("on Paper the chip's text is drawn white, not in the palette's bg")
    func chipDrawnOnPaper() async throws {
        try await Self.withDetail(Self.word(), palette: .of(.PAPER)) { tree in
            let chip = try #require(tree.element("word_detail_language"))
            let frame = tree.window.convert(chip.node.accessibilityFrame, from: nil)
            #expect(Self.whitePixels(Self.pixels(tree.window, in: Self.insideCapsule(frame))) > 0)
        }
    }

    /// Pixels drawn pure white (each channel 250 or more): no palette colour is, so only text in
    /// `onAccent` on a light palette.
    static func whitePixels(_ pixels: [RGB]) -> Int {
        pixels.filter { $0.r >= 250 && $0.g >= 250 && $0.b >= 250 }.count
    }

    /// A band through the middle of a capsule or rounded shape at `frame`, its round ends left out: only
    /// the shape's fill and what is drawn on it, never the (possibly white) ground around it.
    static func insideCapsule(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + frame.height / 2, y: frame.midY - 3, width: frame.width - frame.height, height: 6)
    }

    /// The chip as drawn on Night: its text pixels are the palette's bg (dark), not white (2.6:1).
    @Test("on Night the chip's text is drawn in the palette's bg, not white")
    func chipDrawnOnNight() async throws {
        let night = ReaderPalette.of(.NIGHT)
        try await Self.withDetail(Self.word(), palette: night) { tree in
            let chip = try #require(tree.element("word_detail_language"))
            let frame = tree.window.convert(chip.node.accessibilityFrame, from: nil)
            let pixels = Self.pixels(tree.window, in: frame.insetBy(dx: 1, dy: 1))
            let accent = Self.rgb(night.accent)
            // The pixel least like the fill is the text's own colour (or nearest it, antialiased).
            let text = try #require(pixels.max { Self.distance($0, accent) < Self.distance($1, accent) })
            #expect(Self.distance(text, Self.rgb(night.bg)) < Self.distance(text, Self.rgb(.white)), "\(text)")
            #expect(Self.distance(text, Self.rgb(night.bg)) < 80, "\(text)")
        }
    }

    typealias RGB = (r: Double, g: Double, b: Double)

    static func rgb(_ color: UIColor) -> RGB {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r) * 255, Double(g) * 255, Double(b) * 255)
    }

    static func distance(_ a: RGB, _ b: RGB) -> Double {
        ((a.r - b.r) * (a.r - b.r) + (a.g - b.g) * (a.g - b.g) + (a.b - b.b) * (a.b - b.b)).squareRoot()
    }

    /// `rect` of the window as drawn on screen, as sRGB pixels.
    static func pixels(_ window: UIWindow, in rect: CGRect) -> [RGB] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            window.drawHierarchy(
                in: CGRect(origin: CGPoint(x: -rect.minX, y: -rect.minY), size: window.bounds.size),
                afterScreenUpdates: true)
        }
        guard let cg = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        let (w, h) = (cg.width, cg.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return [] }
        return stride(from: 0, to: bytes.count, by: 4).map {
            (Double(bytes[$0]), Double(bytes[$0 + 1]), Double(bytes[$0 + 2]))
        }
    }

    @Test("bookLine: the title and the chapter counted from 1")
    func bookLine() {
        #expect(WordDetailView.bookLine(Self.word()) == "The River Crossing · ch. 3")
    }

    @Test("the actions: Add note and Delete, side by side, each at least 44 pt tall")
    func actions() async throws {
        try await Self.withDetail(Self.word()) { tree in
            let add = try #require(tree.element("word_detail_add_note"))
            let delete = try #require(tree.element("word_detail_delete"))
            #expect(add.label == "Add note")
            #expect(delete.label == "Delete")
            #expect(add.traits.contains(.button))
            #expect(delete.traits.contains(.button))
            #expect(add.node.accessibilityFrame.height >= 44)
            #expect(delete.node.accessibilityFrame.height >= 44)
            #expect(add.node.accessibilityFrame.maxX <= delete.node.accessibilityFrame.minX)
        }
    }

    @Test("Pronounce: labelled Pronounce, at least 44 pt tall, between Add note and Delete")
    func pronounceChip() async throws {
        try await Self.withDetail(Self.word()) { tree in
            let pronounce = try #require(tree.element("word_detail_pronounce"))
            #expect(pronounce.label == "Pronounce")
            #expect(pronounce.node.accessibilityFrame.height >= 44)
            let row = ["word_detail_add_note", "word_detail_pronounce", "word_detail_delete"]
            let byX = tree.elements().filter { row.contains($0.identifier ?? "") }
                .sorted { $0.node.accessibilityFrame.minX < $1.node.accessibilityFrame.minX }
                .compactMap(\.identifier)
            #expect(byX == row)
        }
    }

    @Test("Pronounce calls onPronounce once, and neither onAddNote nor onDelete")
    func pronounceActivation() async throws {
        let calls = Calls()
        try await Self.withDetail(Self.word(), calls: calls) { tree in
            _ = try #require(tree.element("word_detail_pronounce")).node.accessibilityActivate()
            #expect(calls.all == ["pronounce"])
        }
    }

    @Test("a blank context and a blank title show neither; a blank note shows no note")
    func blanks() async throws {
        try await Self.withDetail(Self.word(context: "  ", title: "  ", note: "  ")) { tree in
            // A precondition: the detail is there, so the absences below are not of an empty tree.
            _ = try #require(tree.element("word_detail_word"))
            #expect(tree.element("word_detail_context") == nil)
            #expect(tree.element("word_detail_book") == nil)
            #expect(tree.element("word_detail_note") == nil)
        }
    }

    @Test("a note shows as the note card, labelled with the note")
    func note() async throws {
        try await Self.withDetail(Self.word(note: "remember")) { tree in
            #expect(tree.element("word_detail_note")?.label == "remember")
        }
    }

    @Test("Add note calls onAddNote once, Delete calls onDelete once, a tap on the note calls onAddNote")
    func activations() async throws {
        let calls = Calls()
        try await Self.withDetail(Self.word(note: "remember"), calls: calls) { tree in
            _ = try #require(tree.element("word_detail_add_note")).node.accessibilityActivate()
            #expect(calls.all == ["note"])
            _ = try #require(tree.element("word_detail_delete")).node.accessibilityActivate()
            #expect(calls.all == ["note", "delete"])
            _ = try #require(tree.element("word_detail_note")).node.accessibilityActivate()
            #expect(calls.all == ["note", "delete", "note"])
        }
    }

    /// Review Focus 5: a hard-deleted book leaves `bookUri` nil and keeps its title.
    @Test("a word whose book is gone (bookUri nil) still shows the book line")
    func bookGone() async throws {
        try await Self.withDetail(Self.word(bookUri: nil)) { tree in
            #expect(tree.element("word_detail_book")?.label == "The River Crossing · ch. 3")
        }
    }

    @Test("a 300-character context keeps to 4 lines")
    func longContext() async throws {
        let context = String(repeating: "word ", count: 60)
        try await Self.withDetail(Self.word(context: context)) { tree in
            let element = try #require(tree.element("word_detail_context"))
            let font = ChromeFonts.serifUIFont(
                14, weight: .regular, italic: true, traits: UITraitCollection(preferredContentSizeCategory: .large))
            #expect(element.node.accessibilityFrame.height <= font.lineHeight * 4 + 1)
            #expect(element.node.accessibilityFrame.height > font.lineHeight * 3)
        }
    }

    // MARK: - The sheet

    @Test("the sheet with no note: Edit note, the placeholder, an empty field at least 120 pt tall")
    func sheetEmpty() async throws {
        try await Self.withSheet(note: nil) { tree in
            #expect(tree.labels().contains("Edit note"))
            #expect(tree.element("word_note_placeholder")?.label == "Write your note…")
            let field = try #require(tree.element("word_note_field"))
            #expect((field.value ?? "").isEmpty)
            #expect(field.node.accessibilityFrame.height >= 120)
        }
    }

    @Test("the sheet with a note: the field holds it, no placeholder, Save hands it on once")
    func sheetSave() async throws {
        let calls = Calls()
        try await Self.withSheet(note: "a", calls: calls) { tree in
            #expect(tree.element("word_note_field")?.value == "a")
            #expect(tree.element("word_note_placeholder") == nil)

            _ = try #require(tree.element("word_note_save")).node.accessibilityActivate()

            #expect(calls.all == ["save:a"])
        }
    }

    @Test("Cancel calls nothing")
    func sheetCancel() async throws {
        let calls = Calls()
        try await Self.withSheet(note: "a", calls: calls) { tree in
            let cancel = try #require(tree.element("word_note_cancel"))
            #expect(cancel.label == "Cancel")
            _ = cancel.node.accessibilityActivate()
            await tree.settle(passes: 20)

            #expect(calls.all.isEmpty)
        }
    }
}
