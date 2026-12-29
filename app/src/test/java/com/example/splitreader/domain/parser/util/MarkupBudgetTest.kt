package com.example.splitreader.domain.parser.util

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class MarkupBudgetTest {
    private val tag = MarkupBudget.TAG_WEIGHT
    private val attribute = MarkupBudget.ATTRIBUTE_WEIGHT
    private val item = MarkupBudget.ITEM_WEIGHT

    private fun weight(s: String): Long = MarkupBudget.markupWeight(s.length) { s[it].code }

    @Test
    fun `text weighs nothing, whatever is in it`() {
        assertEquals(0, weight(""))
        assertEquals(0, weight("He said \"no / never\", and it's done.\n\tSo."))
        assertEquals(2 * tag, weight("<p>He said \"no\", and it's done.<p>"))
    }

    @Test
    fun `every tag weighs, start or end, closed or not`() {
        assertEquals(tag, weight("<p>"))
        assertEquals(3 * tag, weight("a<p>b<p>c<p>"))
        assertEquals("an end tag has its slash", 2 * tag + attribute, weight("<p>a</p>"))
        assertEquals(2 * tag, weight("<!---->a<!---->"))
    }

    @Test
    fun `attributes weigh by what separates them`() {
        assertEquals(tag + 3 * attribute, weight("<p class=\"calibre1\">some words here"))
        assertEquals(tag + 4 * attribute, weight("<p a b\nc\td>"))
        assertEquals(tag + 3 * attribute, weight("<p a='1'b>"))
        assertEquals("a tag that never ends", tag + 2 * attribute, weight("<p a b"))
    }

    @Test
    fun `an angle bracket in a value does not hide the attributes around it`() {
        assertEquals(tag + 6 * attribute, weight("<p x=\">\" a b c>"))
        assertEquals(2 * tag + 6 * attribute, weight("<p a b x=\"<\" c>"))
    }

    @Test
    fun `bytes and characters weigh the same`() {
        val s = "<p class=\"\u0433\u043b\u0430\u0432\u0430\">\u0422\u0435\u043a\u0441\u0442 one two</p>"
        val budget = MarkupBudget(limit = weight(s), held = 0)
        budget.beforeTree(s)
        budget.beforeTree(s.toByteArray())
        val less = MarkupBudget(limit = weight(s) - 1, held = 0)
        assertThrows(BookTooLargeException::class.java) { less.beforeTree(s) }
        assertThrows(BookTooLargeException::class.java) { less.beforeTree(s.toByteArray()) }
    }

    @Test
    fun `a tree counts on top of the text, and only while it is there`() {
        val budget = MarkupBudget(limit = 1000 + tag, held = 1000)
        repeat(3) { budget.beforeTree("<p>") }
        assertThrows(BookTooLargeException::class.java) { budget.beforeTree("<p><p>") }
    }

    @Test
    fun `what is kept adds up and leaves less for the next tree`() {
        val budget = MarkupBudget(limit = tag + 2 * item, held = 0)
        budget.keep(1)
        budget.keep(1)
        budget.beforeTree("<p>")
        assertThrows(BookTooLargeException::class.java) { budget.beforeTree("<p a>") }
        assertThrows(BookTooLargeException::class.java) { budget.keep(10) }
    }

    @Test
    fun `a text cut into pieces weighs by its tags`() {
        MarkupBudget(limit = 2 * item, held = 0).beforeSplit("a<mbp:pagebreak>b<mbp:pagebreak>")
        assertThrows(BookTooLargeException::class.java) {
            MarkupBudget(limit = 2 * item - 1, held = 0).beforeSplit("a<mbp:pagebreak>b<mbp:pagebreak>")
        }
    }
}
