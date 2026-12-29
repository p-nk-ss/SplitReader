package com.example.splitreader.domain.parser.util

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

class CiphertextTest {
    private val page = """<?xml version="1.0"?><html><head><title>Глава</title></head><body><p>Он пришёл. 他来了。</p></body></html>"""

    @Test
    fun `random bytes are ciphertext, whatever they begin with`() {
        val starts = listOf("", "<", "<?xml", "<html><p>").map { it.toByteArray() } +
            listOf(byteArrayOf(0xEF.toByte(), 0xBB.toByte(), 0xBF.toByte()), byteArrayOf(0xFF.toByte(), 0xFE.toByte()), byteArrayOf(0xFE.toByte(), 0xFF.toByte()))
        val missed = starts.flatMap { start -> (1..300).filterNot { looksEncrypted(start + Random(it).nextBytes(1500)) }.map { "${start.toList()} $it" } }
        assertEquals(emptyList<String>(), missed)
    }

    @Test
    fun `most of the shortest ciphertexts are told too`() {
        val found = (1..1000).count { looksEncrypted(Random(it).nextBytes(48)) }
        assertTrue("$found of 1000", found > 950)
    }

    @Test
    fun `markup is not, in any encoding and after anything that may stand before it`() {
        for (charset in listOf("UTF-8", "UTF-16LE", "UTF-16BE", "UTF-16", "windows-1251", "Shift_JIS", "ISO-2022-JP").map(::charset)) {
            for (before in listOf("", "\uFEFF", "\r\n\t  \u000C", "<!-- a comment, \u0001 -->\n".repeat(3))) {
                assertFalse("$charset after '$before'", looksEncrypted((before + page).toByteArray(charset)))
            }
        }
    }

    @Test
    fun `a long page in Cyrillic or Chinese UTF-16 is not`() {
        for (text in listOf("Он пришёл домой поздно. ", "他来了又走了丁上下不与世界")) {
            for (charset in listOf(Charsets.UTF_16LE, Charsets.UTF_16BE)) assertFalse(looksEncrypted(("<html><body><p>" + text.repeat(500)).toByteArray(charset)))
        }
    }

    @Test
    fun `text with no tag, nothing at all and a page with a few stray control bytes are not`() {
        assertFalse(looksEncrypted("Just some text, not a page.".toByteArray()))
        assertFalse(looksEncrypted("Привет".toByteArray(charset("windows-1251"))))
        assertFalse(looksEncrypted(ByteArray(0)))
        assertFalse(looksEncrypted("<p>A\u0001 page with\u0002 dirt in it, as old converters left it behind.</p>".toByteArray()))
        assertFalse("cut off by zeros", looksEncrypted("<p>A page</p>".toByteArray() + ByteArray(3000)))
    }
}
