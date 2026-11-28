package com.example.splitreader.golden

import android.app.Application
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import kotlin.time.Duration.Companion.minutes

/**
 * The parser golden: every committed fixture book in `e2e/books/` parsed by the production parsers
 * and written as `golden/<file>.json`. The iOS parsers are checked against the same files, because
 * reading positions and bookmarks are chapter/paragraph coordinates that must agree on both platforms.
 *
 * `-Pgolden=write` regenerates the files; `-PgoldenExtraDir=<dir> -PgoldenExtraOut=<dir>` enables the
 * corpus test, which exports every book in an arbitrary folder (e.g. `e2e/books/fetched`) outside the repo.
 * Unit tests run with working dir `app/`, so the repo root is `..`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ParserGoldenTest {
    @get:Rule val tmp = TemporaryFolder()

    private val repoRoot = File("..")
    private val fixtureDir = File(repoRoot, "e2e/books")
    private val goldenDir = File(repoRoot, "golden")
    private val writeMode = System.getProperty("golden.mode") == "write"

    private fun fixture(name: String) = File(fixtureDir, name)

    private suspend fun exported(file: File, workDir: File = tmp.newFolder()): String =
        GoldenExporter.export(file, workDir).toJson()

    @Test
    fun `golden matches the parsers`() = runTest {
        val fixtures = GoldenExporter.booksIn(fixtureDir)
        assertTrue("no fixture books found in ${fixtureDir.canonicalPath}", fixtures.isNotEmpty())
        if (writeMode) goldenDir.mkdirs()

        val missing = mutableListOf<String>()
        val differing = mutableListOf<String>()
        val writtenAsFails = mutableListOf<String>()
        for (book in fixtures) {
            val json = exported(book)
            val golden = File(goldenDir, "${book.name}.json")
            if (writeMode) {
                golden.writeText(json)
                if (json.contains("\n  \"fails\": true\n")) writtenAsFails += golden.name
            }
            when {
                !golden.isFile -> missing += golden.name
                golden.readText() != json -> differing += golden.name
            }
        }
        // A parse that failed for a reason of the harness (not of the book) is written as `fails` too:
        // print the list so whoever regenerates can check it is the expected one.
        if (writeMode) println("golden write: ${writtenAsFails.size} books written as fails: $writtenAsFails")

        val fixtureNames = fixtures.map { "${it.name}.json" }.toSet()
        val orphans = goldenDir.listFiles { f -> f.name.endsWith(".json") }.orEmpty()
            .map { it.name }.filter { it !in fixtureNames }.sorted()

        val problems = buildList {
            if (missing.isNotEmpty()) add("no golden for: $missing")
            if (differing.isNotEmpty()) add("golden differs from the parsers: $differing")
            if (orphans.isNotEmpty()) add("golden files without a fixture in e2e/books: $orphans")
        }
        assertTrue(
            problems.joinToString("\n") +
                "\nIf the parser change is intended, run ./gradlew :app:testDebugUnitTest --tests '*ParserGoldenTest*' -Pgolden=write",
            problems.isEmpty(),
        )
    }

    /**
     * Corpus mode, `-PgoldenExtraDir=<books> -PgoldenExtraOut=<out>`: one JSON per book of an arbitrary
     * folder, written outside the repo. Skipped unless the folder is given; independent of `golden/`.
     */
    @Test
    fun `corpus mode exports every book of a folder`() = runTest(timeout = 30.minutes) {
        val extraDir = System.getProperty("golden.extraDir")?.takeIf { it.isNotBlank() }
        assumeTrue("corpus mode is off (no -PgoldenExtraDir)", extraDir != null)
        val extraOut = System.getProperty("golden.extraOut")?.takeIf { it.isNotBlank() }
            ?: error("-PgoldenExtraDir needs -PgoldenExtraOut=<folder outside the repo>")
        val out = File(extraOut).canonicalFile
        assertFalse(
            "-PgoldenExtraOut must be outside the repo: $out",
            out.path.startsWith(repoRoot.canonicalPath + File.separator) || out == repoRoot.canonicalFile,
        )
        out.mkdirs()
        val books = GoldenExporter.booksIn(File(requireNotNull(extraDir)))
        assertTrue("no books found in $extraDir", books.isNotEmpty())
        for (book in books) File(out, "${book.name}.json").writeText(exported(book))
    }

    @Test
    fun `export twice gives identical bytes`() = runTest {
        for (name in listOf("en-novel.epub", "full-features.fb2")) {
            val first = exported(fixture(name), tmp.newFolder())
            val second = exported(fixture(name), tmp.newFolder())
            assertEquals(name, first, second)
        }
    }

    @Test
    fun `unparseable book is recorded as fails`() = runTest {
        assertEquals(
            "{\n  \"file\": \"corrupt.epub\",\n  \"fails\": true\n}\n",
            exported(fixture("corrupt.epub")),
        )
    }

    @Test
    fun `japanese text is written raw`() = runTest {
        val json = exported(fixture("ja-novel.epub"))
        assertTrue("no kana in the export", json.any { it in '぀'..'ヿ' })
        assertFalse("kana written as \\u escapes", json.contains("\\u30"))
    }

    private fun coverSha256Of(json: String): String? {
        val match = Regex("\"coverSha256\": (null|\"([^\"]*)\")").find(json)
        assertTrue("no coverSha256 key in the export:\n$json", match != null)
        return requireNotNull(match).groupValues[2].takeIf { match.groupValues[1] != "null" }
    }

    @Test
    fun `a cover is identified by content`() = runTest {
        for (name in listOf("cover-b.epub", "full-features.fb2")) {
            val first = exported(fixture(name), tmp.newFolder())
            assertTrue("$name: no cover", first.contains("\"hasCover\": true"))
            val hash = coverSha256Of(first)
            assertTrue("$name: coverSha256 is not a sha256: $hash", hash != null && hash.matches(Regex("[0-9a-f]{64}")))
            val again = coverSha256Of(exported(fixture(name), tmp.newFolder()))
            assertEquals("$name: the cover hash differs between two exports", hash, again)
        }
    }

    @Test
    fun `a book without a cover has a null cover hash`() = runTest {
        val json = exported(fixture("de-book.epub"))
        assertTrue("de-book.epub has a cover", json.contains("\"hasCover\": false"))
        assertTrue("coverSha256 is not JSON null:\n$json", json.contains("\"hasCover\": false,\n  \"coverSha256\": null,\n"))
    }

    @Test
    fun `images are identified by content`() = runTest {
        val workDir = tmp.newFolder()
        val json = exported(fixture("image-chapter.epub"), workDir)
        val hashes = Regex("\"sha256\": \"([^\"]*)\"").findAll(json).map { it.groupValues[1] }.toList()
        assertTrue("no image in the export:\n$json", hashes.isNotEmpty())
        hashes.forEach { assertTrue("not a sha256: $it", it.matches(Regex("[0-9a-f]{64}"))) }
        for (path in listOf(workDir.path, workDir.canonicalPath, tmp.root.path, tmp.root.canonicalPath)) {
            assertFalse("the export contains the work dir path $path", json.contains(path))
        }
    }
}
