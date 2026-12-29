package com.example.splitreader.domain.parser

import android.content.Context
import android.net.Uri
import com.example.splitreader.domain.CrashReporter
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.Chapter
import com.example.splitreader.domain.model.ChapterImage
import com.example.splitreader.domain.model.EarlierChapter
import com.example.splitreader.domain.model.EarlierLayout
import com.example.splitreader.domain.model.EarlierParagraphs
import com.example.splitreader.domain.parser.util.MAX_DECOMPRESSED
import com.example.splitreader.domain.parser.util.MarkupBudget
import com.example.splitreader.domain.parser.util.StagedFiles
import com.example.splitreader.domain.parser.util.effectiveMaxDecompressed
import com.example.splitreader.domain.parser.util.looksEncrypted
import com.example.splitreader.domain.parser.util.readZipEntries
import com.example.splitreader.domain.parser.util.stableId
import com.example.splitreader.domain.parser.util.sweepStaleSpillDirs
import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.parser.Parser
import java.io.File
import javax.inject.Inject
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.ensureActive

class EpubParser @Inject constructor(
    private val crashReporter: CrashReporter,
) : BookParser {

    /** Built by hand (tests): nothing is reported. */
    constructor() : this(CrashReporter.NONE)

    override val supportedExtensions = listOf("epub")
    override val priority = 10

    companion object {
        private const val SPILL_PREFIX = "epub-"
        private const val STALE_SPILL_AGE_MILLIS = 60 * 60 * 1000L // 1 hour
        private const val ENCRYPTION_XML = "META-INF/encryption.xml"

        /** Not protection: these only keep a font from being taken out of the book (IDPF's and Adobe's). */
        private val FONT_OBFUSCATION = setOf("http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC")
    }

    /** The process heap limit the memory budget is derived from; a seam so tests can simulate a small heap. */
    internal var heapLimit: () -> Long = { Runtime.getRuntime().maxMemory() }

    /** A seam so tests can control "now" for the stale-spill-dir sweep without real file-system timing. */
    internal var nowMillis: () -> Long = System::currentTimeMillis

    /** Test seam: name of the temp file a picture is staged in next to its final [File]. */
    internal var tempNameFor: (target: File) -> String = StagedFiles.DEFAULT_TEMP_NAME

    /** Test seam: runs once every picture and the cover are written, just before the parse succeeds. */
    internal var afterPictures: suspend () -> Unit = {}

    override fun canParse(fileName: String, mimeType: String, header: ByteArray): Boolean =
        fileName.endsWith(".epub", ignoreCase = true) ||
            mimeType.contains("epub", ignoreCase = true) ||
            // EPUB's leading "mimetype" entry carries "application/epub+zip" near the start.
            String(header, Charsets.ISO_8859_1).contains("epub", ignoreCase = true)

    private data class OpfData(
        val title: String,
        val author: String,
        val spineIds: List<String>,
        val manifestMap: Map<String, String>,
        val coverHref: String?,
        val navItemIds: Set<String>,
        val description: String?,
    )

    override suspend fun parse(uri: Uri, context: Context): Book {
        // Pictures are streamed out of the zip into a scratch folder (see readZipEntries) and copied
        // to their final place from there, so only the book's text is ever held in memory.
        val spillDir = File(context.cacheDir, "$SPILL_PREFIX${java.util.UUID.randomUUID()}")
        // A parse that died mid-import (process death) never reaches the `finally` below and leaves
        // its folder behind forever; sweep ones old enough that no parse could still be using them.
        // This parse's own folder is excluded so a sweep never races a concurrent parse.
        sweepStaleSpillDirs(context.cacheDir, SPILL_PREFIX, STALE_SPILL_AGE_MILLIS, keep = spillDir, now = nowMillis())
        StagedFiles.sweepStale(context.filesDir)
        // EPUBs are re-parsed on every open and the final picture/cover paths are deterministic per
        // book URI -- an owned book's files ARE them. Everything is written to temp files and moved
        // into place only once the whole parse has succeeded; a failed or cancelled parse
        // (CancellationException included -- rethrown) only removes its own temps.
        val staged = StagedFiles(tempNameFor)
        try {
            val book = parse(uri, context, spillDir, staged)
            coroutineContext.ensureActive()
            val committed = staged.commit(book)
            staged.reportLost(crashReporter, "an EPUB")
            return committed
        } catch (e: Throwable) {
            staged.rollback()
            throw e
        } finally {
            spillDir.deleteRecursively()
        }
    }

    private suspend fun parse(uri: Uri, context: Context, spillDir: File, staged: StagedFiles): Book {
        val textExtensions = setOf("xml", "html", "xhtml", "opf", "ncx", "htm")
        val imageExtensions = setOf("jpg", "jpeg", "png", "gif", "webp", "svg")
        fun ext(name: String) = name.substringAfterLast('.').lowercase()

        // Text in memory, bounded by a heap fraction; pictures on disk; the whole book by the
        // zip-bomb bound MAX_DECOMPRESSED.
        // The zip is read whole before any chapter is looked at -- hundreds of MB for a big book --
        // so cancellation (the reader was closed, the book deleted) is checked as it streams.
        val caller = coroutineContext
        val memoryBudget = effectiveMaxDecompressed(heapLimit())
        val contents = context.contentResolver.openInputStream(uri)?.use { input ->
            readZipEntries(
                input,
                memoryBudget = memoryBudget,
                totalBudget = MAX_DECOMPRESSED,
                spillDir = spillDir,
                spill = { ext(it) in imageExtensions },
                beforeChunk = { caller.ensureActive() },
            ) { name -> ext(name) in textExtensions || ext(name) in imageExtensions }
        } ?: throw IllegalStateException("Cannot open file")
        val entryMap: Map<String, ByteArray> = contents.inMemory
        val imageMap: Map<String, File> = contents.onDisk
        // Asked before every tree that is built, of a chapter or of the book's own XML files.
        val budget = MarkupBudget(memoryBudget, held = entryMap.values.sumOf { it.size.toLong() })

        val containerXml = entryMap["META-INF/container.xml"]
            ?: entryMap.entries.firstOrNull { it.key.equals("META-INF/container.xml", ignoreCase = true) }?.value
            ?: throw IllegalStateException("Invalid EPUB: missing META-INF/container.xml")
        budget.beforeTree(containerXml)
        val rootfilePath = parseContainerXml(containerXml)

        val opfContent = entryMap[rootfilePath]
            ?: entryMap.entries.firstOrNull { it.key.equals(rootfilePath, ignoreCase = true) }?.value
            ?: throw IllegalStateException("Invalid EPUB: missing $rootfilePath")
        budget.beforeTree(opfContent)
        val opf = parseOpf(opfContent)

        val opfDir = rootfilePath.substringBeforeLast('/', "").let {
            if (it.isEmpty()) "" else "$it/"
        }

        val spineDocs = spineDocs(opf, opfDir, entryMap.keys)
        val encryptionXml = entryMap[ENCRYPTION_XML]
            ?: entryMap.entries.firstOrNull { it.key.equals(ENCRYPTION_XML, ignoreCase = true) }?.value
        if (encryptionXml != null) {
            budget.beforeTree(encryptionXml)
            val encrypted = encryptedFiles(encryptionXml)
            // Listed is not enough: the list may have outlived the protection.
            if (spineDocs.any { it.entry in encrypted && looksEncrypted(entryMap.getValue(it.entry)) }) {
                throw IllegalStateException("This EPUB is DRM-protected and can't be opened.")
            }
        }

        val bookHash = stableId(uri.toString())
        val chapters = mutableListOf<Chapter>()
        // The chapters of versionCode 32: those of the files it found, by their names as written.
        val earlier = mutableListOf<EarlierChapter>()
        var hadPictures = false
        val coverKeyThen = opf.coverHref?.let { pathsOf(opfDir, it).last() }
        // The covers it took for pictures: they are the book when there is nothing else in it.
        val shownCovers = mutableListOf<() -> String?>()
        // Images from image-only files (plates, cover/title pages). They never become chapters:
        // that would renumber the chapters of every book with an image cover page, and saved
        // positions, bookmarks and excerpts address chapters by index. They open the next chapter.
        val pendingImages = mutableListOf<String>()
        fun leading(): List<ChapterImage> =
            pendingImages.map { ChapterImage(0, it, inLegacyLayout = false) }.also { pendingImages.clear() }
        // The library already shows the cover; an image-only cover page must not repeat it in chapter 1.
        val coverKey = opf.coverHref?.let { normalizePath(opfDir + decodeSrc(it)) }
        val fullCoverPath = opf.coverHref?.let { href -> if (opfDir.isEmpty()) href else "$opfDir$href" }
        val coverSource = opf.coverHref?.let { href -> resolveImage(href, opfDir, imageMap) ?: imageMap[fullCoverPath] }
        // One picture is staged once per parse however often it is used (an ornament under every
        // chapter heading was a temp copy per chapter), and its scratch file is moved into the temp
        // rather than copied -- so nothing may read that file again: what the SVG check needs is
        // remembered here. The cover's file is copied: saveCover reads it after the chapters.
        val stagedPictures = HashMap<File, String?>()
        val markupFiles = HashMap<File, Boolean>()
        val pictureNames = PictureNames()
        val entryNames = imageMap.entries.associate { (name, file) -> file to name }

        spineDocs.forEach { spineDoc ->
            coroutineContext.ensureActive()
            val html = entryMap.getValue(spineDoc.entry)
            budget.beforeTree(html)
            val result = HtmlChapterExtractor.parse(html, budget)
            budget.keep(result.itemCount)
            val contentDir = spineDoc.contentDir
            fun key(ref: HtmlChapterExtractor.ImageRef) = normalizePath(contentDir + decodeSrc(ref.src))
            /** The picture's file, if the reader shows it. */
            fun shown(ref: HtmlChapterExtractor.ImageRef): File? {
                val file = resolveImage(ref.src, contentDir, imageMap) ?: return null
                // The reader can't draw SVG; a newly collected one (title pages) would be an empty
                // slot. Images the old parser produced stay as they were (legacy layout).
                val isMarkup = markupFiles.getOrPut(file) {
                    try { ImageStore.header(file).firstOrNull() == '<'.code.toByte() } catch (_: java.io.IOException) { false }
                }
                if (!ref.inLegacyLayout && (key(ref).endsWith(".svg", true) || isMarkup)) return null
                return file
            }
            fun save(ref: HtmlChapterExtractor.ImageRef): String? {
                val file = shown(ref) ?: return null
                if (file in stagedPictures) return stagedPictures[file]
                return ImageStore.stage(
                    context, file, "${bookHash}_${key(ref).substringAfterLast('/')}", staged,
                    move = file != coverSource, names = pictureNames, sourceName = entryNames.getValue(file),
                ).also { stagedPictures[file] = it }
            }

            if (result.isImageOnly) {
                // The page may spell the cover's path unlike the manifest does: with a space for its plus,
                // or, on a page found only by the resolved href, in any way that leads to the same file.
                fun isCover(ref: HtmlChapterExtractor.ImageRef): Boolean {
                    if (key(ref) == coverKey) return true
                    if (coverSource == null) return false
                    val spelledAlike = !spineDoc.asWritten ||
                        pathsOf(contentDir, ref.src).last() == pathsOf(opfDir, opf.coverHref).last()
                    return spelledAlike && resolveImage(ref.src, contentDir, imageMap) == coverSource
                }
                val (covers, pictures) = result.imageRefs.partition(::isCover)
                pictures.mapNotNullTo(pendingImages) { save(it) }
                // versionCode 32 knew the cover only by the very path, a plus read as a space in both.
                val hadPicture = { ref: HtmlChapterExtractor.ImageRef ->
                    spineDoc.asWritten && pathsOf(contentDir, ref.src).last() != coverKeyThen && shown(ref) != null
                }
                if (result.imageRefs.any(hadPicture)) hadPictures = true
                covers.filter(hadPicture).mapTo(shownCovers) { { save(it) } }
                return@forEach
            }

            // Content before the chapter heading -> standalone chapter, named by its number
            if (result.preHeadingParagraphs.isNotEmpty()) {
                if (spineDoc.asWritten) earlier.add(EarlierChapter(chapters.size, result.earlierLeadIn))
                chapters.add(Chapter(
                    index = chapters.size,
                    title = "Chapter ${chapters.size + 1}",
                    paragraphs = result.preHeadingParagraphs,
                    images = leading(),
                ))
            }

            // Main chapter: the epigraph it opens with, then the rest
            val allParagraphs = result.epigraphParagraphs + result.mainParagraphs
            if (result.headingTitle != null || allParagraphs.isNotEmpty()) {
                if (spineDoc.asWritten) earlier.add(EarlierChapter(chapters.size, result.earlier))
                val images = result.imageRefs.mapNotNull { ref ->
                    save(ref)?.let { ChapterImage(ref.anchorParagraph, it, ref.inLegacyLayout) }
                }
                chapters.add(Chapter(
                    index = chapters.size,
                    title = result.headingTitle ?: "Chapter ${chapters.size + 1}",
                    paragraphs = allParagraphs,
                    epigraphCount = result.epigraphParagraphs.size,
                    images = leading() + images,
                ))
            }
        }
        // Image-only files after the last text: they close the book. A book of only images (a
        // picture book) gets one chapter, "Chapter 1" — it had none before, so nothing is renumbered.
        if (chapters.isEmpty() && pendingImages.isEmpty()) shownCovers.mapNotNullTo(pendingImages) { it() }
        if (pendingImages.isNotEmpty()) {
            if (chapters.isNotEmpty()) {
                val last = chapters.last()
                chapters[chapters.lastIndex] = last.copy(
                    images = last.images + pendingImages.map { ChapterImage(last.paragraphs.size, it, inLegacyLayout = false) },
                )
            } else {
                chapters.add(Chapter(index = 0, title = "Chapter 1", paragraphs = emptyList(), images = leading()))
            }
        }

        // Without any text it had one chapter, of the pictures.
        if (earlier.isEmpty() && hadPictures) earlier.add(EarlierChapter(chapterNow = 0, EarlierParagraphs(0)))

        val coverPath = coverSource?.let { saveCover(context, it, uri.toString(), fullCoverPath.orEmpty(), staged) }

        afterPictures()
        val synopsis = SynopsisExtractor.build(opf.description, chapters.flatMap { it.paragraphs }, memoryBudget)
        return Book(opf.title, opf.author, chapters, uri.toString(), coverPath, synopsis, EarlierLayout(earlier))
    }

    private fun parseContainerXml(content: ByteArray): String {
        val doc = Jsoup.parse(content.inputStream(), "UTF-8", "", Parser.xmlParser())
        return doc.selectFirst("rootfile")?.attr("full-path")
            ?: throw IllegalStateException("rootfile not found in container.xml")
    }

    private fun parseOpf(content: ByteArray): OpfData {
        val doc = Jsoup.parse(content.inputStream(), "UTF-8", "", Parser.xmlParser())
        val title = doc.selectFirst("dc|title, dc\\:title")?.text()
            ?: doc.selectFirst("title")?.text()
            ?: "Unknown"
        val author = doc.selectFirst("dc|creator, dc\\:creator")?.text()
            ?: doc.selectFirst("creator")?.text()
            ?: "Unknown"
        val description = doc.selectFirst("dc|description, dc\\:description")?.text()
            ?: doc.selectFirst("description")?.text()
        val manifestMap = doc.select("item").associate { it.attr("id") to it.attr("href") }
        val navItemIds = doc.select("item").filter { "nav" in it.attr("properties") }.map { it.attr("id") }.toSet()
        val spineIds = doc.select("itemref")
            .filter { it.attr("linear").lowercase() != "no" }
            .map { it.attr("idref") }

        // Cover detection: EPUB 3 properties, then EPUB 2 meta, then id fallback
        val coverHref = doc.selectFirst("item[properties~=cover-image]")?.attr("href")
            ?: run {
                val metaCoverId = doc.selectFirst("meta[name=cover]")?.attr("content")
                if (metaCoverId != null) {
                    doc.selectFirst("item[id=$metaCoverId]")?.attr("href")
                } else null
            }
            ?: doc.selectFirst("item[id=cover], item[id=cover-image]")?.attr("href")

        return OpfData(title, author, spineIds, manifestMap, coverHref, navItemIds, description)
    }

    /**
     * The archive files `META-INF/encryption.xml` lists as encrypted, obfuscated fonts left out, each
     * under its name as written and as a decoded path. Only an EncryptedData's own children are read:
     * the key inside it has a method of its own. A file that makes no sense lists nothing.
     */
    private fun encryptedFiles(encryptionXml: ByteArray): Set<String> {
        fun Element.isNamed(name: String) = tagName().substringAfterLast(':').equals(name, ignoreCase = true)
        fun Element.child(name: String) = children().firstOrNull { it.isNamed(name) }
        val doc = try {
            Jsoup.parse(encryptionXml.inputStream(), "UTF-8", "", Parser.xmlParser())
        } catch (_: Exception) {
            return emptySet()
        }
        return doc.allElements.filter { it.isNamed("EncryptedData") }
            .filter { it.child("EncryptionMethod")?.attr("Algorithm")?.trim() !in FONT_OBFUSCATION }
            .mapNotNull { it.child("CipherData")?.child("CipherReference")?.attr("URI") }
            .flatMapTo(HashSet()) { pathsOf("", it) + it }
    }

    /** One text file of the spine, to be read as a chapter or an image page. */
    private class SpineDoc(
        /** Its name in the archive. */
        val entry: String,
        /** The base for its relative picture `src`s: "" or a path ending in "/". */
        val contentDir: String,
        /** The manifest names the file exactly as the archive does. */
        val asWritten: Boolean,
    )

    /**
     * The files of the spine in reading order, without the navigation document. An href is looked up
     * as it is written (under the package's folder, then from the archive's root) and only when that
     * finds nothing as a path: percent-decoded, without its fragment, `./` and `../` resolved -- by
     * exact name, then in any case (and once more with a space for each plus, see [pathsOf]).
     *
     * Chapter indices are saved, so a file found only the second way must not disturb a book that
     * reads whole: it is left out when the spine names it as written anywhere (it is read there),
     * when another such href already led to it, or when it is the navigation document.
     */
    private fun spineDocs(opf: OpfData, opfDir: String, entries: Set<String>): List<SpineDoc> {
        fun asWritten(href: String): String? = "$opfDir$href".takeIf { it in entries } ?: href.takeIf { it in entries }
        fun resolved(href: String): String? = pathsOf(opfDir, href).firstNotNullOfOrNull { key ->
            key.takeIf { it in entries } ?: entries.firstOrNull { it.equals(key, ignoreCase = true) }
        }
        fun dirOf(path: String) = path.substringBeforeLast('/', "").let { if (it.isEmpty()) "" else "$it/" }

        val hrefs = opf.spineIds.filter { it !in opf.navItemIds }.mapNotNull { opf.manifestMap[it] }
        val taken = hrefs.mapNotNullTo(HashSet()) { asWritten(it) }
        opf.navItemIds.mapNotNullTo(taken) { id -> opf.manifestMap[id]?.let { asWritten(it) ?: resolved(it) } }
        return hrefs.mapNotNull { href ->
            val written = asWritten(href)
            if (written != null) {
                SpineDoc(written, dirOf("$opfDir$href"), asWritten = true)
            } else {
                resolved(href)?.takeIf { taken.add(it) }?.let { SpineDoc(it, dirOf(it), asWritten = false) }
            }
        }
    }

    /**
     * Strips fragment/query and percent-decodes a path. URLDecoder is made for forms, where `+` is a
     * space; in a path it is a plus, so it is escaped first, unless [plusIsSpace]. A malformed escape
     * leaves the path as written.
     */
    private fun decodeSrc(src: String, plusIsSpace: Boolean = false): String {
        val clean = src.substringBefore('#').substringBefore('?')
        return try {
            java.net.URLDecoder.decode(if (plusIsSpace) clean else clean.replace("+", "%2B"), "UTF-8")
        } catch (_: Exception) {
            clean
        }
    }

    /**
     * The archive paths [href] may mean, in the order to try them: its plus signs as they are, then --
     * for a book whose tool wrote a plus for a space -- as spaces. A lookup goes through all its steps
     * with the first before it turns to the second.
     */
    private fun pathsOf(baseDir: String, href: String): List<String> =
        listOf(false, true).map { normalizePath(baseDir + decodeSrc(href, plusIsSpace = it)) }.distinct()

    /** Resolves a relative path against [base], collapsing "./" and "../" segments. */
    private fun normalizePath(path: String): String {
        val out = ArrayDeque<String>()
        for (seg in path.split('/')) {
            when (seg) {
                "", "." -> {}
                ".." -> if (out.isNotEmpty()) out.removeLast()
                else -> out.addLast(seg)
            }
        }
        return out.joinToString("/")
    }

    /** Resolves an image src to its streamed-out file in [imageMap], trying exact, case-insensitive, then basename match. */
    private fun resolveImage(
        src: String,
        contentDir: String,
        imageMap: Map<String, File>,
    ): File? = pathsOf(contentDir, src).firstNotNullOfOrNull { key ->
        val basename = key.substringAfterLast('/')
        imageMap[key]
            ?: imageMap.entries.firstOrNull { it.key.equals(key, ignoreCase = true) }?.value
            ?: imageMap.entries.firstOrNull { it.key.endsWith("/$basename", ignoreCase = true) }?.value
    }

    /** Stages a copy of the cover [source] for filesDir/covers/<stableId>.<ext>; returns that final path. */
    private fun saveCover(context: Context, source: File, uriKey: String, coverEntryPath: String, staged: StagedFiles): String? =
        try {
            val coversDir = File(context.filesDir, "covers").apply { mkdirs() }
            val ext = coverEntryPath.substringAfterLast('.', "jpg").lowercase()
                .takeIf { it in setOf("jpg", "jpeg", "png", "webp") } ?: "jpg"
            val coverFile = File(coversDir, "${stableId(uriKey)}.$ext")
            coverFile.takeIf { f -> staged.stage(f) { source.copyTo(it) } }?.absolutePath
        } catch (e: Exception) {
            staged.noteLost(e)
            null
        }
}
