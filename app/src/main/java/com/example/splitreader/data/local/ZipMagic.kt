package com.example.splitreader.data.local

import java.io.File
import java.io.IOException

/**
 * Whether the file begins with the ZIP magic "PK", as every EPUB does.
 * @throws IOException when the file cannot be read: that says nothing about what it is.
 */
@Throws(IOException::class)
internal fun File.startsLikeZip(): Boolean =
    inputStream().use { it.read() == 'P'.code && it.read() == 'K'.code }
