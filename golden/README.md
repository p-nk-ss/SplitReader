# Parser golden

One JSON file per committed fixture book in `e2e/books/` (`<file name>.json`): the title, author,
synopsis, cover presence and every chapter (index, title, epigraph count, paragraphs, images by the
SHA-256 of their bytes) exactly as the Android parsers produce them. An unparseable book is
`{ "file": …, "fails": true }`. Positions are chapter/paragraph coordinates, so the iOS parsers are
tested against the same files. `ParserGoldenTest` writes them and verifies them on every unit-test run.

Regenerate after a parser or fixture change:

    ./gradlew :app:testDebugUnitTest --tests '*ParserGoldenTest*' -Pgolden=write

Corpus check: export any folder of books (e.g. `e2e/books/fetched`) outside the repo; `golden/` need not be current:

    ./gradlew :app:testDebugUnitTest --tests '*ParserGoldenTest.corpus*' -PgoldenExtraDir=<books> -PgoldenExtraOut=<out>

The iOS side compares parsed JSON values, not raw bytes: Gson still escapes U+2028/U+2029.

Rule: a parser change on either platform regenerates the golden and must pass on the other platform
before release; differences are fixed in the Swift parser, never in the golden.
