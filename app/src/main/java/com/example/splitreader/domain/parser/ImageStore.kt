package com.example.splitreader.domain.parser

import android.content.Context
import com.example.splitreader.domain.parser.util.StagedFiles
import com.example.splitreader.domain.parser.util.stableId
import java.io.File

/**
 * The picture file names given out in ONE parse. A name depends only on the book's bytes and the order
 * its pictures are first met in, never on what is on disk: books are parsed again on every open, and an
 * owned book's pictures are found by these names.
 */
class PictureNames {
    /** File name -> the picture that has it: its full path in the archive, or its FB2 binary id. */
    private val owners = HashMap<String, String>()

    /**
     * `<sanitized baseName>.<extension>`, as long as no other [source] of this parse has that name (two
     * folders with a `fig1.png`, names in a script [baseName] cannot keep, names equal in the first 100
     * characters). Then a short hash of [source] goes in, and only this later picture's name changes.
     */
    fun nameFor(baseName: String, extension: String, source: String): String {
        val safe = baseName.replace(Regex("[^A-Za-z0-9._-]"), "_").take(MAX_BASE).ifBlank { "img" }
        var name = "$safe.$extension"
        var attempt = 0
        while (owners.getOrPut(name) { source } != source) {
            val hash = stableId(if (attempt == 0) source else "$source#$attempt")
            name = "${safe.take(MAX_BASE - 1 - hash.length)}_$hash.$extension"
            attempt++
        }
        return name
    }

    private companion object {
        const val MAX_BASE = 100
    }
}

/**
 * Saves extracted inline-illustration bytes to `filesDir/images` so the reader can display them by
 * path (same scheme covers use). Format is sniffed from magic bytes; all failures are swallowed so a
 * bad image can never break a parse.
 */
object ImageStore {

    /** Sniffs an image extension from magic bytes (jpg/png/gif/webp); defaults to jpg. */
    fun sniffExtension(bytes: ByteArray): String = when {
        bytes.size >= 3 && bytes[0].toInt() and 0xFF == 0xFF && bytes[1].toInt() and 0xFF == 0xD8 -> "jpg"
        bytes.size >= 4 && bytes[0].toInt() and 0xFF == 0x89 && bytes[1].toInt().toChar() == 'P' -> "png"
        bytes.size >= 3 && bytes[0].toInt().toChar() == 'G' && bytes[1].toInt().toChar() == 'I' -> "gif"
        bytes.size >= 12 && bytes[0].toInt().toChar() == 'R' && bytes[1].toInt().toChar() == 'I' &&
            bytes[8].toInt().toChar() == 'W' && bytes[9].toInt().toChar() == 'E' -> "webp"
        else -> "jpg"
    }

    /**
     * The file for a picture held in memory, `filesDir/images/<name>` (see [PictureNames.nameFor]),
     * without writing it; creates the directory. [source] identifies the picture within its book.
     */
    fun targetFile(context: Context, bytes: ByteArray, baseName: String, names: PictureNames, source: String): File =
        File(imagesDir(context), names.nameFor(baseName, sniffExtension(bytes), source))

    private fun imagesDir(context: Context) = File(context.filesDir, "images").apply { mkdirs() }

    /**
     * A picture already on disk (an EPUB entry streamed out of the zip), copied -- never loaded whole --
     * into a temp file staged in [staged] for `filesDir/images/<name>`. The name comes from [names], where
     * [sourceName] -- the entry's full path -- tells this picture from others of its [baseName].
     * With [move] the caller gives [source] up: it is renamed into the temp where the file system
     * allows (no second copy of every picture on disk) and copied otherwise; [source] may be gone after.
     * Returns that final path (filled only when [staged] commits; when the copy fails but an earlier
     * parse's file of this same picture is still there, that file stays), or null if [source] is empty or there
     * is nothing to show; the owned file at the final path is never touched here.
     */
    fun stage(
        context: Context,
        source: File,
        baseName: String,
        staged: StagedFiles,
        move: Boolean = false,
        names: PictureNames = PictureNames(),
        sourceName: String = source.path,
    ): String? = try {
        if (source.length() == 0L) {
            null
        } else {
            val file = File(imagesDir(context), names.nameFor(baseName, sniffExtension(header(source)), sourceName))
            // A rename is free; it fails (false) across mounts -- cacheDir and filesDir need not share one.
            file.takeIf { f -> staged.stage(f, isSame = { StagedFiles.sameContent(source, it) }) { temp -> if (!move || !source.renameTo(temp)) source.copyTo(temp) } }?.absolutePath
        }
    } catch (e: Exception) {
        staged.noteLost(e)
        null
    }

    /** The first bytes of [file] — enough for [sniffExtension] and an SVG/XML check. */
    fun header(file: File): ByteArray = file.inputStream().use { com.example.splitreader.domain.parser.util.readUpTo(it, 12) }
}
