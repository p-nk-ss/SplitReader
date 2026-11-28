# Parser golden

One JSON file per committed fixture book in `e2e/books/` (`<file name>.json`): the title, author,
synopsis, cover presence and every chapter (index, title, epigraph count, paragraphs, images by the
SHA-256 of their bytes) exactly as the Android parsers produce them. An unparseable book is
`{ "file": …, "fails": true }`. Reading positions and bookmarks are chapter/paragraph coordinates, so
the iOS parsers are tested against these same files. Written by `ParserGoldenTest`
(`app/src/test/java/com/example/splitreader/golden/`), which also verifies them on every unit-test run.

Regenerate after a parser or fixture change:

    ./gradlew :app:testDebugUnitTest --tests '*ParserGoldenTest*' -Pgolden=write

Export any folder of books (e.g. `e2e/books/fetched`) to a folder outside the repo, for a corpus check:

    ./gradlew :app:testDebugUnitTest --tests '*ParserGoldenTest*' -PgoldenExtraDir=<books> -PgoldenExtraOut=<out>

Rule: a parser change on either platform regenerates the golden and must pass on the other platform
before release; differences are fixed in the Swift parser, never in the golden.
