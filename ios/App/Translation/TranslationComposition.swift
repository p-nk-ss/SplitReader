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
/// - All six engines are registered once, in one dictionary the repository and the settings share.
///   The four online engines send through the one `transport`; the three key engines and the settings
///   read the one `KeychainKeyStore` (each instance keeps its own session copies of refused keys, so a
///   second one would not see them).
/// - `settings` is built off the main actor, after the first launch of an install has removed the
///   keys an earlier install left (`keysCheckedFlag`) and after the System provider's `refresh`
///   (`TranslatorSettingsImpl` reads every engine's `isConfigured` in `init`).
/// - Every pack download, whoever asks for it, runs inside background work: the repository's
///   Offline HQ is `BackgroundPreparedProvider` over `offlineHQ.provider`.
/// - A memory warning unloads every model; the observation ends with this object.
@MainActor
final class TranslationComposition {
    /// The `UserDefaults` suites of the usage counters and Azure's region (Android's
    /// `translation_usage` and `translator_endpoints`).
    nonisolated static let usageSuiteName = "translation_usage"
    nonisolated static let endpointsSuiteName = "translator_endpoints"
    /// The suite holding `keysCheckedFlag` (a `Bool`, never a key). `-debugFreshData` erases it, so
    /// such a launch removes the translator keys as a fresh install does.
    nonisolated static let keysCheckSuiteName = "translator_keys_check"
    /// Set once the keys an earlier install left in the Keychain were removed ("Differs" 4: Keychain
    /// items outlive an uninstall, `UserDefaults` does not).
    nonisolated static let keysCheckedFlag = "keys_checked_v1"

    let offlineHQ: OfflineHQ
    let repository: any TranslationRepository
    let detector: any LanguageDetector
    let cache: any TranslationCache
    /// System (Apple), registered in the repository: the reader asks it again after iOS's download
    /// sheet closes (`refresh`, then readiness).
    let systemProvider: SystemTranslationProvider
    private let systemBackend: any SystemTranslationBackend
    private let settingsBuild: Task<TranslatorSettingsImpl, Never>
    private let notifications: NotificationCenter
    nonisolated(unsafe) private let memoryWarnings: any NSObjectProtocol

    /// - Parameters:
    ///   - stores: the key-value store of a suite name (`usageSuiteName`, `endpointsSuiteName`,
    ///     `keysCheckSuiteName`).
    ///   - fetcher: the network (`URLSessionPackFetcher`), or the Debug `-debugPacks` folder.
    ///   - background: where pack downloads run (`ApplicationBackgroundWork` in the app).
    ///   - transport: the online engines' one door to the network (`URLSessionTransport`; Debug
    ///     `-debugTranslators`: `DebugTranslationTransport`).
    ///   - keyItems: the Keychain under the key store (`SecItemKeychain`; tests pass a fake, so no
    ///     test touches the real Keychain).
    ///   - systemBackend: Apple's translation (`AppleTranslationBackend`; Debug: `DebugSystemBackend`).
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
        transport: any HTTPTransport,
        keyItems: any KeychainItems,
        systemBackend: any SystemTranslationBackend,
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
        // The one key store of the process: the engines and the settings share it.
        let keys = KeychainKeyStore(items: keyItems)
        let keysCheck = stores(Self.keysCheckSuiteName)
        let system = SystemTranslationProvider(backend: systemBackend)
        let providers: [TranslationProvider: any TranslationProviderApi] = [
            .bergamot: BackgroundPreparedProvider(inner: offlineHQ.provider, background: background),
            .system: system,
            .quickTranslate: QuickTranslateProvider(transport: transport),
            .googleCloud: GoogleCloudTranslationProvider(transport: transport, keys: keys),
            .deepl: DeepLTranslationProvider(transport: transport, keys: keys),
            .azure: AzureTranslationProvider(transport: transport, keys: keys, endpoints: endpoints),
        ]
        let cache = TranslationCacheStore(database: database, crashReporter: crashReporter)
        self.offlineHQ = offlineHQ
        self.cache = cache
        self.detector = detector
        self.notifications = notifications
        systemProvider = system
        self.systemBackend = systemBackend
        repository = TranslationRepositoryImpl(
            providers: providers, cache: cache, usage: usage, abbreviations: offlineHQ.prefixes)
        settingsBuild = Task.detached(priority: .userInitiated) {
            TranslationComposition.removeKeysOfEarlierInstall(keys: keys, flags: keysCheck)
            await system.refresh()
            return TranslatorSettingsImpl(
                keys: keys, endpoints: endpoints, usage: usage, prefs: preferences, providers: providers)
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

    /// Gets `provider` ready for `source` → `target`: the repository's own `prepare`, the path every
    /// download takes. For Offline HQ it downloads the packs (both legs of a pivot) inside background
    /// work unless they are installed, progress 0…1; ending the iteration cancels the download; one
    /// the system cut ends with `BackgroundWorkCutError`, keeps its `.part`, and resumes when asked
    /// again.
    /// For a provider without packs (System, the online engines) it finishes at once: System's
    /// languages are downloaded only by iOS's own sheet.
    func download(_ source: Language, _ target: Language, provider: TranslationProvider) -> AsyncThrowingStream<Float, any Error> {
        repository.prepare(source, target, provider)
    }

    /// Deletes Offline HQ's pack for `pair` (Settings): the app's one way to delete a pack
    /// (`OfflineHQ.delete`: the engine unloads it first).
    func deletePack(_ pair: ModelPair) async {
        await offlineHQ.delete(pair)
    }

    /// Offline HQ's installed packs now, then after every change.
    var installedPacks: AsyncStream<[InstalledPack]> {
        offlineHQ.store.installed()
    }

    /// What the system says about `source` → `target` now, asked live: `systemProvider.supports`
    /// answers from the languages listed, while a listed pair may still be `.unsupported` (always so
    /// in the simulator) or `.supported` but not installed (iOS's sheet downloads it).
    func systemStatus(_ source: Language, _ target: Language) async -> SystemPairStatus {
        await systemBackend.status(source, target)
    }

    /// The first launch of an install removes every key an earlier install left, then sets the flag;
    /// later launches do nothing. A wipe the Keychain refused leaves the flag unset, so the next
    /// launch tries again. Runs before the settings first read a key.
    nonisolated static func removeKeysOfEarlierInstall(keys: KeychainKeyStore, flags: any KeyValueStore) {
        guard flags.object(forKey: keysCheckedFlag) as? Bool != true else { return }
        // Accepted cost: a key saved in a session whose wipe failed is removed by the next launch's
        // successful wipe (the earlier install's keys must not survive for good).
        guard keys.removeAll() else { return }
        flags.set(true, forKey: keysCheckedFlag)
    }
}

/// Where the translators reach outside the app: the online engines' transport, the Keychain under
/// the key store, Apple's translation. One of each per process (the composition shares them).
struct TranslatorBackends: Sendable {
    let transport: any HTTPTransport
    let keyItems: any KeychainItems
    let systemBackend: any SystemTranslationBackend

    /// The network (one `URLSession`), the real Keychain and Apple's Translation framework.
    static func production() -> TranslatorBackends {
        TranslatorBackends(
            transport: URLSessionTransport(), keyItems: SecItemKeychain(), systemBackend: AppleTranslationBackend())
    }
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
