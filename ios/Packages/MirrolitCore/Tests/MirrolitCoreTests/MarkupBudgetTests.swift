import Foundation
import Testing
@testable import MirrolitCore

/// A port of `MarkupBudgetTest.kt`.
@Suite struct MarkupBudgetTests {
    private let tag = MarkupBudget.TAG_WEIGHT
    private let attribute = MarkupBudget.ATTRIBUTE_WEIGHT
    private let item = MarkupBudget.ITEM_WEIGHT

    private func weight(_ s: String) -> Int64 { MarkupBudget.markupWeight(s.utf8) }
    private func refused(_ body: () throws -> Void) -> Bool {
        do { try body(); return false } catch { return error as? BookTooLargeException == BookTooLargeException(message: "Book is too large to open safely.") }
    }

    @Test("text weighs nothing, whatever is in it")
    func text() {
        #expect(weight("") == 0)
        #expect(weight("He said \"no / never\", and it's done.\n\tSo.") == 0)
        #expect(weight("<p>He said \"no\", and it's done.<p>") == 2 * tag)
    }

    @Test("every tag weighs, start or end, closed or not")
    func tags() {
        #expect(weight("<p>") == tag)
        #expect(weight("a<p>b<p>c<p>") == 3 * tag)
        #expect(weight("<p>a</p>") == 2 * tag + attribute, "an end tag has its slash")
        #expect(weight("<!---->a<!---->") == 2 * tag)
    }

    @Test("attributes weigh by what separates them")
    func attributes() {
        #expect(weight("<p class=\"calibre1\">some words here") == tag + 3 * attribute)
        #expect(weight("<p a b\nc\td>") == tag + 4 * attribute)
        #expect(weight("<p a='1'b>") == tag + 3 * attribute)
        #expect(weight("<p a\r\nb") == tag + 3 * attribute, "a return and a line feed are two")
        #expect(weight("<p a b") == tag + 2 * attribute, "a tag that never ends")
    }

    @Test("an angle bracket in a value does not hide the attributes around it")
    func bracketInValue() {
        #expect(weight("<p x=\">\" a b c>") == tag + 6 * attribute)
        #expect(weight("<p a b x=\"<\" c>") == 2 * tag + 6 * attribute)
    }

    @Test("bytes and characters weigh the same")
    func bytesAndCharacters() throws {
        let s = "<p class=\"\u{433}\u{43B}\u{430}\u{432}\u{430}\">\u{422}\u{435}\u{43A}\u{441}\u{442} one two</p>"
        let budget = MarkupBudget(limit: weight(s) / 2, held: 0)
        try budget.beforeTree(s)
        try budget.beforeTree(Data(s.utf8))
        let less = MarkupBudget(limit: weight(s) / 2 - 1, held: 0)
        #expect(refused { try less.beforeTree(s) })
        #expect(refused { try less.beforeTree(Data(s.utf8)) })
    }

    private func p(_ n: Int) -> String { String(repeating: "<p>", count: n) }

    @Test("a tree counts on top of the text, up to twice the limit, and only while it is there")
    func tree() throws {
        let budget = MarkupBudget(limit: 1000, held: 1000)
        for _ in 0..<3 { try budget.beforeTree(p(6)) } // 960
        #expect(refused { try budget.beforeTree(p(7)) })
    }

    /// Swift only.
    @Test("a tree has a limit of its own, which text and what is kept do not count against")
    func treeLimit() throws {
        let budget = MarkupBudget(limit: 1000, trees: 3 * tag, held: 900)
        try budget.beforeTree(p(3))
        #expect(refused { try budget.beforeTree(p(4)) })
        try budget.keep(1)
        try budget.beforeTree("<p><i>x<p>") // 480, and 160 for the i opened again
        #expect(refused { try budget.beforeReopening("<p><i>x<p>") })
        try budget.beforeReopening("<p><i>x</i><p>")
    }

    @Test("what is kept adds up and leaves less for the next tree")
    func kept() throws {
        let budget = MarkupBudget(limit: 2 * item + tag / 2, held: 0) // 208; with a tree 416
        try budget.keep(1)
        try budget.keep(1)
        try budget.beforeTree(p(1)) // 288 with it
        #expect(refused { try budget.beforeTree(p(2)) }) // 448
        #expect(refused { try budget.keep(2) }, "only what is held: no more than the limit")
    }

    @Test("what quotes repeat is there twice while the tree is, and its text stays")
    func repeats() throws {
        // 100 + 320 (the tree) + 2 * (2 * 40 characters + 64) = 708
        func budget(_ limit: Int64) throws -> MarkupBudget {
            let b = MarkupBudget(limit: limit, held: 100)
            try b.beforeTree(p(2))
            return b
        }
        try budget(354).beforeRepeats(items: 1, chars: 40)
        #expect(refused { try budget(353).beforeRepeats(items: 1, chars: 40) }, "with the tree")
        let withoutTree = MarkupBudget(limit: 244, held: 100)
        try withoutTree.beforeRepeats(items: 1, chars: 40)
        #expect(refused { try withoutTree.keep(2) }, "the text stays") // 180 + 128
        #expect(refused { try MarkupBudget(limit: 243, held: 100).beforeRepeats(items: 1, chars: 40) }, "alone")
    }

    @Test("a text already over the limit is refused before any tree")
    func overAlready() {
        #expect(refused { try MarkupBudget(limit: 999, held: 1000).beforeTree("") })
    }

    @Test("a text cut into pieces weighs by its tags")
    func pieces() throws {
        try MarkupBudget(limit: item, held: 0).beforeSplit("a<mbp:pagebreak>b<mbp:pagebreak>")
        #expect(refused { try MarkupBudget(limit: item - 1, held: 0).beforeSplit("a<mbp:pagebreak>b<mbp:pagebreak>") })
    }

    /// Swift only: an overflowing sum traps in Swift; a count this size must be a refusal.
    @Test("counts too large for a number are refused, not trapped on")
    func overflow() {
        #expect(refused { try MarkupBudget(limit: 1000, held: 0).beforeRepeats(items: .max, chars: .max) })
        #expect(refused { try MarkupBudget(limit: .max / 4, held: 0).beforeRepeats(items: .max, chars: .max) })
    }
}
