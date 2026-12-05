import Foundation
import MirrolitCore
import MirrolitData
import UIKit

/// Offline HQ and the translation pieces around it, wired once for the app (`AppContainer` holds the
/// one instance; a second one over the same packs folder would be a second writer per pair, so the
/// app builds exactly one: `OfflineHQ.make` is called here and nowhere else in the app).
///
/// - Shared by every reader: the pack store, the engine, the prefix lists, the repository (cache and
///   usage counters), the detector and the settings. Each reader gets its own `ParagraphLanguage`
///   (`makeEngine`).
/// - `settings` is built off the main actor (`TranslatorSettingsImpl` reads its stores in `init`;
///   Keychain reads come in 2C) and handed out once it exists.
/// - Every pack download, whoever asks for it, runs inside background work: the repository's
///   Offline HQ is `BackgroundPreparedProvider` over `offlineHQ.provider`.
/// - A memory warning unloads every model; the observation ends with this object.
@MainActor
final class TranslationComposition {
    /// The `UserDefaults` suites of the usage counters and Azure's region (Android's
    /// `translation_usage` and `translator_endpoints`).
    nonisolated static let usageSuiteName = "translation_usage"
    nonisolated static let endpointsSuiteName = "translator_endpoints"

    let offlineHQ: OfflineHQ
    let repository: any TranslationRepository
    let detector: any LanguageDetector
    let cache: any TranslationCache
    private let settingsBuild: Task<TranslatorSettingsImpl, Never>
    private let notifications: NotificationCenter
    nonisolated(unsafe) private let memoryWarnings: any NSObjectProtocol

    /// - Parameters:
    ///   - stores: the key-value store of a suite name (`usageSuiteName`, `endpointsSuiteName`).
    ///   - fetcher: the network (`URLSessionPackFetcher`), or the Debug `-debugPacks` folder.
    ///   - background: where pack downloads run (`ApplicationBackgroundWork` in the app).
    ///   - bridge, detector, notifications: tests pass their own; the app passes none.
    init(
        paths: AppPaths,
        database: AppDatabase,
        preferences: any ReadingPreferences,
        stores: (_ suiteName: String) -> any KeyValueStore,
        crashReporter: any CrashReporter,
        manifest: BergamotManifest,
        prefixDirectory: URL,
        fetcher: any PackFetcher,
        background: any BackgroundWork,
        bridge: (any NativeBridge)? = BergamotEngine.linkedBridge,
        detector: any LanguageDetector = NLLanguageDetector(),
        notifications: NotificationCenter = .default
    ) {
        let offlineHQ = OfflineHQ.make(
            rootDir: paths.bergamotDir, manifest: manifest, fetcher: fetcher, prefixDirectory: prefixDirectory,
            bridge: bridge, crashReporter: crashReporter)
        // One tracker per store: the repository counts, the settings read the counts.
        let usage = TranslationUsageTracker(store: stores(Self.usageSuiteName))
        let endpoints = TranslatorEndpoints(store: stores(Self.endpointsSuiteName))
        let providers: [TranslationProvider: any TranslationProviderApi] = [
            .bergamot: BackgroundPreparedProvider(inner: offlineHQ.provider, background: background),
        ]
        let cache = TranslationCacheStore(database: database, crashReporter: crashReporter)
        self.offlineHQ = offlineHQ
        self.cache = cache
        self.detector = detector
        self.notifications = notifications
        repository = TranslationRepositoryImpl(
            providers: providers, cache: cache, usage: usage, abbreviations: offlineHQ.prefixes)
        settingsBuild = Task.detached(priority: .userInitiated) {
            TranslatorSettingsImpl(
                keys: NoKeys(), endpoints: endpoints, usage: usage, prefs: preferences, providers: providers)
        }
        let engine = offlineHQ.engine
        memoryWarnings = notifications.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { _ in
            Task { await engine.unloadAll() }
        }
    }

    deinit {
        notifications.removeObserver(memoryWarnings)
    }

    /// The translator choice, keys and usage: the one `TranslatorSettingsImpl`, once built.
    var settings: any TranslatorSettings {
        get async { await settingsBuild.value }
    }

    /// A reader's translation engine over the shared repository, with a `ParagraphLanguage` of its
    /// own (its memory of the detector's answers belongs to one reader). `useCase` is the one the
    /// engine runs (the reader asks it `isReady`).
    func makeEngine() -> (engine: ReaderTranslationEngine, useCase: TranslateTextUseCase) {
        let useCase = TranslateTextUseCase(repository: repository, paragraphLanguage: ParagraphLanguage(detector: detector))
        return (ReaderTranslationEngine(translateText: useCase), useCase)
    }

    /// Downloads Offline HQ's packs for `source` → `target` (both legs of a pivot): the repository's
    /// own `prepare`, the path every download takes, inside background work unless the packs are
    /// installed. Progress 0…1. Ending the iteration cancels the download; one the system cut ends
    /// with `CancellationError`, keeps its `.part`, and resumes when asked again.
    func download(_ source: Language, _ target: Language) -> AsyncThrowingStream<Float, any Error> {
        repository.prepare(source, target, .bergamot)
    }
}

/// The key store until 2C brings the Keychain: holds nothing (Offline HQ needs no key).
struct NoKeys: TranslatorKeyStore {
    func getKey(_ p: TranslationProvider) -> String? { nil }
    func setKey(_ p: TranslationProvider, _ value: String?) {}
}

/// What Offline HQ reads from the app bundle: Android's `assets/bergamot/manifest.json` and the
/// `ssplit` folder of prefix lists, both bundled by reference (`project.yml`).
struct TranslationAssets: Sendable {
    /// The languages whose prefix list (`nonbreaking_prefix.<code>`) Android ships: all must be there.
    static let prefixLanguages: [Language] = [
        .czech, .german, .english, .spanish, .french, .italian, .dutch, .polish, .portuguese, .russian,
        .swedish, .chinese,
    ]

    static let manifestMissing = "Offline HQ's language list is missing from the app."
    static let manifestUnreadable = "Offline HQ's language list can't be read."
    static let listsMissing = "Offline HQ's sentence lists are missing from the app."

    let manifest: BergamotManifest
    let prefixDirectory: URL

    /// The bundle's copies; a missing or unreadable one is a `TranslationLaunchError`.
    static func bundled(_ bundle: Bundle = .main) throws -> TranslationAssets {
        try load(
            manifestFile: bundle.url(forResource: "manifest", withExtension: "json"),
            prefixDirectory: bundle.url(forResource: "ssplit", withExtension: nil))
    }

    /// Reads and parses the manifest and checks that the list of every `prefixLanguages` language
    /// is a readable, non-empty file in the prefix folder; anything else is a
    /// `TranslationLaunchError` (never a trap). The user reads a plain sentence; the cause is kept
    /// in `detail`.
    static func load(manifestFile: URL?, prefixDirectory: URL?) throws -> TranslationAssets {
        guard let manifestFile else { throw TranslationLaunchError(manifestMissing) }
        let manifest: BergamotManifest
        do {
            manifest = try BergamotManifest.parse(Data(contentsOf: manifestFile))
        } catch {
            throw TranslationLaunchError(manifestUnreadable, detail: String(describing: error))
        }
        guard let prefixDirectory else { throw TranslationLaunchError(listsMissing, detail: "no ssplit folder") }
        let prefixes = SplitPrefixes(directory: prefixDirectory)
        let missing = prefixLanguages.filter { language in
            guard let file = prefixes.fileFor(language) else { return true }
            return !FileManager.default.isReadableFile(atPath: file.path)
        }
        guard missing.isEmpty else {
            throw TranslationLaunchError(listsMissing, detail: "missing: " + missing.map(\.code).joined(separator: ", "))
        }
        return TranslationAssets(manifest: manifest, prefixDirectory: prefixDirectory)
    }
}

/// The app cannot start translation: shown as the launch failure (`MirrolitApp`). `message` is
/// what the user reads; `detail` (the underlying error, the missing files) is for logs only.
struct TranslationLaunchError: LocalizedError, Equatable, CustomDebugStringConvertible {
    let message: String
    let detail: String?

    init(_ message: String, detail: String? = nil) {
        self.message = message
        self.detail = detail
    }

    var errorDescription: String? { message }
    var debugDescription: String { detail.map { message + " (" + $0 + ")" } ?? message }
}
