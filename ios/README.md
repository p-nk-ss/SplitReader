# Mirrolit for iOS

A native Swift / SwiftUI port of the Android app, in progress. It lives in `ios/`, beside the
Android app in `app/`.

## Layout

```
ios/
├── project.yml              # XcodeGen spec; Mirrolit.xcodeproj is generated from it, never committed
├── Generated/               # Info.plist additions gen.sh writes from project.yml (gitignored)
├── App/                     # the Mirrolit app target (SwiftUI); App/Debug: Bergamot probe, debug launch arguments
│   ├── Navigation/          # the tabs (RootTabs) and the owner of which one is selected (SelectedTab)
│   ├── Reader/              # the reader screen, its view model and translation model, bars, footer, banners, sheets
│   │   └── List/            # the row list (UIKit): controller, jump and hold, layout, cells, TextKit paragraphs
│   ├── Theme/               # reader palettes, reading and chrome fonts, the tabs' look (ChromeRole, ChromeTitle), LiveAppearance
│   ├── Settings/            # Settings, with the shared appearance controls
│   ├── Words/               # the Words tab: list, detail, note sheet, WordsViewModel
│   ├── Translation/         # TranslationComposition (Offline HQ for the app), background work for downloads
│   └── Resources/OFL.txt    # the fonts' licence
├── AppTests/                # MirrolitTests: hosted unit tests of the view models and the reader list, fakes in Support/
├── AppUITests/              # MirrolitUITests: 11 smoke tests, one journey per class and file; what they share in Support/
├── Packages/
│   ├── MirrolitCore/        # models, parsers, ParseBookUseCase, golden model (tests read the root golden/ and e2e/books/);
│   │                        #   also MirrolitCoreTestSupport, the fakes of Core's ports every test target links
│   ├── MirrolitData/        # depends on MirrolitCore, GRDB, BergamotKit (iOS only); database, engine bridge
│   └── BergamotKit/         # binary target: BergamotKit.xcframework (built locally, gitignored)
├── Spikes/ReaderSpike/      # throwaway reader-list spike; FINDINGS.md is its result
└── tools/
    ├── gen.sh               # generates the Xcode project
    └── bergamot/            # builds bergamot-translator for iOS; see its README.md
```

## Dependencies

`MirrolitCore` imports only Foundation, CryptoKit and two Swift packages, pinned with `exact:` in
its `Package.swift` (its `Package.resolved` is committed). It holds the models, the EPUB / FB2 / MOBI
parsers and `ParseBookUseCase`, the one entry point the app will call to open a book:

| Package | Version | Used for |
|---------|---------|----------|
| [SwiftSoup](https://github.com/scinfu/SwiftSoup) | 2.14.5 | HTML / XHTML parsing (Jsoup on Android) |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | 0.9.21 | reading EPUB archives |

Both were the newest tagged releases on 2026-11-29. `MirrolitCore` itself builds in Swift 6 mode;
ZIPFoundation's own manifest compiles it in Swift 5 mode. Never UIKit / SwiftUI / GRDB in Core: it
must keep building and testing on macOS with `swift test`.

The parsers read every text of a book once, where the book has it. A book too large to read safely is
refused ("Book is too large to open safely."), because memory that runs out ends the app: the text may
take 1/32 of the device's memory (300 MB at most), and the tree of one document, whose weight is estimated
before it is built, 1/32 too (`ParserEnvironment`, `MarkupBudget`). The second limit is iOS only, so a file Android opens may be refused here (`PARITY.md` §9).

`MirrolitData` depends on `MirrolitCore`, GRDB (pinned `exact:`, its `Package.resolved` is
committed) and BergamotKit. It holds the app's SQLite database (`AppDatabase`, with exactly the
tables of the Android app's Room v6: `Database/Schema.swift`) and the Swift bridge to the engine. Room v7's
`books.layoutVersion` is Android's alone: it carries places saved by a released version over to new
paragraph numbers (`docs/adr/0003`), and no iOS version has been released.

| Package | Version | Used for |
|---------|---------|----------|
| [GRDB.swift](https://github.com/groue/GRDB.swift) | 7.12.1 | SQLite (Room on Android) |

GRDB 7.12.1 was the newest tagged release on 2026-12-01 and builds in Swift 6 mode. BergamotKit has
iOS slices only, so it is linked for iOS only and the Bergamot sources and tests are compiled out on
macOS (`#if canImport(BergamotKit)`).

## Prerequisites

- An Apple-silicon Mac with **Xcode 26.6** (iOS 26.5 SDKs and simulators). The deployment target is
  iOS 26.0. The simulator slice of BergamotKit is arm64 only.
- **XcodeGen**: `brew install xcodegen` (2.46.0 was used).
- **CMake 4.1.2 and its Ninja from the Android SDK** (`~/Library/Android/sdk/cmake/4.1.2/bin`,
  installed by Android Studio's SDK Manager), for the Bergamot build only. Another location can be
  given with `SDK_CMAKE_BIN=…`; see `ios/tools/bergamot/README.md`.

## First-time setup (in this order, from the repository root)

1. `ios/tools/bergamot/build.sh` — clones the pinned bergamot-translator into
   `ios/tools/bergamot/work`, patches it and builds
   `ios/Packages/BergamotKit/BergamotKit.xcframework` (about 2 minutes plus the clone). The
   xcframework is about 70 MB and gitignored, so **a fresh clone has none, and neither
   BergamotKit nor MirrolitData (nor the app) resolves until this has run.** After a change of the
   pinned commit, delete `ios/tools/bergamot/work` first. After any rebuild of the xcframework,
   remove the stale BergamotKit precompiled module from `ios/build` before building the app
   (`ios/build/Build/Intermediates.noindex/SwiftExplicitPrecompiledModules` and
   `ios/build/Build/Products/Debug-iphonesimulator/include`), or the build stops with
   "bergamot_c.h has been modified since the module file … was built".
2. `ios/tools/bergamot/fetch-pack.sh en de` — optional: downloads the en→de model pack into
   `ios/tools/bergamot/packs` (gitignored) for the tests that need a real model.
3. `ios/tools/gen.sh` — generates `ios/Mirrolit.xcodeproj`. Run it again after adding a target,
   a package or a file outside the synced `App/` folder. Re-running it clears a signing team picked
   in Xcode.

## Commands (from the repository root)

| Purpose | Command |
|---------|---------|
| Generate the Xcode project | `ios/tools/gen.sh` |
| MirrolitCore tests (macOS) | `swift test --package-path ios/Packages/MirrolitCore` |
| Parser golden only (the Android output for every book in `e2e/books`) | `swift test --package-path ios/Packages/MirrolitCore --filter ParserGoldenTests` |
| Parser suites in release (hostile files, order of the text, FB2, golden). Part of the check of every parser change: the hostile shapes have their full size, 20,000 repeats, only in a release build | the command under this table |
| Parser corpus check (after the Android corpus export, see `golden/README.md`) | `GOLDEN_EXTRA_GOLDEN=<Android export> GOLDEN_EXTRA_BOOKS=<books> swift test --package-path ios/Packages/MirrolitCore -c release --filter ParserCorpusTests` |
| Replay one MOBI fuzz case (named in `$TMPDIR/mirrolit-mobi-fuzz-last-case-*.txt` after a crash) | `MOBI_FUZZ_CASE='<seed>#<iteration>' swift test --package-path ios/Packages/MirrolitCore --filter MobiParserTests/fuzz` |
| MirrolitData tests (macOS, without the Bergamot tests; the xcframework must be built: SwiftPM checks the local binary target even where it is not linked) | `swift test --package-path ios/Packages/MirrolitData` |
| MirrolitData tests (simulator, with packs) | `cd ios/Packages/MirrolitData && TEST_RUNNER_BERGAMOT_PACKS=$PWD/../../tools/bergamot/packs xcodebuild test -scheme MirrolitData -destination 'platform=iOS Simulator,name=iPhone 17'` |
| Offline HQ end to end only (simulator, with packs; about a minute with the build) | `cd ios/Packages/MirrolitData && TEST_RUNNER_BERGAMOT_PACKS=$PWD/../../tools/bergamot/packs xcodebuild test -scheme MirrolitData -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:MirrolitDataTests/OfflineHQEndToEndTests` |
| Offline HQ network test (opt-in, simulator: downloads the real en→de pack, about 25 MB) | `cd ios/Packages/MirrolitData && TEST_RUNNER_MIRROLIT_NETWORK=1 xcodebuild test -scheme MirrolitData -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:MirrolitDataTests/OfflineHQNetworkTests` |
| MirrolitData tests (simulator, without packs: the pack tests are skipped) | `cd ios/Packages/MirrolitData && xcodebuild test -scheme MirrolitData -destination 'platform=iOS Simulator,name=iPhone 17'` |
| BergamotKit tests | see `ios/tools/bergamot/README.md` |
| App build | `xcodebuild -project ios/Mirrolit.xcodeproj -scheme Mirrolit -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build build` |
| App unit tests (`MirrolitTests`, view models over fakes and the real container over temp folders) | `xcodebuild test -project ios/Mirrolit.xcodeproj -scheme Mirrolit -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build` |
| Library smoke test (`LibrarySmokeUITests`, about a minute; repeat with `name=iPad Pro 11-inch (M5)`) | `xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/LibrarySmokeUITests` |
| Reader smoke test (`ReaderSmokeUITests`, about four minutes, no packs; repeat on the iPad) | `xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/ReaderSmokeUITests` |
| Translation smoke test (`TranslationSmokeUITests.testTranslation`, about four and a half minutes: the real en→de model from the local packs, no network; needs `fetch-pack.sh en de`; repeat on the iPad. It does not prove the cache after a restart: that is `OfflineHQEndToEndTests` above and the repository unit tests) | `TEST_RUNNER_BERGAMOT_PACKS=$PWD/ios/tools/bergamot/packs xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/TranslationSmokeUITests/testTranslation` |
| Translators smoke test (`TranslatorsSmokeUITests.testTranslators`, about three minutes: every engine but Offline HQ canned by `-debugTranslators`, the real en→de pack for Offline HQ, no network, no Keychain; skipped without the variable; repeat on the iPad) | `TEST_RUNNER_BERGAMOT_PACKS=$PWD/ios/tools/bergamot/packs xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/TranslatorsSmokeUITests/testTranslators` |
| Word popup smoke test (`WordPopupSmokeUITests.testWordPopup`, about two and a half minutes; the real en→de pack, skipped without the variable; repeat on the iPad) | `TEST_RUNNER_BERGAMOT_PACKS=$PWD/ios/tools/bergamot/packs xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/WordPopupSmokeUITests/testWordPopup` |
| Bookmarks smoke test (`BookmarksSmokeUITests.testBookmarks`, about three minutes, no packs; repeat on the iPad) | `xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/BookmarksSmokeUITests/testBookmarks` |
| Almanac smoke test (`AlmanacSmokeUITests.testAlmanac`, under a minute, no packs, `-debugSessionHeadStart 300`; repeat on the iPad) | `xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/AlmanacSmokeUITests/testAlmanac` |
| Catalog smoke test (`CatalogSmokeUITests`, about a minute, no network: `-debugCatalog` over the committed fixtures; repeat on the iPad) | `xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/CatalogSmokeUITests` |
| Hidden download smoke test (`HiddenDownloadSmokeUITests.testDownloadEndsUnderAnotherTab`, under a minute, no packs, no network: `-debugCatalog` with a book that takes 8 s; repeat on the iPad) | `xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/HiddenDownloadSmokeUITests` |
| Saved words smoke test (`SavedWordsSmokeUITests.testSavedWords`, under a minute; the real en→de pack, skipped without the variable; repeat on the iPad) | `TEST_RUNNER_BERGAMOT_PACKS=$PWD/ios/tools/bergamot/packs xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/SavedWordsSmokeUITests/testSavedWords` |
| Read-aloud smoke test (`ReadAloudSmokeUITests.testReadAloud`, about a minute; the real en→de pack and `-debugSpeech`, silent; skipped without the variable; repeat on the iPad) | `TEST_RUNNER_BERGAMOT_PACKS=$PWD/ios/tools/bergamot/packs xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build -only-testing:MirrolitUITests/ReadAloudSmokeUITests/testReadAloud` |
| Every UI smoke test with translation (the whole UI target, 11 tests, about 22 minutes on each device, the packs given: without them `testTranslation`, `testTranslators`, `testWordPopup`, `testSavedWords` and `testReadAloud` are skipped; on both devices before a merge) | `TEST_RUNNER_BERGAMOT_PACKS=$PWD/ios/tools/bergamot/packs xcodebuild test -project ios/Mirrolit.xcodeproj -scheme MirrolitUITests -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ios/build` |
| Smoke test with its screenshots written to a folder (`library-<iphone\|ipad>-<appearance>.png`, plus the delete sheet and Settings; the reader's as `reader-<name>-…`: Paper with and without bars, Night, the Chapters, Display and Bookmarks sheets, Settings "Reading", the failure's card and pill; with the packs, `testTranslation`'s two columns in Paper and Night, the progress pill, the language picker's FROM and TO tabs, the untranslated banner and, on the iPad, `reader-two-columns-landscape-…` — taken of the window, which the simulator saves sideways: that file is turned upright by hand, e.g. `sips -r 270`) | `TEST_RUNNER_MIRROLIT_SCREENSHOT_DIR=<folder> TEST_RUNNER_MIRROLIT_APPEARANCE=dark xcodebuild test … -scheme MirrolitUITests …` after `xcrun simctl ui <device> appearance dark` (the variable only names the files; set the appearance back to `light` afterwards) |
| Reader-spike UI tests | `xcodebuild test -project ios/Mirrolit.xcodeproj -scheme ReaderSpike -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' -derivedDataPath ios/build -only-testing:ReaderSpikeUITests/ReaderSpikeUITests` (repeat with `name=iPhone 17`: some tests run on one idiom only and skip on the other) |

The parser suites in release:

    swift test -c release --package-path ios/Packages/MirrolitCore --filter 'HtmlStressTests|HtmlTextOrderTests|Fb2EveryTextTests|ParserGoldenTests'

`swift test` runs MirrolitData's tests on macOS without the Bergamot ones (BergamotKit has iOS
slices only); the simulator run with `xcodebuild` includes them. Both need
`ios/tools/bergamot/build.sh` to have run once. The `Mirrolit` scheme tests only `MirrolitTests`;
the smoke tests have their own scheme, `MirrolitUITests`. Simulators are named, never "generic": the
BergamotKit simulator slice is arm64 only, so an x86_64 build does not link. Any installed iOS 26.5 simulator works
(`xcrun simctl list devices available`). Build output goes to `ios/build` (gitignored).

The Debug build that `xcodebuild test` makes for `MirrolitTests` embeds `MirrolitCore`, SwiftSoup and
ZIPFoundation as dynamic frameworks in `Mirrolit.app/Frameworks`, because the app and its test bundle
both link products of the MirrolitCore package (`MirrolitCore`, and `MirrolitCoreTestSupport` for the
tests); the test bundle links the app's one copy and holds none of its own. A Release build is
unchanged: MirrolitCore is linked statically and the test-support library is not in the app.

**The UI tests' files.** `AppUITests/<Journey>SmokeUITests.swift` holds one class with one test. What
two or more journeys use is in `AppUITests/Support/`: `SmokeTestCase` (the launch, the packs, the
Library's cards, fixtures, screenshots) and its subclass `ReaderSmokeTestCase` for the journeys that
open the reader, with their helpers as extensions in a file each by what they drive. Neither base
class has a test. A path in `-only-testing:` that names nothing runs no test and still succeeds:
check the count.

### Fakes and contract tests

- **A fake of a Core port that more than one test target needs, or that has a real adapter in
  MirrolitData, lives in `MirrolitCoreTestSupport`** (`Packages/MirrolitCore/Sources/MirrolitCoreTestSupport`),
  a library of the MirrolitCore package that Core's, Data's and the app's test targets link and the app
  does not. It imports Foundation, CryptoKit and MirrolitCore only (no `Testing`, UIKit, SwiftUI or GRDB).
  In it: the library, its files and content keys, the preferences, the entitlement, the crash reporter,
  the saved words, the reading sessions, the bookmarks, the catalog downloads and the translator keys
  (`FakeBookLibraryRepository`, `FakeBookFiles`, `FakeBookContentKeys`, `FakeReadingPreferences`,
  `FakeEntitlement`, `FakeCrashReporter`, `FakeSavedWordRepository`, `FakeReadingSessionRepository`,
  `FakeBookmarkRepository`, `FakeCatalogDownloads`, `FakeKeyStore`) and the small tools `Gate`,
  `FakeFailure`, `contentKey`, `CallLog`, `WriteLog`, `Counter`.
- **The stored-data fakes share one `InMemoryDatabase`.** Each made alone gets its own and checks no
  relation, so a test of one fake needs no book row. Made over one `InMemoryDatabase()` they keep the
  schema's foreign keys: deleting a book deletes its bookmarks and leaves its saved words and sessions
  with no book; a bookmark or a saved word for a book with no row is refused; a session for one is
  stored with no book. Their streams are live, never end by themselves, never deliver a list equal to
  the last one, and yield the first list under the lock that registers the stream.
- **Contract suites** in Data's tests run one set of scenarios against the in-memory adapter and the
  real one (`PortAdapter.inMemory` / `.real`): `LibraryContractTests.swift` (library, preferences),
  `StoredListsContractTests.swift` (saved words, sessions, bookmarks, the relations),
  `EntitlementAndFilesContractTests.swift` (entitlement, content keys, book files),
  `CatalogDownloadsContractTests.swift`. Each suite's header lists the real adapter's rules that its
  fake does not model, or that the suite does not run. A new rule of a real adapter gets a contract scenario; a new Core port gets its in-memory
  adapter in the library (and a contract suite when it has a real adapter in MirrolitData).
- **What stays in a test target:** fakes of ports defined in MirrolitData or the app (`HTTPTransport`,
  `CatalogTransport`, `KeychainItems`, `SystemTranslationBackend`, `NativeBridge`, `PackFetcher`,
  `BackgroundWork`, `AppActivity`, `ReaderListClock`), anything over the app's `#if DEBUG` doubles or
  UIKit, scripted single-purpose fakes private to one test file, and the waiting wrappers (`eventually`,
  `waitUntil`, `settle`; see "Waiting in tests" below). Fakes of Core ports that one
  target alone uses, with no real adapter to keep them true, stay in that target until a second one
  needs them: `FakeSpeechSynthesizer` (AppTests), `FakeEndpointStore`, `FakeUsageStats`, `NoDetector`,
  `ByPrefixDetector` (Core's tests), the App's scripted language detectors, Data's
  `HoldingCrashReporter`.
- **No test target defines a type with a library name** (a local type would shadow the library's
  silently): Data's pack-fetcher gate is `ReachGate`.

### Hosted views

- **No test builds a window.** A test that hosts a view goes through the one bench,
  `HostedTree.host(controller, size:key:) { tree in … }` (`AppTests/Support/HostedTree.swift`): the
  bench makes the window over the scene (`size` nil keeps the scene's bounds; `key: true` makes it key
  and visible), runs the body while it is up and takes it down afterwards, so everything the test reads
  from the tree is read inside the body. The caller keeps its own controller to read it or change its
  root view mid-test; `tree.window` is there for reads (hit tests, conversions, a synchronous
  `layoutIfNeeded`). The bench turns the simulator's accessibility automation on once per process.
- **One layout pump:** `tree.pump(until:passes:)` (up to `passes` passes of `layoutIfNeeded` + 5 ms,
  stopping before the first pass at which the condition holds; 2,000 by default), `tree.pump(passes:)`
  (exactly that many) and `tree.settle(until:)` over the accessibility elements (the pump, then ten
  more). A pump is not a wait: `eventually` and `settle(_:)` stay apart from it. Never write a local
  layout loop.
- **The reader list's own tests use `ReaderListHarness`** (`AppTests/Support/ReaderListHarness.swift`:
  its own window and deterministic run-loop layout); it is the only other place that makes a window.
  `grep -rn "UIWindow(\|connectedScenes" ios/AppTests` lists only these two files.

### Waiting in tests

- **No fixed pause in front of a rule.** A check that something did *not* happen ("no request was
  sent", "the banner stayed") follows a deterministic signal that the code under test has finished the
  work in which it would have happened, never a sleep: a signal the test owns (a manual clock advanced,
  a gate opened, a fake's counter reached), a marker (a second action through the same serial path —
  the same actor, queue, stream or task chain — whose effect the test waits for), or the call itself
  (the decision is made inside a synchronous or awaited call and observed at once). The wait must be for
  something that cannot arrive before the forbidden effect would have. A poll cannot prove an absence.
- **One bounded poll:** `pollUntil` in `MirrolitCoreTestSupport` (`Poll.swift`; checks before the first
  wait, then every interval until a wall-clock bound, 5 s by default, that only a failing test reaches;
  returns whether the condition held, imports no `Testing`). Each target has one thin wrapper that
  records the failure at the caller's line: `eventually` (Core and the app; the app's polls every
  10 ms on the main actor) and `waitUntil` (Data); Data's `StreamCollector.waitFor(count:)` and
  `waitForEnd()` use it too. Never write a private copy of the poll.
- **The one remaining pause, `settle(_:)`, per target** (Core: `Support/LibraryFakes.swift`; Data:
  `Support/ObservedStreamSupport.swift`; the app: `AppTests/Support/LibraryFakes.swift`, 300 ms by
  default). It never decides a rule. It may stand only before a positive check or a baseline that needs
  real work done (a late event can only fail such a test), or before an absence check that has no
  signal without a production seam. Every site before an absence check carries a `// No signal: …`
  comment naming the missing seam; a site before a positive check or a baseline may say
  `// Not before a rule: …` (many carry no comment). No `Task.sleep` or `usleep` stands inline in a
  test, except inside a fake that simulates slowness (`DebugPacksTests`' compressor, Data's
  `StubURLProtocol`), a hosted view's layout pump (`HostedTree.pump` and `settle`, `ReaderListHarness`;
  see "Hosted views" below), existing deterministic helpers' safety nets
  (`settled(_:within:)`), and `BackgroundWorkTests`' blocking `usleep`, which holds the main actor on
  purpose (`settle` would free it).
- Two `LibraryLockTests` (Core) start waiters with `Task.immediate` and carry
  `@available(macOS 26.0, iOS 26.0, *)`: on an older macOS host they are skipped. They rely on
  `AsyncMutex.lock()` deciding synchronously, with no hop before it queues a waiter.

## The app's data

Everything the app keeps lives in its own container; nothing outside it is ever written or
deleted, except the system's "Open in" copy (below).

```
Library/Application Support/Mirrolit/     filesDir (kept, backed up)
├── database/mirrolit.sqlite              GRDB; Room v6's tables and columns
├── books/<contentKey>.<ext>              the owned copy of every book (a parser's extension, else `bin`)
├── covers/<id>.jpg                       covers; books.coverPath holds this path relative to filesDir
└── …                                     pictures and the parsers' staged files
Library/Caches/Mirrolit/                  cacheDir (the system may empty it)
Library/Preferences/                      UserDefaults suites `reading_progress` (per-book reading data)
                                          and `entitlement` (`is_premium`, the debug switch in 1B)
Documents/Inbox/                          the system's copies of "Open in" files; each is deleted once
                                          its import has ended
```

A book's key is the SHA-256 of its bytes (`books.uri` = `contentKey`); no absolute path is stored,
because the container's path changes on reinstall, restore and updates. An import that was killed
half-way leaves an orphan file that the next start's sweep removes after an hour.

**Stored-data streams.** The library list, a book's bookmarks, the reading sessions, the saved words
(every word, by language, a search) and the translation cache's count are live observations of the
database, made in `MirrolitData` by one module (`ObservedValues`). None of them ends by itself; it ends
only when its screen stops following it. A failed read is reported once per outage (a non-fatal), the
last list stays on screen (nothing is delivered), and the observation starts again after a pause: 2 s,
doubled after each restart that delivered nothing, at most 60 s, back to 2 s after any read that
succeeds. A value equal to the last one delivered is not delivered again. No error screen, banner or
stale marker shows. The screens know nothing of this: before a stream's first value they are still
loading and show nothing in its place, never the empty state (a database that never reads keeps them
loading). The startup orphan
sweep reads the library once instead (`allBooks`); when that read fails it sweeps nothing and ends at
once, so an import or a catalog download (both wait for the sweep) never waits for the database.

## The reader

A Library card opens the reader (`App/Reader`): the book's rows — chapter mastheads, paragraphs,
pictures, the end padding — in one `UICollectionView` of self-sizing TextKit 1 cells
(`App/Reader/List`, the decision of `Spikes/ReaderSpike/FINDINGS.md`), wrapped for SwiftUI, with the
top bar and the status footer laid over it. `ReaderViewModel` loads the book, restores and saves the
place (`ReadingPosition`, per book in the `reading_progress` suite), and the reading appearance is
the app-wide `LiveAppearance` (`App/Theme`), changed from the reader's Display sheet or Settings
"Reading".

**One module for the open reader.** `ReaderViewModel` owns every lifecycle and ordering rule of the
open reader; the views forward SwiftUI's triggers and render its state (`ReaderScreen` has no
`.onChange` and reads no `scenePhase`). Triggers: `shown()` (`ReaderReady.onAppear`), `whileShown()`
(`ReaderReady.task`), `hidden()` (`ReaderReady.onDisappear`) and `close()` (`ReaderScreen.onDisappear`
and `.task(id:)` before another book's view model is made). Intentions: `tapped()`, `showBars()`,
`open(_:)`, `listen()`, `save()`, `retrySelection()`, `closeSelection()`. State: `barsVisible`
(the bars, `ReaderBars`, held inside it), `bubble`, `listSelection`, `noticeText`,
`isCurrentBookmarked`, and two-way `sheet` and `wordHighlight`. Its way to the list is `listFlush`
(`ReaderListFlush`, attached by `ReaderList` for the list's life, held weakly): a flush is a call, and
when it returns `position` is the place on top. With no list it does nothing, and while a jump still
waits for the list (`pendingJump`) none is made: `position` is already its target. When the list
reports by itself (the place 300 ms after it last changed, the visible range, the end of the book) is
decided by `ReaderListReports`, tested without a window
(`docs/adr/0002-reader-list-one-writer-reports-as-values.md`). The module's rules, each with a test in
`AppTests/ReaderViewModelLifecycleTests.swift` (no hosting: a `ManualClock`, a VoiceOver probe, an
announcer recorder, `FakeAppActivity`):

1. A tap closes a shown selection, otherwise toggles the bars; never both.
2. `sheet` nil → a sheet: the selection is cleared, then the bars pause (`.bookmarks` also makes the
   list report its place, before the sheet is built); → nil: the bars' full 3.5 s start again. At the
   write itself, so SwiftUI's drag-dismiss counts too.
3. iOS's own download sheet opening clears the selection and does not pause the bars.
4. "Word highlight on tap" turned off clears the selection.
5. The bubble shown pauses the bars; a persistent failure or System's needs-download card holds them.
   Both are heard synchronously from the translation model (`onSelectionChange`, `onBannerChange`:
   every write, in order), so the state present when the book is shown counts at once.
6. VoiceOver hears the bubble and a new failure or needs-download banner through the injected
   announcer, once per change, from the moment the book is shown.
7. The app's activity comes from one source, `AppActivity` (see "Reading sessions"), delivered
   synchronously; "away" means the background. While shown: will-resign-active and did-enter-background make the list report its
   place (the way back does not: nothing moved meanwhile); the background then tells the translation
   (`backgrounded`), then ends the session; becoming active tells the translation (`foregrounded`),
   then starts the session. The background and terminate reach the
   session tracker for the view model's whole life.
8. `shown()` starts the bars (once), then the session (unless the app is in the background), with
   the view model's own place and language.
9. `hidden()` makes the list report its place, so the session's end reads it (on a tab switch this is
   the only report: the list is not dismantled), ends the session, then closes the translation and
   calls `onLeave`, again after every later save.
10. `close()` closes the translation, then stops the speech; idempotent, legal in any state.
11. Leaving while the book loads or from its failure calls no `onLeave`.

A new sheet is a new `ReaderSheet` case (presented by `ReaderReady`'s one `.sheet(item:)` and its
exhaustive switch, listed in `ReaderSheet.allCases`): rule 2 then applies to it with nothing to
remember; the module's tests run every case. Accepted differences from the view-driven reader of
before: the translation hears the background from UIKit's did-enter-background, about 40 ms before
SwiftUI's `.background`; VoiceOver announcements are made per write (where SwiftUI coalesced two
changes in one frame, a rare double announcement now); the needs-download card holds the bars; on a
return after a tab switch the bars show for the full delay and a persistent failure's card is
announced again (the reopened translation meets it anew). The hosted `ReaderScreenTests` keep only the
wiring (another item opening another book in the same pushed screen, the bookmarks followed before
any sheet, Bookmarks and leaving reaching the real list's flush, Back while loading, a sheet not
hiding the reader, the bubble's Listen and Close through the accessibility tree).

**Leaving the reader.** `ReaderViewModel` owns the order; the view only forwards SwiftUI's triggers.
`ReaderScreen`'s `onDisappear` calls `close()` (from any state: the book, its loading, its failure;
also before `ReaderScreen` makes the view model of another book): the translation closes, then the
speech stops; it is idempotent and calls no `onLeave` (leaving while loading or from the failure
changed nothing). The shown book's `ReaderReady` calls `shown()` (`onAppear`), `whileShown()`
(`.task`: it follows the bookmarks until cancelled; the bookmarks stream never ends by itself, see
"Stored-data streams") and `hidden()` (`onDisappear`: the list reports
its place, the session ends, the translation closes and `onLeave` runs, again after every later
save). SwiftUI gives no order between the two `onDisappear`s, nor a sign of a real leave: a tab
switch under the reader runs both too, and keeps the list. (The app's own tab change closes the
reader for good, `leave()`: see "A reader only in the selected tab"; the return below is what the
module does when SwiftUI shows a screen again.) So a hidden reader keeps no engine, and a return is a `shown()` after `hidden()` or `close()`:
the bars show with the full delay, a new session starts, and a closed translation is opened again.
It is the same `ReaderTranslationModel` (one per view model, a `let`): `bookLoaded` on a closed model
reopens it, with a fresh engine, use case, selection translator and call queue (the closed engine
was shut down and is never called again), from the model's own place and last visible range, which it
keeps across the close. The source, target and translator come back from the preferences and the
settings, translations already made from the cache, and the banner rule starts again fresh. The
reopen begins in `shown()`'s own turn (`Task.immediate`), so a word, a "Download and translate", a
language or translator choice or a jump made right after the return is kept, as in a first open
(a chapter fill and System's banner Download do nothing until the engine is open). A download cancelled
at the close is not resumed by itself; its next tap resumes from its `.part`. A return while the app
is in the background tells the model so (`backgrounded`) right after the reopen began. When the
source, target and translator are those of the close, the rows that showed a final state at the close
(a translation, or the paragraph shown as it is, with its note and download button) keep it on a
return, also after the new engine's open has reset the translations, until that engine — its reset
answered — says something for the row (its text, a note): no placeholder flash. A failure from the
engine, any other reset (a language, translator or key change) and the next close drop them; rows that
showed the placeholder show it as before. A kept download button downloads for the engine its note
names, as the real one. That the two
`onDisappear`s land before the return's `onAppear` even on a fast flip
is an observed fact (a sweep of 81 hosted runs — single flips with gaps of 0 to 100 ms, double and
triple flips with gaps of 10 to 30 ms — never saw otherwise;
`ReaderLifecycleFactsTests.fastTabFlipEndsOpen` keeps one case), not a guarantee: the module has no
defence against a `hidden()` landing after the return's `shown()`, which would leave a shown reader
with a closed translation, no session and no flush. A tab switch while the book loads cancels the
load and closes the translation; the return's `load()` waits for the cancelled one to end (it may
still be parsing), then opens the closed translation again with the book, before the book's
language is detected, so the book shows in two columns at once and `shown()` reopens nothing. Only
a translation already closed when that `load()` began is opened there: a `close()` during a load ends
it closed, and a waiter whose own task was cancelled returns without loading. A reader hidden by a
tab switch and not shown again reopens nothing and keeps its
view model, with what that holds, until the process ends — Back and another book opened in its
place both need the reader shown again first (its tab selected), and that return reopens it before
it can be left. Kept meanwhile: the list, the closed translation (engine shut down, downloads
cancelled), the session
tracker (no session running; a write still in flight is awaited at terminate), the speech
(stopped), the appearance follower and the app-activity observation (it only passes the background and
terminate on to the tracker). After Back all of it goes; a view model released while its translation
reopens closes it.

**Fonts.** The reading and chrome fonts are the Android app's own files, bundled by reference from
`app/src/main/res/font/` (listed in `project.yml`, registered through `UIAppFonts`), never copied
into `ios/`. They are under the SIL Open Font License 1.1: `App/Resources/OFL.txt`, and the "Fonts"
section of `THIRD_PARTY_LICENSES.md` (repository root) names each font and its copyright.

**The tabs' look.** Library, Catalog, Almanac, Words and Settings take their text, grounds and buttons
from one place, `App/Theme/ChromeRole.swift`: a role (screen title, heading, section eyebrow, row title,
row subtitle, hint, empty title, error text, badge, buttons …) has one face, size, weight and colour on every
tab, in the chosen reading palette, and names the grounds it may stand on (`ChromeRoleTests`: at least
4.5:1 on each, 3:1 for a symbol, in all four palettes). Page, card, row, chip and button put the ground they
paint into the environment (`chromeGround`), and `ChromeCheck` looks at every role drawn. On a ground it does
not declare, or on none, a test stops, so any test that shows a screen finds a pair nobody measured: the unit
tests' host by itself, the app of a UI test because `SmokeTestCase.launch` gives it `-debugChromeStops`. Any
other debug build logs the pair once (category `chrome`) and goes on; a release build does not look. A Swift Charts
annotation gets no custom environment value: it names its ground itself. `chromeScreen` is the page (`bg`),
`chromeCard` and `chromeRow` the cards and list rows (`bg2`), `chromeTitle` the large title in Newsreader
(the bar's `.largeTitle` placement), `quietButton` and `prominentButton` the buttons. A row of a
`List(selection:)` is a `chromeSelectableRow`: it paints its ground (`accentSoft` while selected) as its
content, because under a `listRowBackground` the system marks keyboard focus with a square ring. A quiet button
that cannot be pressed is an empty outline with an `ink3` label, still 4.5:1. Newsreader has no Cyrillic: the
roles fall back to Literata at the same weight (upright in italic roles too: Literata's italic is not bundled);
the reader's sheets keep the system's fallback. The accent is a
ground or a symbol, never text (3.9:1 on Paper). The small title the bar shows after a scroll, the
search field, the segmented pickers, the tab bar, swipe actions and alerts stay the system's. The
reader and its sheets have their own look; `AppearanceControls`, shared with the Display sheet, uses the
roles' sizes only in Settings.

**`reader_position`.** Debug builds put a 1×1 accessibility element with this identifier at the
list's top-left corner; its value is the reported place as `chapter:paragraph:offset` (offset in
points). The smoke tests read the place from it. It is compiled out of Release builds (`#if DEBUG`
in `App/Reader/ReaderScreen.swift`).

**A private XCTest method in the Reader smoke test.** XCUITest waits for the app to go idle before
each event, so a tap never lands on a list that is still flinging, and Back or Home never comes
inside the list's 300 ms report delay. `ReaderSmokeUITests.withoutIdleWait` swaps the test runner's
private `XCUIApplicationProcess` methods `waitForQuiescenceIncludingAnimationsIdle:` and
`waitForQuiescenceIncludingAnimationsIdle:isPreEvent:` for no-ops around a few gestures (restored
after them and at teardown). If an Xcode release renames them, nothing is swapped and the
fling-stopping-tap step fails ("the list still moved just before the tap"); find the new names in
the runner's `XCTest` framework and update the two selectors.

## Reading with translation

The reader shows each paragraph's translation beside it, side by side on every width (Plan 2B; the
stacked phone layout comes later), through the translator chosen (Offline HQ unless another is
picked: "Translators" below). `ReaderTranslationModel`
(`App/Reader`) is one per open book (it opens again after a close, see "Leaving the reader"): it detects the book's language before the book shows, runs the
reader's `ReaderTranslationEngine` for the paragraphs around the screen, and publishes what the list
draws (`TranslationSnapshot`: translations, shimmering placeholders while awaited, notes such as
"FR · French, not translated" with a "Download and translate" button) and the banners — the
progress pill ("Preparing translation… N%", "Translating… N%"), the failure (a card with Retry while
the bars show, a one-line pill while they are hidden; a System failure's pill says the reason) and "NOT TRANSLATED" for a book in a language
with no pack. The banner rule is one value, `TranslationBannerRule` (`MirrolitCore`): it holds the
banner and every flag it depends on (the background, the 300 ms delay before "Preparing
translation…", a persistent banner kept through a Retry's relaunch, System's live check and its one
retry, the wait for System's languages, a Retry's shortest time, a reset, the failing / recovered
state for the word lookup's re-ask, a close), takes one event at a time and returns effects. It starts
no task and reads no clock: the model runs the timers (on its injected clock), the System check, the
wait's questions to the system and the engine calls, and reports their ends as events. A close
writes an empty banner and the rule ignores everything until the model opens again. It is tested as
a value (`TranslationBannerRuleTests`); the model's tests keep only the wiring. The top bar's language chip opens the picker (FROM: the book's language or
"Automatic"; TO: the language to translate into); the footer reads "EN → DE". The Display sheet's
"Show translation" hides the column, and the divider between the columns sets the split (drag its
grip, or "Split position").

**System's languages and failures.** iOS downloads System (Apple) languages from its own sheet, which
the app asks for only on a tap, and tells the app nothing about the download afterwards. When the sheet
has closed and the pair is still missing, the banner says the languages aren't downloaded yet (words
true both for a download that goes on and for a refusal) and offers Download again; the app asks for
the pair's status every 5 s, only while the reader is shown, the app is active and no sheet is open,
and the translation starts once the pair is installed. A look at another tab stops the questions; on
the return, with the same languages and translator, they go on at once. A paragraph in another language says the same on
its own button. A Retry shows "Translating…" for at least 0.8 s, so a failure that comes back at once
is seen as a new answer. System's failures name their reason: languages not downloaded, a pair the
device does not support, no answer in time, or a short code. A question about the pair's status that gets no
answer in time is that failure too ("took too long", with Retry), never "doesn't support"; the pair is asked
about again every 5 s under the same conditions, and a late answer shows itself without a tap. Each failure also writes one line to the
unified log (subsystem `io.mirrolit.app`, category `system-translation`): Apple's error (type, case,
domain and code), the pair, its status at that moment and the time since the paragraph was asked for (the
wait for the paragraphs before it included; `case=timedOut` is the app's own limit), never book text. To
read it from a device: Console.app, choose the device, Start streaming, filter by the subsystem.

**The text does not move.** A translation that arrives makes its row taller, but the paragraph at the
top of the screen stays where it is: the list changes a row only through
`ReaderListController.rowsChanged`, which re-configures it and puts the row on top back in the same
turn, and while a finger is on the list it waits until the finger lifts or the scroll ends. The
reading position, progress and "finished" are never changed by translation. The design decision and
what was measured: `Spikes/ReaderSpike/FINDINGS.md`, "Rest anchor — outcome".

**Smoke test.** `TranslationSmokeUITests.testTranslation` (command above) opens `en-novel.epub` with the
real en→de pack served from `ios/tools/bergamot/packs` (`-debugPacks`, `-debugTarget de`): the pill,
the first translation, the paragraph on top unmoved at open, at rest and under slow drags while
translations arrive (in the places the test reaches: a masthead or most of the top row on screen —
the sliver case, less than half of the top row visible, is covered by `ReaderListLayoutTests`), rows
filled after a resting finger lifts, "Show translation" off and on (the place kept to the point, the
translations shown again), the divider (a horizontal drag on the grip moves the rule, a vertical one
from its strip scrolls; the same paragraph on top — that a ratio change keeps the place to the point,
by a re-jump, is not provable here and is pinned by `ReaderListTranslationTests`' "a change of the
ratio, of shown or of the target re-lays every row out through the place-kept path"), a relaunch (the place, the ratio and the translations shown
again), the picker on both tabs, a paragraph's download button, rotation on the iPad (from a place deep in the top
row and from one near its top: landscape keeps the place, or the row's last point where the wider row
is shorter; back in portrait within the jump's hold, the place before the rotation)
and `fi-book.epub` untranslated. It cannot tell kept translations from new ones: the installed pack
translates a screen again within a second. That the translations come from the cache after a
restart is covered by MirrolitData's `OfflineHQEndToEndTests` (the same chapter from the cache, then
a restart) and the repository's unit tests. The other smoke tests run with a packs folder that does
not exist (`/var/empty/mirrolit-ui-test-no-packs`), so every download fails at once and nothing
reaches the network.

**Differs from Android: justified text in narrow columns.** With "Justify text" on, a column of a
two-column row is justified only when it is at least 18 em wide (its width over the reading font's
size: 288 pt at the default 16); a narrower column keeps the natural alignment (controller ruling R11,
`TextBlockView.justifyMinEm`). TextKit 1 justifies by spreading the letters of a short line as well
as its word spaces, and two columns on a phone are about 140 pt wide; Android's Compose widens only
the word spaces and never shows two columns under 600 dp. Two-column rows only: a one-column row
("Show translation" off, an untranslated book) is always justified, as in 1C and on Android (ruling
R11a; the cell tells its text view which kind of row it is in, `TextBlockView.isColumn`). The decision
is per column (the original and the translation may differ) and does not change line breaking, so a
row's height is the same either way.

**Differs from Android: the divider commits on release.** While the grip is dragged only a preview
line moves; the ratio is committed once when the finger lifts, and the rows re-lay then (by a reload
and a re-jump to the place shown; controller ruling R5). Android reflows the columns live during the
drag.

## Translators

Six engines (Plan 2C), in two groups as the picker shows them:

- **Free, no setup:** Offline HQ (Mozilla's Bergamot, on device, the default and the only fallback),
  System (Apple's Translation framework, on device; listed only when the device translates the
  reader's pair, never a default nor a fallback) and Quick Translate (Google's unofficial endpoint,
  online).
- **Own API key:** Google Cloud Translation (the key travels in the `X-goog-api-key` header, never in
  the URL; Android puts it in the URL), DeepL (a key ending in `:fx` goes to the free host, any
  other to `api.deepl.com`) and Azure Translator (with its region).

The online engines live in `MirrolitData/Translation/Online/` and send through one `HTTPTransport`
(`URLSessionTransport` in the app), which follows no redirect: a 3xx is the engine's HTTP error,
except that Quick Translate reports one as its rate limit (its 429: the same text and backoff).
Quick Translate puts the text in its URL (at most 16,000 bytes): a longer paragraph goes in pieces of
whole sentences (Core's `Sentences.split`; a sentence too long alone is cut at whitespace, or after a
full-width comma in Chinese or Japanese), one request after another with a 300 ms pause between
them, the answers joined with single spaces (none into Chinese or Japanese). A piece the endpoint
rate-limits (429, or a 3xx) is sent again alone after the waits a paragraph's 429 gets (1 s, then
3 s; the pieces already translated are kept, and the paragraph is not sent again on top); a piece
that still fails fails the paragraph, and only a run with no place to cut that cannot fit is
refused ("Quick Translate can't take a paragraph this long"). A cancel during any pause ends the
work at once.
System is `SystemTranslationProvider` over `AppleTranslationBackend` (`MirrolitData/Translation/System/`), which gets a paragraph whole. Keys
live only in the Keychain (`KeychainKeyStore` over `SecItemKeychain`: this device only, not
synchronised, not in backups); the first launch of a fresh install removes keys an earlier install
left there. A key is never shown back: the key sheet's field is a secure field that starts empty
("•••••••••• (existing key hidden)" when one is stored), and VoiceOver reads "Key entered", never the
text.

In the reader, the top bar's Translator button opens the picker (`TranslatorPickerSheet`, a sheet;
the bars do not hide while it is open); a key provider without a key opens the key sheet
(`ApiKeySheet`) over it, and Save stores the key, selects the provider and closes both. Save needs a
key: one typed, or one already stored (then only Azure's region is saved); a region typed without a
key cannot be saved (Android saves Azure keyless then). Clear forgets
the key at once; when that provider was the current one no choice is left and Offline HQ serves. A
bad key is a persistent failure ("Invalid DeepL API key — tap Switch translator to update it"), and
so is DeepL's used-up quota, HTTP 456 ("DeepL quota is used up — tap Switch translator to pick another", the pill
"DeepL quota is used up"; iOS only, Android shows "DeepL error (456): "): the card's Switch translator opens the
picker; while the bars are hidden the compact pill (its short text and a chevron) shows the bars and
with them that card — it never retries (the user's answer of 2026-12-23; before, the pill opened the
picker itself). While a persistent failure's card or System's needs-download card shows (both
`Banner.isPersistent`: a Retry brings the same answer back), the bars do not hide by themselves,
however they came to be shown (the pill or a tap on the page; a tap still hides them); when the card
goes (another translator, a successful retry, the languages downloaded, another language) their
3.5 s start again (`ReaderBars.bannerChanged` reads `Banner.isPersistent`; the user's answers of 2026-12-23 and 2026-12-24 for the
needs-download card). A failure Retry may cure leaves the 3.5 s as before. System languages are never downloaded by the app: when they are missing, the card says so
and its Download opens iOS's own sheet (`SystemLanguageDownload`); once installed, the waiting
paragraphs are translated with no second tap. When another engine answered than the one chosen, a
strip under the top bar says so, and the language picker's TO strip names the engine that answers
(its privacy line, and the status line "OFFLINE HQ · DOWNLOADED · FALLBACK FROM SYSTEM", the state left
out until known); the translator picker keeps the chosen one selected. Settings has the same picker (the translator row), the Offline HQ
packs with Delete, and the translation cache's count with Clear.

**Smoke test.** `TranslatorsSmokeUITests.testTranslators` (command above; on the iPhone and the iPad; skipped
without `TEST_RUNNER_BERGAMOT_PACKS`) launches with `-debugTranslators`, so no engine reaches the
network or Apple's framework and no key reaches the Keychain (debug launch arguments, below).
Offline HQ is real, from the local pack, served with `-debugPackDelay 5` so its download lasts long
enough to be seen. It checks: the picker from the top bar (both sections, System
listed, Offline HQ selected); Quick Translate's canned text with the place unmoved;
DeepL with the key `bad` (both sheets close, the key is never an element's value or label, the
persistent failure; its pill shows the bars and the card), then Switch translator → the pencil → `good-key:fx` (DeepL's text, "KEY
CONFIGURED", the usage line, no key text in the reopened picker); Clear (Offline HQ's own text again,
no strip); System's needs-download card and Download (System's text with no second tap); Settings
(the translator row, the en→de pack, the cache count, Clear → 0 after a tab switch, Delete the pack,
"Preparing translation…" in the reader and the translation back, Settings still live); and a key
saved in Settings gone after a relaunch that keeps the data (the keys are in memory only).

## The word popup

A long press on a word of a paragraph's original (UIKit's 0.5 s) selects it, with a light haptic
tap: the word is highlighted, the translation columns dim, and a bubble (`WordBubble`) shows "WORD",
the word and its translation through the reader's own translator (Plan 2D). Two handles under the
selection's ends drag it along the paragraph, snapping to whole words; more than one word reads
"SENTENCE", "Release to translate" shows while a handle is held, and the new range is translated
once on release (one request per long press and per release; an answer for an older range is never
shown). A tap on the list closes the bubble without toggling the bars (the next tap toggles them);
a tap on the bubble itself does nothing; Close (×) closes it; any sheet opening over the reader
(Display, Chapters, the language or translator picker, iOS's download sheet) closes it, as does a
change of translator or language. The selection is colour and alpha only: no row changes height and
the text never moves for it. The bubble lies over the list and may cover the selected line; the text
does not scroll to show it.

**The chrome is not the text.** A touch on the top bar, the footer, the bubble or a banner (the
untranslated banner, the progress pill, the failure card and pill; not the fallback strip, which
lets touches through to the text on purpose) never reaches the list under it: the screen reports
the chrome's frames (`ReaderChromeFrames`) and the list's hit test finds no view there
(`ReaderCollectionView.hitTest`), so nothing of the list starts under the chrome — not the tap, the
long press, the handles, a note's "Download and translate" button, the divider's grip or the
scroll. On the iPad simulator UIKit's hit test went through the SwiftUI chrome to the list (a press
on the footer selected a word hidden under it, a tap on it toggled the bars); on the iPhone it never
did. On the iPad the footer lies in the Dock's swipe-up area at the screen's bottom edge: a drag up
from there is the system's.

A lookup never starts a pack download: with Offline HQ it uses the book's pack when installed, shows
that pack's progress while the reader's own translation downloads it, and otherwise says "<provider>'s
<Source> → <Target> language pack isn't downloaded yet — download it from the banner above"; only the
reader's translation (its banner's Retry, or a tap on "Download and translate") fetches a pack. When
the reader can show no banner for the pair — an online translator is chosen and the translation is
hidden, so the reader's engine does not run (the lookup fell back to Offline HQ) — the text stops
after "isn't downloaded yet".

**Retry.** A lookup that failed or was refused — an error, "Translation was interrupted — tap
Retry", the pack-missing text, System's needs-download text — shows a Retry chip
(`word_bubble_retry`) in the bubble's chip row, before Save (a SENTENCE gets the row with Retry
alone). A tap asks once more for the same selection exactly as a press does (the same translator,
nothing prepared or downloaded) and shows "Translating…" meanwhile. No Retry while loading, with a
translation, or for a selection that is not looked up at all (a book or paragraph shown as it is:
"Already in German", "German paragraph — tap Download and translate beside it", …: asking again
would say the same). A failed lookup is also asked once more by itself when the reader's own
translation of the same pair recovers — the reader translates again after it had failed, or after
"Preparing translation…" or System's needs-download banner: after the banner's Retry, a pack
download, the return from the background. One re-ask per recovery: a second failure waits for the
next recovery or for Retry. A translation that arrives while the failure banner (or "Preparing
translation…", or the needs-download banner) still shows — a cached segment, a paragraph in another
language — is not a recovery. A change of translator, key or language closes the selection, so those
never re-ask.

**Chinese and Japanese.** In a paragraph whose language is Chinese or Japanese (its own when the
reader noted another language for it, else the book's) a long press selects one word: the system's
word segmentation (`CFStringTokenizer` in that language) gives the word holding the pressed
character; a press on punctuation selects nothing. Every other language keeps the rule above (the
whitespace-bounded run, trimmed). The handles already snap to dictionary words in such text (the
same segmentation, without a locale), so dragging widens the selection word by word; a dragged
range holds no space and so stays a WORD. In such a paragraph Latin words go through the same
segmentation (a hyphenated word may select one of its pieces). Chinese or Japanese text in a book of
another language, in a paragraph the reader has no note for, follows the book's language and still
selects the whole run between spaces.

Display's "Word highlight on tap" (`word_highlight_switch`, in the reader's Display sheet only, not
in Settings) turns the long press off; it is on again every time the reader opens (not stored, as on
Android).

A still press of half a second on text selects a word, and a drag that starts after it does not
scroll — as in iOS's own text views. A scroll that starts at once is unaffected.

**Differs from Android.** The selection's ends have visible handles (a short line and a dot in the
accent colour; Android draws none and only underlines the edge letters, which iOS keeps too); a
handle takes a touch within 28 pt of its dot, as Android's invisible one. The bubble's Listen is
in "Read aloud" below, its Save in "Saved words". The bubble sits above the footer while
the bars show and at the bottom safe-area edge while they are hidden. A light haptic tap marks the
selection. While the bubble is open the bars do not hide by themselves (their 3.5 s start again when
it closes). A lookup never downloads: Android's lookup fetches a missing pack itself and shows its
own "Downloading language model… N%"; here the bubble shows the reader's own download of the
book's pack while it runs, and otherwise says the pack is missing. A press on a word ending in a
combining mark, a zero-width joiner or non-joiner, or a variation selector keeps it with its letter
(Kotlin drops it: a decomposed "café" reads "cafe"). Handles snap to word boundaries found without
the device's locale (Android uses it: under Swedish "k:a" is one word there, three segments here),
so the same text snaps the same way on every device. The underlined edge letters cover a whole
character — an emoji, a letter with its marks — where Android underlines one UTF-16 unit. Turning
"Show translation" off closes the selection and its bubble (Android keeps it); a press while the
translation is hidden still selects a word and looks it up. The bubble's Retry and the re-ask on
the reader's recovery are iOS's (the user's answers of 2026-12-19). In Chinese and Japanese a press
selects one word (Android selects the whole run between spaces, punctuation included).

**Smoke test.** `WordPopupSmokeUITests.testWordPopup` (on the iPhone and the iPad; the real en→de pack,
`-debugTranslators`; skipped without `TEST_RUNNER_BERGAMOT_PACKS`): a 0.8 s press opens the bubble
("WORD", a word of the paragraph, its translation, both handles, the place unchanged); a tap and a
long press on the bubble keep it and the bars; Close; a quick drag scrolls and opens nothing; a tap
on the list closes the bubble with the bars shown and hidden, and the next tap toggles them; a long
press on the footer or the top bar over text opens nothing, a tap on the footer leaves the bars,
and a drag that starts on the top bar does not scroll; the end handle dragged along the line ("SENTENCE", a longer text, a new
translation, no scroll), then a tap and a still press on it (the selection and the bubble
unchanged); Display and the translator picker close the bubble; Quick Translate's canned answer for
a new press; "Word highlight on tap" in Display, on, absent from Settings, off (a press opens
nothing) and on again after the reader is reopened. The smoke suite's slow drags press for 0.2 s
before they move (`dragText`): their earlier 0.5 s press selected a word once the long press
arrived, and the drag did not scroll.

## Bookmarks

A bookmark is a paragraph of a book: the book's content key (`books.uri`, the same key the reader
and the library use) with a chapter and a paragraph index, in the existing `bookmarks` table (Plan
4A; the schema is Room v6's, unchanged). No offset into the paragraph is stored and nothing is ever
re-keyed: the same file is the same book, so a book that was Removed and is added again gets its
bookmarks back; deleting a book with its reading data deletes them.

The top bar's Bookmarks button (`reader:bookmarksButton`, after Chapters) is filled in the accent
colour, with the accessibility value "Bookmarked", while the paragraph on top is bookmarked; the
reader follows the book's bookmarks from the moment it shows, so the button is right before the
sheet first opens. It opens the "Bookmarks" sheet: the book's title in small capitals over
"Bookmarks", one toggle row for the paragraph on top (`bookmarks_toggle`: "Bookmark this page" /
"Remove bookmark here"; a tap leaves the sheet open), then the bookmarks in book order, or
"No bookmarks yet. Tap “Bookmark this page” to add one." (`bookmarks_empty`). A row
(`bookmark_row_<chapter>_<paragraph>`) shows a caption — the chapter's title and "¶ N" — over the
paragraph's first 80 characters (two lines); VoiceOver reads the caption as its label and the
preview as its value. A tap on it jumps there and closes the sheet; its × (`bookmark_remove_<chapter>_<paragraph>`,
"Remove") removes it and leaves the sheet open; a swipe to the left on a row offers "Delete", which
does exactly what the × does (on the iPad a full swipe deletes at once). Only the bookmarks scroll; the header and the
toggle stay. The sheet closes by a drag, a tap outside on the iPad, or a tap on a bookmark; while it
is open the bars do not hide by themselves, and opening it closes a word selection.

A bookmark jump goes through the reader's one jump path (`ReaderViewModel.jumpToBookmark` →
`pendingJump` → `ReaderListController.jump`), as a chapter does: the paragraph lands on top from
its start; a paragraph past its chapter's end lands on the chapter's nearest one; a chapter that
no longer exists does nothing. A bookmark made on the book's last screen lands with the same
paragraph on top and the book's last paragraph on screen; since it lands from the paragraph's top
(no offset is stored, as on Android), it shows 100 % again only when that top was close enough to
the end. The translation starts at the target.

**Differs from Android.** The toggle row adds or removes; it is not a toggle in the database: it
removes when the paragraph is bookmarked and otherwise adds only when no bookmark is there (one
statement), and a tap while the previous toggle's write is running is dropped — a double tap
leaves exactly one bookmark (Android's find-then-insert can leave two, BMK-012). The × only ever
removes (Android's × calls the same toggle, so on a stale list it adds the bookmark back). A failed
write (the book's row gone) is reported as a non-fatal and changes nothing, where Android would
crash. A toggle right after a jump acts on the jump's target (Android's BMK-011 cannot happen). The
list is a system sheet at the medium and large detents with no close button, and the icons are
the SF Symbols `bookmark` / `bookmark.fill`; the copy and the states are Android's. A row's swipe
offers "Delete" beside its × (the user's answer of 2026-12-19; Android has no swipe): the rows are a
plain `List` for it, drawn as the sheet was. VoiceOver keeps the × as "Remove"; the app adds no
"Delete" action of its own, so the only "Delete" is the one the system offers for the swipe (what
the Actions rotor shows is a device check). No labels, no
bookmark list outside the reader (Android has none).

**Smoke test.** `BookmarksSmokeUITests.testBookmarks` (on the iPhone and the iPad, no packs):
a book never read is not bookmarked and its sheet is empty; the toggle adds (0,0) and the row's
caption and preview; the sheet closed with the bars still shown; a second bookmark
in chapter 3 listed below; a rotation with the sheet open keeps the rows and the toggle; a jump from
chapter 2 to it (the paragraph on top, the button filled); a word bubble closed by opening the
sheet, the × removing one bookmark; after a relaunch the button filled before the sheet opens and
exactly one bookmark listed, then swiped away with Delete (the sheet stays, empty); a bookmark on the short book's last screen jumped to from its start
(the same paragraph on top, the book's last paragraph on screen and its start not, filled); its ×
leaves the sheet empty.

## Saved words

**Save.** The word bubble of a WORD selection has a Save chip (`word_popup_save`; none for a
SENTENCE). It is enabled only once the bubble shows a ready translation, and a tap stores that
text: Save never asks the translator again (`SaveWordRequest.make` is the one gate, read by
`ReaderWordSaver`; `SaveWordUseCase` writes). The word is normalised as Android's `normalizeWord`
(trimmed, punctuation off both ends, lower-cased) and filed under the language its lookup used —
the paragraph's own language when it was detected as another one (`wordLanguage(note:book:)`) —
with the book, the chapter and paragraph, the paragraph's first 120 characters as context, and the
time. A word already saved in that language is not stored again: the duplicate check is part of the
insert's one statement (`insertIfAbsent`), so a double tap stores one row. The answer is a
`TransientNotice`: "Saved to dictionary", "Already in your dictionary" or "Nothing to save".

**`TransientNotice`.** Every short message of this feature (the three above, "Note saved", "Word
deleted") is a small pill (`transient_notice`, wrapped inside 16 pt side margins, never cut) shown
for 2 s — a newer one replaces it and restarts the time — and posted as a VoiceOver announcement
(Read aloud's no-voice notice stays 4 s). In the reader it sits under the top bar
and the banners (at the top safe area while the bars hide); in Words 16 pt above the bottom. It
takes no touches.

**The Words tab** (`character.book.closed`, between Almanac and Settings) is a split view: the list
beside the selected word on regular width; on compact width the word pushes over the list. The
list: the count line (`words_count`, "1 saved word" / "N saved words"), the language pills
(`words_pill_all`, `words_pill_<code>`; "UA" for Ukrainian), then the words newest first under date
headers (`words_group_<n>`: "TODAY", "YESTERDAY", "N DAYS AGO", "1 WEEK AGO", "N WEEKS AGO", then
"MMM YYYY"; the days are calendar days in the device's calendar and time zone). A row
(`word_row_<lang>_<word>`) is one button read as "<word>, <translation>" with the language as its
value; its swipe action (and VoiceOver action) "Delete" asks first. No words: "No saved words yet"
(`words_empty`) and its hint (`words_empty_hint`). Words saved but none matching the search: "No
words match" (`words_no_match`), no hint, and the count line counts every saved word; it is decided
only once the search's own list has arrived, and while the two lists disagree for a moment nothing
is shown. The search field ("Search words…", always shown, as in Catalog and Library) matches the
start of the word or of the translation, ignoring case; while it holds text the language filter is ignored. The
tab's two observations (every word, the displayed list) are followed while it shows; a failed read is
observed again by `MirrolitData` ("Stored-data streams"), and the lists keep their last value
meanwhile. Nothing selected on regular width: "Select a word"
(`words_select_prompt`). The detail (`word_detail_*`): the language chip, the word, the translation
under its language, the quoted context (4 lines), the book and chapter ("<title> · ch. N"; no tap
action, and the title stays after the book is removed or deleted), "Add note" and "Delete", and the
note (a tap edits it). The note sheet "Edit note" (`word_note_field`, `word_note_save`,
`word_note_cancel`) stores the text as typed. Delete asks in the alert "Delete word" — "\"<word>\"
will be removed from your dictionary." — and says "Word deleted". A selected word that leaves the
list by any path closes the detail (on compact width back to the list); one only hidden by the
search or a language filter stays selected. The list, the detail and the note sheet are
drawn in the tabs' roles ("The tabs' look").

**Differs from Android.**
1. One feedback for all five Toasts: the 2 s `TransientNotice` plus a VoiceOver announcement (the no-voice notice of Read aloud stays 4 s).
2. The duplicate check and the insert are one statement, and a Save tapped while one runs is dropped (Android can store two rows).
3. `normalizeWord` keeps a trailing combining mark with its letter ("café" stays "café"; Kotlin trims per UTF-16 unit).
4. "1 week ago" (Android "1 weeks ago"); a future save time reads "Today"; month labels in English. The date groups count calendar days in the device's calendar and time zone (Android: whole 24-hour periods since the save) — a word saved at 23:00 reads "Yesterday" at 08:00 the next morning (the user's answer of 2026-12-19); a day whose midnight does not exist (daylight saving starting at 00:00, Cairo or Santiago) is one day too.
5. The language pills come from every word; a picked language whose last word goes puts the filter back on All.
6. The search ignores case in every script ("Übung" finds "übung", "привіт" finds "Привіт"; Android's `LIKE` folds ASCII letters only), reads `%`, `_` and `\` as plain characters and trims the query. Accents count ("ubung" does not find "übung"), but a base letter finds a word where it carries combining signs, as `LIKE` does ("क" finds "किताब", "ك" finds "كِتاب"; so "e" finds an "é" stored decomposed). No locale is used: "ß" and "ﬁ" count as "ss" and "fi", whole, and "i" does not find the Turkish "İ". The rule is `SavedWordSearch`.
7. Words saved at the same time are ordered by id, newest first.
8. A note change writes only the note.
9. A failed write is reported as a non-fatal and shows nothing (Android would crash).
10. The system's components in the tabs' look: a split view, a large title, `.searchable`, swipe-to-delete for the row's trash icon, a sheet for the note, an alert for the delete; Android's copy and states.
11. Language badges are `Language.badge` ("UA", Android "UK").
12. The Save chip is at least 44 pt tall; a SENTENCE has no Save.
13. The tabs read Library, Catalog, Almanac, Words, Settings (Android's order since Plan 4D).
14. A search that matches none of the saved words shows "No words match" without the hint, and the count line reads every saved word (Android: "No saved words yet", the hint and "0 saved words"). The user's answer of 2026-12-19. (A language filter cannot hide every word: its pill comes from every word, and it goes back to All when its last word goes.)
15. The search field is always shown in Words, Catalog and Library (`.navigationBarDrawer(displayMode: .always)`; the user's answer of 2026-12-19): a row under the large title, which moves the content below it down (the Library's filter tabs and grid, the Catalog's eyebrow, source tabs, banner and list); on the iPad it replaces the toolbar's magnifier button. On the iPad, Catalog and Library keep the title and the tab bar while the field is focused (`.searchPresentationToolbarBehavior`, `.avoidHidingContent` on the iPad idiom only, `SearchLook`): without it a first tap on the Catalog's source tabs only ended the search, and a first tap on the Library's shelf tabs did not select the tab. The iPhone keeps the system's look, and Words does not need it (a first tap on a pill or a row worked on the iPad without it).
16. Text on the accent colour (the selected language pill, the detail's language chip, the reader's Retry chip and filled banner buttons, and since 2026-12-23 the label of every system prominent button — Library's "Open book" and "Continue reading", Catalog's "Retry"s — through `prominentButton(_:)`) is `ReaderPalette.onAccent`: white on Paper and Sepia, the palette's `bg` on Night and AMOLED (Android: `bg` on every palette, 3.95:1 on Paper; the system's white label read 2.6:1 on Night). The user's answers of 2026-12-19 and 2026-12-23. The accent is no text colour in the tabs: only the prominent buttons are filled, every other action, Catalog's "Read" and "Get in browser" among them, is `ink` on `bg3` (the user's decision of 2026-12-31).
17. No stored-data stream ends by itself (Android's flow would stay ended after a failed read): the Words tab's observations, and since 2026-12-25 every one — the library list, the bookmarks, the reading sessions, every saved-word stream and the cache count — is observed again in `MirrolitData` after a failed read: 2 s, doubled after each restart that delivered nothing, at most 60 s, back to 2 s after any read that succeeds (also one whose list equals the last and is not delivered); one report per outage; a list equal to the last one is not delivered. A stream that has not answered yet is "still loading", never "empty". The user's answers of 2026-12-19 and 2026-12-25. Accepted with it (2026-12-25): the Library list, the bookmarks and Settings' cache count heal after a failed read (they went stale until a relaunch, the reader's return or the tab's next appearance); the Almanac and the Library summary show loading, not the empty card, when a read fails before the first list, restart after 2–60 s (was a constant 2 s) and report once per outage (was once every 2 s); Words keeps the same policy, now made in Data, and its observations still do not run while the tab is hidden; a database that never reads keeps the screens loading.

**Smoke test.** `SavedWordsSmokeUITests.testSavedWords` (on the iPhone and the iPad; the real en→de
pack, skipped without `TEST_RUNNER_BERGAMOT_PACKS`): the five tabs in order and the empty Words
tab; Save in a word's bubble ("Saved to dictionary", the bubble stays), Save again ("Already in
your dictionary"); the list ("1 saved word", "TODAY", the row's label and value, the EN pill); a
swipe's Delete cancelled in the alert keeps the word; the search ("zz" and "%" show "No words
match" with "1 saved word" and no hint, the word's first two letters find it), during which the
cancelled delete's alert does not come back; the search ends with the iPhone's "Close" (required
there) or, on the iPad, by emptying the field; the detail (word, translation, "<title> · ch. N",
the quoted context); a note ("Note saved", shown in the detail); Delete through the alert ("Word
deleted", the empty list and "0 saved words").

## Reading sessions and the Almanac

Plan 4D: the reader times how long a book is read. `ReaderSessionTracker` (`App/Reader`, on
`viewModel.sessions`; it keeps its own "app active" flag, fed by `ReaderViewModel`) runs a session exactly while the book is on screen and the app is not in the
background. `ReaderViewModel` drives it: it starts when the book shows (`shown()`, from
`ReaderReady.onAppear`, unless the app is in the background) and when the app becomes active again;
it ends when the app enters the background, when the app terminates and when the book's screen goes
(`hidden()`: Back, another book, a tab switch). The view model hears the app's activity from one
source, `AppActivity` (`App/AppActivity.swift`): `UIKitAppActivity`, built once by `AppContainer`,
turns UIKit's will-resign-active, did-enter-background (heard about 40 ms before SwiftUI's
`.background`), did-become-active and will-terminate into events delivered inside the notification;
tests drive a `FakeAppActivity`. It is the app's one source: the reader's translation (the
"away" of a cut paragraph download), the Catalog (a cut book download's return), the speech stop, the
Library summary and the Almanac (a refresh at every became-active) hear the same one, each for its
owner's life, and no view reads `scenePhase` (only the placeholder shimmer keeps its own UIKit
observers: it needs will-enter-foreground). While the book shows, will-resign-active and did-enter-background
also make the list report its place (becoming active does not), and the background / the return
reach the translation (`backgrounded`, `foregrounded`). `.inactive` alone (Control
Centre, a system alert, the app switcher's first moment), sheets, the word bubble and rotation leave
it running; a kill while the app is only inactive — swiped away from the app switcher without
will-terminate being delivered — can lose the running session. The end time is taken at the event
and the write through `EndReadingSessionUseCase` (under 15 s nothing is stored) starts at once, off
the main actor; background work ("Reading session") is begun beside it and ends when the write does
(its begin waits for the main actor, the write does not); will-terminate waits up to 2 s for every
write still running; a failed write is reported
("Reading session write failed"), never shown.

A session stores the book's content key and title, the language at its end (the translation's
source when the book is translatable, else the unsupported code it was detected as, else "und") and
`paragraphsRead`, the advance from where it started (never shown). The end reads
`viewModel.position`, which the list has just reported: leaving the book and entering the background
flush the list's place before the session ends, so a scroll just before leaving counts.

**The maths is Core's.** Data observes the rows only (`observeSessions(since:)`, `startedAt >= since`
ordered by `startedAt`, then id, on `index_reading_sessions_startedAt`); every figure is computed in
MirrolitCore (`ReadingStats`, `AlmanacFigures`, `LibrarySummary`) with an injected `now` and
`Calendar` (the app passes the clock and `.current`). A session counts wholly on the local day it
started (a `ReadingDay` key in the calendar's time zone, never `startOfDay`); seconds are summed per
day, book or language, then divided by 60. The windows are calendar days (the user's answer of
2026-12-23; Android: rolling 24-hour periods), all computed in `ReadingStats.since` as a
`StatsWindow` (its first `ReadingDay`): today is since local midnight; Week, Month, Year and All time
are today and the 6, 29, 364 and 3649 days before; the Library's "this week" (minutes and words) is
the Week's, "+N MIN TODAY" today's — at 08:00 last night's session is not today's. A session over
midnight counts wholly on the day it started; a day whose midnight does not exist (daylight saving
starting at 00:00, Cairo or Santiago) starts at its first instant. The repository is asked for the
rows since the day before the first day at 00:00 UTC (`queryBound`, earlier than that day in any
time zone) and Core keeps those on the window's days. The figures are recomputed from the clock on
every list, on a range change, when the screen appears and when the app becomes active (`AppActivity`).

**The Almanac tab** (`chart.bar`, between Catalog and Words) follows the sessions of the last 3650
days and every saved word while it shows (neither stream ends by itself: a failed read is observed
again in `MirrolitData`, "Stored-data streams", and the last list stays; until both have delivered a
list the figures — the Library's summary's too — are still loading and nothing shows, never the
empty card, also when the first read fails; one caller, the screen's `.task`, and a second call waits for the first). Under the title, the range (`almanac_range`: Week, Month, Year,
All time). Nothing read in the range and no streak: the empty card (`almanac_empty`,
`almanac_empty_title` "Open a book to start tracking your reading.", `almanac_empty_body`).
Otherwise the cards, one per row on compact width and Android's three weighted rows on regular
width: the streak (`almanac_streak`, "N day streak", "Longest: …"); minutes, pages (minutes × 2)
and saved words (`almanac_stat_minutes` / `_pages` / `_words`, label "N minutes", value the caption:
"of 180 this week" on Week, else "this month", "this year", "all time"); the week's bars
(`almanac_week_chart`, Swift Charts, today − 6 … today; each bar's "Nm" above it, not drawn at the
accessibility text sizes, where each bar's accessibility value still carries its minutes); the
26-week heatmap (`almanac_heatmap`, one accessibility element valued "N ACTIVE DAYS · M MIN" ("1 ACTIVE DAY" for one), its
summary text); time by book (`almanac_books`, rows `almanac_book_<i>` labelled with the title and
valued "NM", top 8, or `almanac_books_empty`); languages (`almanac_languages`, rows
`almanac_lang_<i>` labelled with the badge and valued "N MIN", or `almanac_langs_empty`).

**The Library's summary** (`LibrarySummaryModel`, the sessions of the last 365 days and every word,
followed while the Library shows): the line "N minutes of reading this week · M words saved."
(`library_stats_line`, only when either is above 0), the streak ribbon (`library_streak`, one
element: label "N-day streak · keep it warm" or "Start your streak", value "N/180m"; seven decorative
bars; two rows on compact width, one on regular) as the first rows of the Library's scroll — also
while a search runs, but never above an empty library (no line, ribbon or "+N MIN TODAY" when the
library has no book; the reading history stays in the Almanac) — and "+N MIN TODAY" (`continue_minutes_today`) on the
Continue card.

**The smoke test** `AlmanacSmokeUITests.testAlmanac` (no pack; on the iPhone and the iPad) launches
with `-debugSessionHeadStart 300`, so each session is 300 s plus the real time it lasted. It measures
its own time E from the first open to the last leave and checks that k sessions show N minutes with
5k ≤ N ≤ 5k + ⌊E / 60⌋ (a lost session falls below, a doubled one above while E < 300 s; it fails at
E ≥ 240 s, "too slow to tell a lost or doubled session"). The journey: the five tabs and the empty
Almanac in every range, the Library with nothing read; two sessions (one ended by Home, one by Back);
the Library's line, ratio and "+N MIN TODAY"; the Almanac's minutes, pages, heatmap, book and
language, and "all time"; a third session ended by Home, the process killed the moment XCUITest reports the app in the
background, the relaunched Almanac counting it. (Measured in the simulator: the write is done about
0.63 s after Home, before the background is reported at about 1.0 s. Before the tracker ended on
did-enter-background, the write's task waited about 256 ms for the main actor after SwiftUI's
`.background` phase, and that kill lost the session.) Only "+N MIN TODAY" depends on the date ("today" is since local midnight): checked strictly when the first session, less the 300 s head start, began today; across midnight it may be absent or at most N.

**Differs from Android.**
1. One observed query of the rows, the maths in Core with an injected calendar (Android: three SQL aggregates with `'localtime'`).
2. Ties ordered: books with equal minutes by title, languages by code (scalars ascending).
3. The lifecycle: a session runs while the book is shown and the app is not in the background; `.inactive` changes nothing, rotation keeps one session, a book loaded in the background starts none; it ends on did-enter-background and will-terminate, written at once while background work holds the app.
4. A session for a book whose row is gone is kept with no book (Android's insert fails its foreign key).
5. A failed write is reported as a non-fatal, never a crash; a cancellation is not reported.
6. The week chart takes today − 6 … today from every followed session and is scaled by those seven days.
7. The heatmap shows the last 26 weeks whatever the range, today drawn, and its summary counts those days.
8. A book's bar with every book at 0 minutes is empty (Android divides by 0).
9. Language badges use `Language.badge` ("UA" for Ukrainian; Android "UK"); otherwise Android's `languageBadge`.
10. The figures follow the clock: every window and "today" is recomputed on each list, range change, appearance and activation.
11. The system's components: a navigation title and a segmented range picker in place of Android's header, Android's cards and fonts, a Swift Charts week chart without axes, a `Canvas` heatmap as one accessibility element, the `chart.bar` icon; the Library's summary as the first rows of its scroll.
12. No greeting or date eyebrow above the Library.
13. The tab order is Library, Catalog, Almanac, Words, Settings (Android's).
14. Every window counts calendar days (today since local midnight, a week = today and the six days before; Android: rolling 24-hour periods; the user's answer of 2026-12-23).
15. The heatmap's summary says "1 ACTIVE DAY" for exactly one day (Android "1 ACTIVE DAYS"; the user's answer of 2026-12-23).
16. No summary (line, ribbon) above an empty library (Android shows the ribbon there; the user's answer of 2026-12-23).

## Read aloud

Plan 4C: the app says a word, never a paragraph or the book.

**Listen.** The word bubble's chip row starts with Listen (`word_popup_listen`), for a WORD and a
SENTENCE, in every state of the lookup and always enabled; then Retry after a failed lookup, then
Save for a WORD. The chips are one row of equal shares when the widest label fits its share on one
line; otherwise (320 pt at an accessibility size) they stack, each the bubble's width, so no label
breaks mid-word (`ChipRow`; the user's answer of 2026-12-23). The row is pinned under the text,
which scrolls above it, unless that would leave the text less than 60 pt (`minDetailsHeight`:
stacked chips at an accessibility size on a short reader); then the chips scroll after the text. It speaks the selected original text (trimmed as Kotlin's `trim()`), never the
translation, in the language the paragraph's lookup and Save use (`wordLanguageCode` through
`speechLanguageCode`: the paragraph's own language when it was detected as another one). An
untranslatable book speaks the code it was detected as; one detected as romanised text
("hi-latn") or as nothing has no speech language. Listen changes nothing else (the selection, the
bars, the translation, the reading position), and the bubble stays open.

**Pronounce** (`word_detail_pronounce`, SF Symbol `headphones`) sits between "Add note" and
"Delete" in a saved word's detail and speaks the word in its `sourceLang`, never its target.
**Settings' "Read aloud"** section, after Storage and before About: "Speech rate" and "Pitch"
(`settings_tts_rate` / `settings_tts_pitch`, "×1.00" shown beside the label; continuous sliders over
0.5…2.0, stored globally as `tts_rate` / `tts_pitch` on every change; VoiceOver reads a row once: the
row's texts are hidden from accessibility and the slider is labelled "Speech rate" / "Pitch" and
valued "×1.00" — tests read the value from the slider) and "Test voice"
(`settings_test_voice`), which says a sample sentence of the target language in its voice
(`SettingsViewModel.voiceSample`, one per language since the user's answer of 2026-12-23: English
"The quick brown fox jumps over the lazy dog.", Russian "Съешь же ещё этих мягких французских
булочек.", German "Franz jagt im komplett verwahrlosten Taxi quer durch Bayern." and so on; Android
gives every target but Russian the English sentence).

**No voice, the stops, the audio session.** The app has one synthesizer
(`AppContainer.speechSynthesizer`, `SystemSpeechSynthesizer` in `MirrolitData/Speech`); every caller
speaks through `WordSpeaker`, and a new word cuts the one speaking. When the device has no voice for
the language nothing is spoken and the screen's `TransientNotice` names the language and the way out,
"No German voice on this device — add one in Settings › Accessibility › Spoken Content" (the language's English name from `Language.englishName`; for a code that is not one
of the app's languages, or no language, "No voice for this language"), for 4 s (the other notices
2 s); it wraps — never cut — inside 16 pt margins at 320 pt and the accessibility sizes; the button
stays enabled. Speech stops when the reader closes, when it switches to another
book and when the app goes to the background; closing the bubble or leaving Words or Settings does
not stop it. While a word is spoken the audio session is `.playback` / `.spokenAudio` /
`.duckOthers` (heard with the silent switch on, other audio lowered); after the last word ends it
is deactivated with `.notifyOthersOnDeactivation`, so other audio comes back. Rate and pitch are
read at every word.

**Ids:** `word_popup_listen`, `word_detail_pronounce`, `settings_tts_rate` (label "Speech rate", value "×1.00"),
`settings_tts_pitch` (label "Pitch", value "×1.00"), `settings_test_voice`, and in Debug builds
under `-debugSpeech` the probe `debug_speech` (label "Last speech", value the last utterance).

**Differs from Android.**
1. No English fallback: no voice for the language → nothing spoken, "No <Language> voice on this device — add one in Settings › Accessibility › Spoken Content" ("No voice for this language" for a code the app does not know) for 4 s (the user's answers of 2026-12-19 and 2026-12-23).
2. Speech stops on reader close, book change and when the app enters the background (`AppActivity`; Android never stops).
3. The audio session is `.playback` / `.spokenAudio` / `.duckOthers`, deactivated after the last word (Android asks for no audio focus).
4. The rate is mapped: `AVSpeechUtteranceDefaultSpeechRate × rate`, clamped to the system's range (×2.00 is the system's fastest); the pitch is taken as it is.
5. A romanised ("hi-latn") or undetected untranslatable book has no speech language (Android: a Hindi or an English voice).
6. The voice is chosen: the system's voice for the code, else an installed voice of the language (same tag, then the device's region, then the likely region, then any); never a novelty or personal voice.
7. Stored rate and pitch are clamped on read too (NaN reads as the default).
8. The value label is always "×1.00" with a full stop (`en_US_POSIX`).
9. The system's look with Android's copy: Listen a `BubbleChip` at least 44 pt tall, Pronounce with `headphones`, `Slider`s, the Settings notice 16 pt above the bottom safe area.
10. "Read aloud" sits after Storage and before About (Android has no About: there it is before Premium).
11. No pending utterance: the synthesizer takes a word at once (it is created on the first one).

**Smoke test.** `ReadAloudSmokeUITests.testReadAloud` (on the iPhone and the iPad; the real en→de
pack, skipped without `TEST_RUNNER_BERGAMOT_PACKS`; `-debugSpeech -debugSpeechNoVoice de`, so no
sound and no German voice): Settings' headers Storage, Read aloud, About in that order, both values
"×1.00", the rate slider at ×1.50 or more after a drag to its end (XCUITest's drag can stop just short of it), Test voice saying "No German voice on this device — add one in Settings › Accessibility › Spoken Content" with
nothing spoken; Listen on a pressed word speaking it in English, not at the default rate (the bubble stays; that it speaks at exactly
the rate set in Settings is `AppContainerTests`' "the speech rate set in Settings is the rate the open
reader's Listen speaks with"); the speech stopped by leaving the reader, and again by Home after a second Listen; a saved
word's Pronounce speaking it in English.

## Translation core

Everything translation needs below the screen (Plan 2A). The app builds it once:
`TranslationComposition` (`App/Translation/`), held by `AppContainer.translation`, calls
`OfflineHQ.make` over `AppPaths.bergamotDir` with the bundled `manifest.json` and `ssplit/` (both by
reference from the Android assets; a missing or unreadable one, or a missing prefix list of the
twelve, is a launch failure), and hands out one `ReaderTranslationEngine` per reader
(`makeEngine()`, each with its own `ParagraphLanguage`), `download` (the repository's own
`prepare`) and the settings (built off the main actor: they read the Keychain). Every pack download —
a reader's segment, "Download and translate", a retry, both legs of a pivot — runs inside a UIKit
background task: the repository's Offline HQ is `BackgroundPreparedProvider` over
`OfflineHQ.provider` (no task for an installed pack; a download the system cuts ends with
`BackgroundWorkCutError` and resumes from its `.part`; the use case ends a request cut so as it ends
a cancelled one). A paragraph's "Download and translate" that was cut is decided by Core's
`CutDownloadRule`, as the Catalog's downloads: cut in the background it waits and every return starts
it again; cut otherwise it starts again once per tap, then the button shows the failure. A memory warning unloads every model.

- **MirrolitCore** holds the rules, tested on macOS: `Language`, `TranslationProvider` (Offline HQ,
  System, Quick Translate, Google Cloud, DeepL, Azure), `TranslationRepositoryImpl` (cache, usage counters,
  sentence splitting, `resolve()`: the fallback engine is Offline HQ), `TranslateTextUseCase` (the
  states a reader shows, the error wording), `Sentences` and `Abbreviations`, `ParagraphLanguage`,
  `DetectBookLanguageUseCase`, `TranslatorSettingsImpl`, the cache key.
- **MirrolitData** implements the ports: `TranslationCacheStore` (GRDB), `TranslationUsageTracker`,
  `NLLanguageDetector`, and Offline HQ — `BergamotManifest` (Android's
  `app/src/main/assets/bergamot/manifest.json`, read as it is), `BergamotModelStore` (packs in
  `AppPaths.bergamotDir/<src>-<tgt>/`, downloaded resumably, every file hash-checked into
  `hashes.v1`, installed when the marker `installed.v1` is written last; leftovers go at the app's
  start, below), `BergamotEngine` (the
  library on one thread of its own, two models resident), `SplitPrefixes` (Moses' prefix lists,
  read in place from a folder: Android's `app/src/main/assets/bergamot/ssplit`) and
  `BergamotTranslationProvider` (a pair through English when neither side is English).

**Composition.** `OfflineHQ.make(rootDir:manifest:fetcher:prefixDirectory:bridge:crashReporter:)` is
the one place the store, engine, prefix lists and provider are wired: the engine verifies a pack
through the store before its first load; a pack it finds damaged is deleted only if it is still the
install the provider saw (`markCorrupt(_:observed:)`), and the provider downloads it again once in
the same call. Give `OfflineHQ.provider` to `TranslationRepositoryImpl` under `.bergamot` and
`OfflineHQ.prefixes` as its `AbbreviationSource`, so both sentence splitters read the same lists.

**Leftover packs.** Once at each start of the app, in a background task nothing waits for,
`BergamotModelStore.removeLeftovers` removes the pack folders nobody will use again: one stamped by
another manifest version (or without a stamp) at once, an unfinished download of the current version
once nothing in it has changed for 7 days (until then the next download resumes its `.part`). An
installed pack is never removed, nor a folder whose marker, stamp or dates cannot be read, nor a
name that is not `<src>-<tgt>` of a pair the app knows. Each folder is judged under its pair's lock;
a pair being downloaded is skipped. A folder that cannot be removed is tried again at the next start;
nothing is shown. (Android keeps such folders.)

**Tests.** The simulator run of MirrolitData (commands above) includes `OfflineHQEndToEndTests`:
`TranslateTextUseCase` over the first chapter of `e2e/books/en-novel.epub`, en→de, with the real
store, engine and GRDB cache, the pack served gzip-compressed from `ios/tools/bergamot/packs/ende`
(`LocalPackFetcher`); then the same chapter from the cache, then a restart over a pack with a deleted
shortlist (deleted, downloaded again, translated). `OfflineHQNetworkTests` is the only test that
touches the network and runs only with `TEST_RUNNER_MIRROLIT_NETWORK=1`: it downloads the en→de pack
named in the shipped manifest from its `baseUrl` (each request carries the URL,
`Accept-Encoding: identity` and, when it resumes a cut transfer, `Range: bytes=<offset>-`; nothing
else), verifies it and translates one sentence.

## The catalog

The Catalog tab lists free public-domain books from two sources, picked with the segmented
control at the top:

- **Classics** is Project Gutenberg (the label keeps that name out of the app): its OPDS feed
  at gutenberg.org, the most-downloaded list for an empty query, the search feed otherwise; a book
  is the feed's `…/ebooks/<id>.epub.images` EPUB (gutenberg.org answers it with a 302, which the
  catalog's transport follows).
- **Standard Ebooks**: the public listing page `standardebooks.org/ebooks[?query=…]` (its OPDS feed
  is for patrons only); every book is English. The app takes listings and covers from it, never a
  book file: the site answers a download with a human check, which is not worked around.

Only page 1 is asked for. The first listing is fetched when the tab is first shown, never before;
a Classics book is fetched only by a tap on its row. Every catalog request goes through one transport
(`URLSessionCatalogTransport`: ephemeral, no cookies, no cache) with the User-Agent
`Mirrolit/1.0` and a fixed `Accept-Language: en`; an
answer over 8 MB (a listing, a cover) or 200 MB (a book) is refused. Request URLs are never logged,
and no message shown names a URL or a source.

**Standard Ebooks books come through the browser.** A book not in the library has "Get in browser":
its page, `https://standardebooks.org/ebooks/<slug>`, opens in the system's browser
(`SystemBrowser`), and a line under the picker says how it goes on ("Download the EPUB in the
browser, then open it in Mirrolit."). No browser is a message. The free tier's limit is not asked
then; the import of the file asks. A listed book has either a file (`CatalogBook.epubUrl`) or a page
(`pageUrl`), and only a source with files has a `CatalogDownloadClient`, so neither Read, nor the
cut rule below, nor Retry can ask the site for a file. The slug comes from a web page:
`StandardEbooksListing.pageURL` takes plain segments only, and a listing item with any other slug is
left out. A book an earlier version downloaded keeps "Read" while the library holds it (its key is
remembered, see 2 below) and opens without the network; the row follows the library, so after a
removal it is "Get in browser". A file imported from the browser is not tied to its row.

**An answer that is no book.** A download that does not start with a ZIP's `PK` (a login, donation
or human-check page sent with a 2xx) never reaches the import: "The catalog sent a web page instead
of the book. Try again later.", nothing kept, nothing reported (`CatalogNotABookError`). It is not an
outage, so the fallback below is not asked.

**Fallback and breaker.** When gutenberg.org fails as unavailable (HTTP 5xx), offline (no route,
no DNS) or unreachable (a timeout, a reset, TLS), the Classics tab asks Gutendex
(`gutendex.com/books/`) and downloads from the `gutenberg.pglaf.org` mirror, once. Unless both
failed as offline (the device has no network), a fallback opens a breaker: for 10 minutes every
Classics search and download goes straight to the fallback. The breaker lives in memory; a
relaunch closes it. Both down: "This catalog is temporarily unavailable. Try again later." (no
source named) with Retry.

**A catalog book becomes a library book** only through the Library's import
(`ImportBookUseCase`), so the free tier's three-book limit applies as to any file.

**A book that is ready while another tab shows is not opened**, neither then nor on the return: the app
says `“<title>” is in your library` for 4 s (`AppContainer.notice`, drawn over whatever tab shows, no
touches taken, announced to VoiceOver). The same for a Library import and for a download started again
after a system cut. See "A reader only in the selected tab" below. `HiddenDownloadSmokeUITests` runs it.

**A download the system cut starts again.** A "Read" download runs inside background work; when
the system's background time runs out `BackgroundWork` itself throws `BackgroundWorkCutError` (only
when the expiry fired, the caller did not cancel and the body ended with a `CancellationError`; a
stray `CancellationError` with no expiry is not a cut), which `BackgroundCatalogRepository` passes on
as `CatalogDownloadCutError`, the use case's `.cut` (no file, no row, the row enabled again, no
message). Core's `CutDownloadRule` (the one cut rule, also the reader's paragraph downloads) decides:
a cut while the app is away (`AppActivity.phase == .background` at the cut) waits with its row idle,
and every return to active (heard by `CatalogViewModel` for its life, whichever tab shows) starts it
again, its row showing the downloading state, with no limit across trips. A cut that arrives while
the app is not away (inactive counts as not away) starts it again at once, once per tap; the next such
cut gives up (idle row, no message); a cut while away is not counted, so a download started again
by a return still has that one restart. A real failure (a server error, offline) shows its banner and
never restarts, nor does a download its caller cancelled. A Read tap in between drops what waits (the
reader chose again), so it never runs beside another download; a book that is in the library by then
opens without a download.

**What differs from Android, on purpose:**

1. The downloaded EPUB is imported (keyed by its content, kept as `books/<key>.epub`) and the
   temporary file deleted; there is no `catalog/` folder.
2. Which library book a catalog book became is remembered (suite `catalog_downloads`): "Read" on a
   book still in the library opens it at once, without the network and without counting against
   the limit.
3. The limit is checked before the download: at the limit, a book that is not remembered and in
   the library shows "Library is full" and nothing is fetched.
4. Error texts are fixed English, never the platform's error text.
5. The system's components in the tabs' look: a navigation title, the search field in the navigation bar, a segmented
   picker; the copy and the states are Android's. No Google Drive source.
6. Redirects are followed (the translators' transport refuses them).
7. The User-Agent is `Mirrolit/1.0`, with no link (the user's answer of 2026-12-19; Android sends
   `SplitReader/1.0` and the repository's address).
8. The Project Gutenberg tab is "Classics" (the user's answer of 2026-12-19; Android's
   "Open Library" is the name of a real, separate service).
9. A download the system cut in the background starts again by itself on the app's return
   (the user's answer of 2026-12-19; Android has no background cut). It is the only download the app
   ever starts without a tap: the user asked for this book with "Read", and the system, not the
   user, stopped it.

**Without the network:** `-debugCatalog <folder>` (below) answers every catalog request from a
manifest; the smoke test `CatalogSmokeUITests` runs the whole journey on it (popular list,
search, Standard Ebooks with a tap on "Get in browser", a download that opens the reader, offline, the fallback, the limit). The
real servers are not reached by any test.

## A reader only in the selected tab

`SelectedTab` (`App/Navigation`, made by `AppContainer`) owns which tab is selected; `RootTabs` binds to
it. The Catalog's and the Library's view models ask it before they open a book. Selecting another tab
closes the left tab's reader inside that call: the list reports its place, the session ends, and from
then on that reader stores nothing (`ReaderViewModel.leave`); then `openedBook` is cleared and SwiftUI
pops the screen. SwiftUI's own disappearances come some hundreds of milliseconds later (measured in
the simulator), when the book may already be open in the Library or deleted: they change nothing. A
reader hides the tab bar, so in practice only "Open in" changes the tab under one.

The alerts wait for their tab too: "Library is full" (a catalog download, an import), "Can't open this
book" and "Can't delete this book", asked for under another tab, show nothing there and come when the
tab is selected again, once; two waiting come one after the other. "Open in" never takes away an alert
that is up (SwiftUI does not present an alert that replaces another): it stays until the reader closes it,
the Catalog's "Library is full" as the Library's, and the next one follows.

## Open book

The file picker offers book files; Files shows the rest dimmed. The list follows the import's
extensions (`ImportBookUseCase.fileExtensions`: every parser's, and `fb2.zip`), so a new parser's files
are offered without another change. Files matches by content type, never by name, and an extension's
type is whichever an installed app or the system declared for it. So `BookFileTypes` asks the system,
each time the picker opens, for every type it knows for each extension, not only the app's own: a book
whose extension another app has claimed stays selectable, and so does one whose extension nobody has
declared (the system makes a type up from the name). Of a compound extension only the last part has a
type: `.fb2.zip` offers every zip and `.fb2.xml` every XML file (SVG pictures too). The type only dims; the
import still judges the name and the content, with the same messages as before: a file named `*.fb2.zip`
that holds no FB2, or several, says "This archive doesn't contain a single FB2 book."; any other zip that is
no book says "Unsupported format: photos.zip" and lists the formats.

`BookFileTypesTests` writes a file of each name and compares the type the system gives it. Not
covered by a test: the picker itself, and a second app that claims an extension.

**Differs from Android.** Android's picker offers every file (`*/*`). Here a book under a name that says
nothing (no extension, or another format's) is dimmed, though its content would open: rename it. A step
back from the builds before this list, whose picker offered every file.

## Open in Mirrolit

The app is an alternate viewer for EPUB (`org.idpf.epub-container`), FB2 (`io.mirrolit.fb2`,
extension `fb2`) and MOBI (`io.mirrolit.mobi`, extensions `mobi`, `prc`, `azw`); the last two are
imported type declarations of the app's own (`project.yml`, `info:`). `.fb2.zip` is import-only,
through "Open book": registering it would make the app an opener for every zip. Documents are not
opened in place: the system copies the file into `Documents/Inbox`, the app imports it like a picked
file (switching to the Library) and then deletes that copy, whatever the outcome. On the simulator,
`xcrun simctl openurl <device> file:///<host path>/book.epub` hands a host file to the app this way.

## Debug launch arguments

Compiled into Debug builds only (`App/Debug/DebugLaunch.swift`):

| Argument | Effect |
|----------|--------|
| `-debugFreshData` | Deletes `Application Support/Mirrolit`, `Caches/Mirrolit` and every `UserDefaults` suite the app opens (`DebugLaunch.erasedSuites`) before the library opens; erasing the `translator_keys_check` suite makes that launch remove the translator keys, as a fresh install's first launch does (from the Keychain; with `-debugTranslators`, from the in-memory store, the Keychain untouched): a run that depends on nothing left by an earlier one. A relaunch without it keeps the data. **It erases the app's whole library on whatever simulator (or device) the build runs on**; the smoke test passes it on every launch that starts a test. |
| `-debugImport <path>[,<path>…]` | Imports those files at start through the Library's own import, in order, without opening any of them (the Library stays on screen). The simulator reads the host's paths, e.g. the fixtures in `e2e/books`. |
| `-debugPacks <folder>` | Offline HQ downloads come from that host folder instead of the network (`DebugPackFetcher`): `<folder>/<src><tgt>/` with `model.bin`, `vocab.spm` (`vocab.trg.spm`) and `lex.s2t.bin` — the layout of `ios/tools/bergamot/packs` (`fetch-pack.sh en de`). A pair without a folder fails as a download without network does. The folder must be an absolute host path; a missing value, a relative path (the network is used then) or a folder that does not exist is logged at launch (subsystem `io.mirrolit.app`, category `debug`). |
| `-debugChromeStops` | The app stops at a text on a ground its role does not declare ("The tabs' look"); without, the pair is only logged. `SmokeTestCase.launch` always passes it. |
| `-debugPackDelay <seconds>` | With `-debugPacks`, the local fetcher waits that long before it serves a pack's model file (once per fetch of it), so a pack's download — "Preparing translation…" — lasts long enough to be seen; `testTranslators` passes 5, the launch of `testTranslation` that drags over awaited rows 12 (its other launches pass 0). Absent, empty, not a number, 0 or negative: no delay (the other smoke tests pass none). |
| `-debugTarget <language code>` | Stores that target language at launch (`de`, `fr`, …); an unknown code is ignored. |
| `-debugTranslators` | No translator reaches the network or Apple's Translation framework (`App/Debug/DebugTranslators.swift`). The online engines' transport is `DebugTranslationTransport`: it answers Quick Translate, Google Cloud, DeepL and Azure each in that service's own response format (so the engines' real parsing runs) with the translation `[<PROVIDER>] <original text>` (`[DEEPL] Hello.`), and answers 401 to the key `bad`; it logs nothing. System (Apple) is `DebugSystemBackend`: English, German and Russian; every pair of them is "supported, not installed" until `DebugSystemDownloads.install(source:target:)` marks both languages downloaded (where iOS's sheet would), then it translates as `[SYSTEM] <text>`; before that a translate throws "not downloaded"; any other pair is unsupported. The keys go through the app's one key store as in production, but its items are `DebugKeychainItems`, kept in the process's memory: nothing is written to the Keychain, and the keys are gone when the app ends. Without the flag the Keychain is the real one (`SecItemKeychain`). |
| `-debugCatalog <folder>` | No catalog request reaches the network (`App/Debug/DebugCatalog.swift`): every search, book download and cover is answered from `<folder>/catalog.json`, an array of `{"url": "<absolute URL>", "file": "<absolute path>"}` (a 2xx with that file's bytes), `{"url": …, "status": 503}` (that HTTP status) or `{"url": …, "error": "offline"}` / `"timeout"`, each optionally with `"delaySeconds"`. A URL matches only exactly (the whole string, as the clients build it); a URL not listed fails as a host that cannot be found (offline). "Get in browser" opens nothing either: the app says that no browser is available. The manifest is read at every request, so a test may rewrite it between steps. A missing value, a relative folder or a folder without `catalog.json` is logged at launch (subsystem `io.mirrolit.app`, category `debug`) and every catalog request then fails as offline — never the network. |
| `-debugSpeech` | Nothing is heard (`App/Debug/DebugSpeech.swift`): the app's real `SystemSpeechSynthesizer` (the trim, the voice choice, the rate mapping, the stops) runs over `DebugSpeechOutput`, which has a voice `debug.<code>` for every language and records each utterance without sound, and over an audio session that does nothing. A Debug-only 1 × 1 element `debug_speech` over the tabs (label "Last speech") reads the last utterance: `<voice>\|<rate>\|<pitch>\|<text>\|speaking`, or `…\|stopped` once it was cut (rate and pitch with two decimals; empty before the first). |
| `-debugSpeechNoVoice <code>[,<code>…]` | With `-debugSpeech`, those language codes have no voice (`testReadAloud` passes `de`: Test voice and a German word say "No German voice on this device — …"). |
| `-debugSessionHeadStart <seconds>` | Every reading session starts that long before it really began (the readers' session clock reads early; the end's is the wall clock), so a session lasts that much more than the time really spent and the smoke test can count minutes without waiting. Absent, empty, not a number, not finite or negative: none. |

Pass them in Xcode (scheme → Run → Arguments) or with
`xcrun simctl launch <device> io.mirrolit.app.dev -debugFreshData -debugImport /path/a.epub,/path/b.fb2`.

## Related documents

- `golden/README.md` (repository root): the parser golden the Android tests write and the Swift
  tests read; the iOS parsers must reproduce it.
- `Packages/MirrolitCore/PARITY.md`: the evidence behind the parsers' Kotlin / Jsoup / KXmlParser
  compat layers, and how to re-run a probe against the Android side.
- `tools/bergamot/README.md` (in `ios/`): the engine build, its C API contract, open items for
  Phase 2 and licences.
- `Spikes/ReaderSpike/FINDINGS.md`: what the reader-list spike measured, and its limits.
- `THIRD_PARTY_LICENSES.md` (repository root): third-party licences of the native engine.
