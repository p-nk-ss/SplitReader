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
        _ word: SavedWord, calls: Calls = Calls(), _ body: (HostedTree) async throws -> Void
    ) async throws {
        let view = WordDetailView(
            word: word, onAddNote: { calls.all.append("note") }, onDelete: { calls.all.append("delete") })
        try await HostedTree.host(UIHostingController(rootView: view), size: size) { tree in
            await tree.settle { $0.contains { $0.identifier == "word_detail_delete" } }
            try await body(tree)
        }
    }

    private static func withSheet(
        note: String?, calls: Calls = Calls(), _ body: (HostedTree) async throws -> Void
    ) async throws {
        let sheet = WordNoteSheet(note: note) { calls.all.append("save:\($0)") }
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
            #expect(add.node.accessibilityFrame.height >= 44)
            #expect(delete.node.accessibilityFrame.height >= 44)
            #expect(add.node.accessibilityFrame.maxX <= delete.node.accessibilityFrame.minX)
        }
    }

    @Test("a blank context and a blank title show neither; a blank note shows no note")
    func blanks() async throws {
        try await Self.withDetail(Self.word(context: "  ", title: "  ", note: "  ")) { tree in
            #expect(tree.element("word_detail_word") != nil)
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
