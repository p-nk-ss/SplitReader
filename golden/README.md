# Parser golden

One JSON file per committed fixture book in `e2e/books/` (`<file name>.json`): the title, author,
synopsis, cover presence (`hasCover`) and the cover's identity (`coverSha256`: the SHA-256, lowercase
hex, of the cover file's bytes, or `null` without a cover), and every chapter (index, title, epigraph count, paragraphs, images by the
SHA-256 of their bytes) exactly as the Android parsers produce them. An unparseable book is
`{ "file": …, "fails": true }`. Positions are chapter/paragraph coordinates, so the iOS parsers are
tested against the same files. `ParserGoldenTest` writes them and verifies them on every unit-test run.

Regenerate after a parser or fixture change:

    ./gradlew :app:testDebugUnitTest --tests '*ParserGoldenTest*' -Pgolden=write

Write mode prints `golden write: N books written as fails: [...]`. Check that the list of failing
books is the expected one: a parse that failed because of the test harness is written as `fails` too.

iOS check (`ParserGoldenTests`: every book in `e2e/books` through `ParseBookUseCase`; it also fails on
a fixture without a golden, a golden without a fixture, or fewer than 43 books compared):

    swift test --package-path ios/Packages/MirrolitCore --filter ParserGoldenTests

`v32/` is the same export made by the parser of versionCode 32, the last one that put every quote of a
chapter at its top. It never changes and is never regenerated. `EarlierLayoutTest` holds against it the
map from the places saved with that version to today's (`Book.earlier`); a fixture newer than that
parser needs no file there. For a folder of books with such an export of their own:

    ./gradlew :app:testDebugUnitTest --tests '*EarlierLayoutTest.corpus*' -PgoldenExtraDir=<books> -PgoldenExtraV32=<export>

Corpus check: export any folder of books (e.g. `e2e/books/fetched`) outside the repo; `golden/` need not
be current. Give both paths absolute (Gradle resolves a relative one against `app/`):

    ./gradlew :app:testDebugUnitTest --tests '*ParserGoldenTest.corpus*' -PgoldenExtraDir=<books> -PgoldenExtraOut=<out>

then compare the iOS parsers with that export (a release build, for realistic parse times):

    GOLDEN_EXTRA_GOLDEN=<out> GOLDEN_EXTRA_BOOKS=<books> swift test --package-path ios/Packages/MirrolitCore -c release --filter ParserCorpusTests

It prints each book's outcome and parse time, then `corpus: N compared, M differ: [...]`, and fails if
any book differs or a JSON in the export has no book in the folder. The size budgets are fractions of the
memory limit, so the iOS golden and corpus runs both parse under the Gradle test JVM's heap
(`maxHeapSize = "2g"` in `app/build.gradle.kts`, `Runtime.maxMemory()` = 2147483648), whatever the Mac's
memory; `GOLDEN_EXTRA_MEMORY_LIMIT=<bytes>` overrides it for the corpus run (a value that is not a byte
count fails the test).

The iOS side compares parsed JSON values, not raw bytes: Gson still escapes U+2028/U+2029.

Rule: a parser change on either platform regenerates the golden and must pass on the other platform
before release; differences are fixed in the Swift parser, never in the golden.
