import Foundation
import MirrolitCore
import MirrolitData

/// The composition root (manual DI, Android's Hilt modules): builds the Library's pieces once and
/// hands them to the screens. Starts the orphan sweep (`SweepOrphanBookFilesUseCase`) once, in the
/// background; every import waits for it (`LibraryViewModel`), so the sweep never judges the files
/// of an import that has just begun. The same task then removes the "Open in" copies left in the
/// Inbox over an hour ago (`IncomingFiles.removeStaleInboxCopies`). Another task, which nothing waits
/// for, removes leftover language-pack folders (`BergamotModelStore.removeLeftovers`).
@MainActor
final class AppContainer {
    let paths: AppPaths
    /// The system's `Documents/Inbox`, where "Open in" files arrive.
    let inbox: URL
    /// Where handled failures go: nothing yet (Crashlytics arrives in Phase 5).
    let crashReporter: any CrashReporter = .none
    let library: any BookLibraryRepository
    /// The bookmarks on the app database: each reader's `ReaderBookmarks` writes through it.
    let bookmarkRepository: any BookmarkRepository
    /// The saved words on the app database: each reader's `ReaderWordSaver` saves through it.
    let savedWordRepository: any SavedWordRepository
    let files: any BookFiles
    let preferences: any ReadingPreferences
    /// The reading appearance every screen draws with (Settings, the app's scheme and tint, the reader).
    let appearance: LiveAppearance
    let entitlement: any EntitlementRepository
    let parse: ParseBookUseCase
    let addBook: AddBookToLibraryUseCase
    let deleteBook: DeleteBookUseCase
    let importBook: ImportBookUseCase
    /// The start's orphan sweep (and Inbox clean-up): imports await it.
    let startupSweep: Task<Void, Never>
    /// The start's clean-up of leftover language-pack folders: nothing waits for it (tests do).
    let packCleanUp: Task<Void, Never>
    /// Reads picture sizes when the reader loads a book.
    let pictureSizes = PictureSizes()
    /// Offline HQ, the translation repository, settings and detector: the app's one instance.
    let translation: TranslationComposition
    /// The catalog's one transport: its searches, its book downloads and its covers.
    let catalogTransport: any CatalogTransport
    /// Turns a catalog book into a library book (through `importBook`).
    let openCatalogBook: OpenCatalogBookUseCase
    /// Which library book each catalog book became.
    private let catalogDownloads: any CatalogDownloads
    /// Opens a catalog book's page in the browser.
    private let openInBrowser: @MainActor (URL) async -> Bool
    /// The app's one synthesizer: every Listen, Pronounce and Test voice speaks through it, so a new
    /// one cuts the one before.
    let speechSynthesizer: any SpeechSynthesizer
    /// The reading sessions on the app database: each reader's `ReaderSessionTracker` writes through it.
    let readingSessionRepository: any ReadingSessionRepository
    /// The app's activity from UIKit's notifications: one for the app's life; every reader, the
    /// Catalog, the Library summary, the Almanac, the speech stop and System's languages hear it.
    let appActivity: any AppActivity
    /// Which tab is selected: `RootTabs` binds to it, the Catalog and the Library ask it before they
    /// open a book, and leaving a tab closes that tab's reader (`SelectedTab`).
    let selectedTab = SelectedTab()
    /// The app's own notice, drawn over whatever tab shows: a book that became ready while its tab
    /// was not selected.
    let notice = TransientNotice()
    /// The speech stop (`SpeechLifecycle`): heard for the container's life.
    private var speechStop: AppActivityObservation?
    /// `translation.systemLanguages` asks the system only while the app is active: heard for the
    /// container's life.
    private var systemLanguagesActivity: AppActivityObservation?
    private let catalog: any CatalogRepository
    /// Where pack downloads, catalog book downloads and reading-session writes run.
    private let background: any BackgroundWork
    /// How much earlier than the wall clock every reading session starts (Debug: `-debugSessionHeadStart`).
    private let sessionHeadStart: Duration

    /// The app's own container, with the `UserDefaults` suites of the reading data, entitlement and
    /// translation. `fetcher`: where packs come from (nil: the network; Debug: `-debugPacks`).
    /// `translators`: nil is production (the network, the Keychain, Apple's translation); Debug:
    /// `-debugTranslators`. `catalogTransport`: nil is the network. `openInBrowser`: see `init` (Debug: under
    /// `-debugCatalog` nothing opens). `speech`: the synthesizer made over the
    /// container's preferences; nil is the system's (Debug: `-debugSpeech`). `sessionHeadStart`: see `init`
    /// (Debug: `-debugSessionHeadStart`).
    static func live(
        fetcher: (any PackFetcher)? = nil, translators: TranslatorBackends? = nil,
        catalogTransport: (any CatalogTransport)? = nil,
        openInBrowser: (@MainActor (URL) async -> Bool)? = nil,
        speech: ((any ReadingPreferences) -> any SpeechSynthesizer)? = nil,
        sessionHeadStart: Duration = .zero
    ) throws -> AppContainer {
        try AppContainer(
            paths: AppPaths.container(), inbox: AppPaths.inbox(), stores: { UserDefaultsStore(suiteName: $0) },
            translators: translators ?? .production(), fetcher: fetcher, catalogTransport: catalogTransport,
            openInBrowser: openInBrowser, speech: speech, sessionHeadStart: sessionHeadStart)
    }

    /// `stores` gives the key-value store for a suite name (`ReadingProgressManager.suiteName`,
    /// `EntitlementRepositoryImpl.suiteName`, `TranslationComposition`'s two); tests give in-memory
    /// stores. `now`: the clock the Inbox and language-pack clean-ups judge ages by. `resources`: the
    /// bundle Offline HQ's manifest and prefix lists are read from (a missing or unreadable one throws
    /// `TranslationLaunchError`). `translators`: the online engines' transport, the Keychain and
    /// Apple's translation (no default: a test passes fakes, so none touches the real Keychain).
    /// `fetcher`: nil is the network. `catalogTransport`: the catalog's requests (nil: the network,
    /// `URLSessionCatalogTransport`); nothing is asked until the Catalog's first search.
    /// `openInBrowser`: opens a catalog book's page, false when nothing could (nil: the system's
    /// browser, `SystemBrowser`; a test passes its own, so none leaves the app).
    /// `background`: where pack downloads, catalog book downloads and reading-session writes run (the
    /// system's background tasks by default; tests record it). `speech`: makes the app's one synthesizer
    /// over the container's preferences (`SystemSpeechSynthesizer` when nil; tests give a fake, so none
    /// speaks). `sessionHeadStart`: every reading session starts this much earlier than it really
    /// began, so it lasts that much longer (the smoke test's minutes without waiting); its end is the
    /// wall clock. `appActivity`: nil is UIKit's (`UIKitAppActivity`); tests give a fake.
    /// `systemClock`: the time between the questions about System's languages (`SystemLanguages`).
    init(
        paths: AppPaths, inbox: URL, stores: (_ suiteName: String) -> any KeyValueStore,
        translators: TranslatorBackends,
        now: @escaping @Sendable () -> Date = { Date() },
        resources: Bundle = .main, fetcher: (any PackFetcher)? = nil,
        catalogTransport: (any CatalogTransport)? = nil,
        openInBrowser: (@MainActor (URL) async -> Bool)? = nil,
        background: any BackgroundWork = ApplicationBackgroundWork(),
        speech: ((any ReadingPreferences) -> any SpeechSynthesizer)? = nil,
        sessionHeadStart: Duration = .zero,
        appActivity: (any AppActivity)? = nil,
        systemClock: some Clock<Duration> = ContinuousClock()
    ) throws {
        let assets = try TranslationAssets.bundled(resources)
        self.paths = paths
        self.inbox = inbox
        let crashReporter = crashReporter
        let database = try AppDatabase(path: paths.databaseFile)
        let library = BookLibraryRepositoryImpl(database: database, filesDir: paths.filesDir, crashReporter: crashReporter)
        let files = AppPrivateBookFiles(filesDir: paths.filesDir)
        let entitlement = EntitlementRepositoryImpl(store: stores(EntitlementRepositoryImpl.suiteName))
        let preferences = ReadingProgressManager(store: stores(ReadingProgressManager.suiteName))
        let environment = ParserEnvironment(filesDir: paths.filesDir, cacheDir: paths.cacheDir)
        let parse = ParseBookUseCase(
            parsers: ParseBookUseCase.standardParsers(crashReporter: crashReporter),
            environment: environment, crashReporter: crashReporter)
        // One lock for every library write: a delete never runs inside an import of the same book.
        let lock = LibraryLock()
        let addBook = AddBookToLibraryUseCase(library: library, entitlement: entitlement, lock: lock)
        self.library = library
        bookmarkRepository = BookmarkRepositoryImpl(database: database, crashReporter: crashReporter)
        savedWordRepository = SavedWordRepositoryImpl(database: database, crashReporter: crashReporter)
        readingSessionRepository = ReadingSessionRepositoryImpl(database: database, crashReporter: crashReporter)
        self.background = background
        self.sessionHeadStart = sessionHeadStart
        self.files = files
        self.entitlement = entitlement
        self.preferences = preferences
        appearance = LiveAppearance(preferences: preferences)
        speechSynthesizer = speech?(preferences) ?? SystemSpeechSynthesizer(preferences: preferences)
        let appActivity = appActivity ?? UIKitAppActivity()
        self.appActivity = appActivity
        self.parse = parse
        self.addBook = addBook
        deleteBook = DeleteBookUseCase(library: library, preferences: preferences, files: files, lock: lock)
        importBook = ImportBookUseCase(
            files: files, keys: FileBookContentKeys(), library: library, addBook: addBook, parse: parse,
            maxUnwrappedBytes: environment.textBudget)
        translation = TranslationComposition(
            paths: paths, database: database, preferences: preferences, stores: stores,
            crashReporter: crashReporter, manifest: assets.manifest, prefixDirectory: assets.prefixDirectory,
            fetcher: fetcher ?? URLSessionPackFetcher(session: URLSessionPackFetcher.productionSession()),
            background: background, transport: translators.transport,
            keyItems: translators.keyItems, systemBackend: translators.systemBackend, systemClock: systemClock)
        let catalogTransport = catalogTransport ?? URLSessionCatalogTransport()
        // A book download survives a short trip to the background; searches and covers do not need to.
        let catalog = BackgroundCatalogRepository(
            inner: CatalogRepositoryImpl(clients: [
                FailoverGutenbergClient(
                    primary: GutenbergCatalogClient(transport: catalogTransport),
                    fallback: GutendexCatalogClient(transport: catalogTransport), breaker: GutenbergBreaker()),
                StandardEbooksCatalogClient(transport: catalogTransport),
            ]),
            background: background)
        self.catalogTransport = catalogTransport
        self.catalog = catalog
        self.openInBrowser = openInBrowser ?? SystemBrowser.open
        let catalogDownloads = CatalogDownloadsStore(store: stores(CatalogDownloadsStore.suiteName))
        self.catalogDownloads = catalogDownloads
        openCatalogBook = OpenCatalogBookUseCase(
            catalog: catalog, downloads: catalogDownloads,
            importBook: importBook, addBook: addBook, library: library, files: files, crashReporter: crashReporter)
        let sweep = SweepOrphanBookFilesUseCase(library: library, files: files)
        startupSweep = Task.detached(priority: .utility) {
            await sweep()
            IncomingFiles.removeStaleInboxCopies(in: inbox, now: now())
        }
        packCleanUp = Task.detached(priority: .utility) { [store = translation.offlineHQ.store] in
            await store.removeLeftovers(now: now())
        }
        // Speech stops when the app enters the background (Android never stops).
        speechStop = appActivity.observe { [speechSynthesizer] event in
            if SpeechLifecycle.stops(at: event) { speechSynthesizer.stop() }
        }
        translation.systemLanguages.setActive(appActivity.phase == .active)
        systemLanguagesActivity = appActivity.observe { [systemLanguages = translation.systemLanguages] event in
            systemLanguages.setActive(event == .becameActive)
        }
    }

    /// The Library screen's view model: one for the app's life.
    private(set) lazy var libraryViewModel = LibraryViewModel(
        library: library, preferences: preferences, importBook: importBook, deleteBook: deleteBook,
        startupSweep: startupSweep, crashReporter: crashReporter, tabs: selectedTab, notice: notice)

    /// The Settings screen's view model: one for the app's life (its streams are followed only
    /// while the screen shows).
    private(set) lazy var settingsViewModel = SettingsViewModel(
        translation: translation, preferences: preferences, synthesizer: speechSynthesizer)

    /// The Catalog screen's view model: one for the app's life (it is never torn down, so its
    /// search and download are never cancelled by leaving the tab). Its first search runs when the
    /// Catalog first appears, not here. It hears the container's one `appActivity` (a cut download's
    /// return).
    private(set) lazy var catalogViewModel = CatalogViewModel(
        catalog: catalog, openBook: openCatalogBook, library: library, downloads: catalogDownloads,
        openInBrowser: openInBrowser, startupSweep: startupSweep, appActivity: appActivity,
        tabs: selectedTab, notice: notice)

    /// The Words screen's view model: one for the app's life (its streams are followed only while
    /// the screen shows).
    private(set) lazy var wordsViewModel = WordsViewModel(
        repository: savedWordRepository, crashReporter: crashReporter, notice: TransientNotice(),
        synthesizer: speechSynthesizer, now: { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) })

    /// The Almanac screen's view model: one for the app's life (its streams are followed only while
    /// the screen shows; it refreshes at the container's `appActivity` became-active).
    private(set) lazy var almanacViewModel = AlmanacViewModel(
        sessions: readingSessionRepository, words: savedWordRepository,
        now: { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }, appActivity: appActivity)

    /// The Library's reading summary: one for the app's life (its streams are followed only while the
    /// Library shows; it refreshes at the container's `appActivity` became-active).
    private(set) lazy var librarySummary = LibrarySummaryModel(
        sessions: readingSessionRepository, words: savedWordRepository,
        now: { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }, appActivity: appActivity)

    /// The catalog rows' covers, through the catalog's transport: one cache for the app's life.
    private(set) lazy var catalogCovers = CatalogCovers(transport: catalogTransport)

    /// The reader's view model for the book `uri`: one per opened reader, with one notice that its
    /// Save and its Listen share (one notice under the top bar, a newer text replacing the older), and
    /// its session tracker over the container's sessions, hearing the container's one `appActivity`.
    /// `tab`: the tab whose reader it is; leaving that tab closes it (`SelectedTab`).
    func makeReaderViewModel(uri: String, in tab: AppTab) -> ReaderViewModel {
        let notice = TransientNotice()
        let reader = ReaderViewModel(
            uri: uri, files: files, parse: parse, preferences: preferences, appearance: appearance,
            pictureSizes: pictureSizes,
            makeTranslation: { [translation, preferences, appearance] uri, appActivity in
                ReaderTranslationModel(
                    uri: uri, composition: translation, preferences: preferences, appearance: appearance,
                    appActivity: appActivity)
            },
            makeBookmarks: { [bookmarkRepository, crashReporter] uri in
                ReaderBookmarks(uri: uri, repository: bookmarkRepository, crashReporter: crashReporter)
            },
            makeWordSaver: { [savedWordRepository, crashReporter] uri in
                ReaderWordSaver(
                    uri: uri, save: SaveWordUseCase(repository: savedWordRepository),
                    crashReporter: crashReporter, notice: notice)
            },
            makeSpeech: { [speechSynthesizer] in ReaderSpeech(synthesizer: speechSynthesizer, notice: notice) },
            makeSessions: { [readingSessionRepository, background, crashReporter, sessionHeadStart] uri in
                ReaderSessionTracker(
                    uri: uri, repository: readingSessionRepository,
                    now: { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) },
                    headStart: Self.milliseconds(sessionHeadStart), background: background,
                    crashReporter: crashReporter)
            },
            appActivity: appActivity)
        selectedTab.readerOpened(reader, in: tab)
        return reader
    }

    /// `duration` in whole milliseconds.
    private static func milliseconds(_ duration: Duration) -> Int64 {
        duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000
    }

    /// "Open in Mirrolit": imports through the Library's view model, then removes the Inbox copy.
    private(set) lazy var incomingFiles = IncomingFiles(library: libraryViewModel, inbox: inbox)

    /// "Open in Mirrolit" (`onOpenURL`): switches to the Library and imports `url` there. The only change
    /// of tab that can come while an alert is up; the Catalog's "Library is full" then stays up as the
    /// Library's (`LibraryViewModel.waitingAlerts` says why).
    @discardableResult
    func openIn(_ url: URL) -> Task<Void, Never> {
        if catalogViewModel.showLimitReached {
            catalogViewModel.showLimitReached = false
            libraryViewModel.takeOverLimitAlert()
        }
        selectedTab.select(.library)
        return incomingFiles.handle(url)
    }
}
