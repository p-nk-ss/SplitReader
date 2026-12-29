package com.example.splitreader.domain.usecase

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Log
import com.example.splitreader.domain.CrashReporter
import com.example.splitreader.domain.model.ParseResult
import com.example.splitreader.domain.parser.BookParser
import com.example.splitreader.domain.parser.util.BookTooLargeException
import com.example.splitreader.domain.parser.util.readUpTo
import com.example.splitreader.domain.parser.util.selectParser
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import java.io.IOException
import javax.inject.Inject
import kotlin.coroutines.cancellation.CancellationException

/**
 * Resolves the book format by asking each registered [BookParser] whether it [BookParser.canParse]
 * the file (name, MIME type, and a small header peek), then delegates to the highest-priority match
 * (see [selectParser]). Adding a format requires no change here — just a new parser in the registry.
 * Emits [ParseResult].
 */
class ParseBookUseCase @Inject constructor(
    private val parsers: Set<@JvmSuppressWildcards BookParser>,
    @ApplicationContext private val context: Context,
    private val crashReporter: CrashReporter,
) {
    /** Parses the book at [uri], emitting loading → success/error. Runs on [Dispatchers.IO]. */
    operator fun invoke(uri: Uri): Flow<ParseResult> = flow {
        emit(ParseResult.Loading)
        try {
            val fileName = getFileName(uri) ?: uri.lastPathSegment ?: ""
            val mimeType = context.contentResolver.getType(uri) ?: ""
            val header = readHeaderBytes(uri, 256)

            Log.d("PARSER", "File: $fileName, MIME: $mimeType, parsers: ${parsers.size}")

            val parser = selectParser(parsers, fileName, mimeType, header)
                ?: throw IllegalArgumentException(
                    "Unsupported format: $fileName\nSupported: " +
                        parsers.flatMap { it.supportedExtensions }
                            .distinct()
                            .joinToString(", ") { ".$it" }
                )

            // The budgets are estimates; past them the parser has let go of everything by the time the
            // error is here, its temp files included. Nowhere else: an error elsewhere is not the book's.
            val book = try {
                parser.parse(uri, context)
            } catch (e: OutOfMemoryError) {
                throw BookTooLargeException("Book is too large to open safely.", e)
            }
            emit(ParseResult.Success(book))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.e("PARSER", "Parse error: ${e.message}", e)
            crashReporter.recordNonFatal(e, "Book parse failed")
            emit(ParseResult.Error(friendlyMessage(e)))
        }
    }.flowOn(Dispatchers.IO)

    /**
     * Disk-full while streaming a book's pictures to a temp file surfaces as a raw
     * `IOException("No space left on device")` (the OS's ENOSPC message) -- too technical to show
     * as-is. Every other parser exception already carries its own user-facing [Exception.message]
     * (see [com.example.splitreader.domain.parser.util.BookTooLargeException] and friends), so this
     * is the one case needing translation here.
     */
    private fun friendlyMessage(e: Exception): String = when {
        e is IOException && e.message?.contains("No space left on device", ignoreCase = true) == true ->
            "Not enough free space to open this book."
        else -> e.message ?: "Failed to open book"
    }

    private fun getFileName(uri: Uri): String? {
        var name: String? = null
        context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
            val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (cursor.moveToFirst() && nameIndex >= 0) {
                name = cursor.getString(nameIndex)
            }
        }
        return name
    }

    /** Reads the first [byteCount] bytes (or fewer) of the file for magic-byte format detection. */
    private fun readHeaderBytes(uri: Uri, byteCount: Int): ByteArray =
        context.contentResolver.openInputStream(uri)?.use { stream ->
            readUpTo(stream, byteCount)
        } ?: ByteArray(0)
}
