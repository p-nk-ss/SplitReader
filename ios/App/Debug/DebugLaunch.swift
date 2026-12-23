#if DEBUG
import Foundation
import MirrolitCore
import MirrolitData

/// Launch arguments of debug builds, for the UI smoke test and screenshots (compiled out of
/// Release):
/// - `-debugFreshData` empties the app's data -- `Application Support/Mirrolit`, `Caches/Mirrolit`
///   and the suites of `erasedSuites` -- before the library opens, so a run never depends on what an
///   earlier one left. Erasing the keys-check suite makes the launch remove the translator keys from
///   the Keychain, as a fresh install's first launch does. A relaunch without it keeps the data.
/// - `-debugImport <path>[,<path>…]` imports those files at start through the Library's
///   `importBook`, one after another, without opening any of them (the Library stays on screen).
///   The simulator reads the host's paths.
/// - `-debugPacks <folder>` serves Offline HQ's packs from a local folder (`DebugPackFetcher`):
///   the app translates without the network.
/// - `-debugPackDelay <seconds>` makes that local fetcher wait so long before it serves a pack's model
///   file, so a pack's download ("Preparing translation…") lasts long enough to be seen; absent, not a
///   number or negative: no delay.
/// - `-debugTarget <language code>` sets the target language at launch; an unknown code is ignored.
/// - `-debugTranslators` replaces the online engines' transport (`DebugTranslationTransport`) and
///   Apple's translation (`DebugSystemBackend`): nothing reaches the network or the Translation
///   framework. The keys are kept in memory (`DebugKeychainItems`), never in the Keychain.
/// - `-debugCatalog <folder>` answers every catalog request from `<folder>/catalog.json`
///   (`DebugCatalogTransport`): the catalog never reaches the network.
/// - `-debugSpeech` speaks nothing: the real `SystemSpeechSynthesizer` over `DebugSpeechOutput` (a
///   voice "debug.<code>" for every language) and `DebugSilentAudioSession`; RootTabs shows the last
///   utterance in its `debug_speech` probe.
/// - `-debugSpeechNoVoice <code>[,<code>…]` gives those codes no voice under `-debugSpeech`.
/// - `-debugTtsRate <rate>` stores that speech rate at launch, clamped through `SpeechTuning` (the
///   iPad's `testReadAloud`: its synthesized slider drag stops short of the end); not a finite number: ignored.
/// - `-debugSessionHeadStart <seconds>` makes every reading session start that long before it really
///   began (the readers' session clock reads early; the end's is the wall clock), so the smoke test
///   counts minutes without waiting; absent, not a number, not finite or negative: none.
struct DebugLaunch {
    let freshData: Bool
    let translators: Bool
    /// `-debugSpeech`.
    let speech: Bool
    /// `-debugSpeechNoVoice <code,…>`; empty without.
    let speechNoVoice: Set<String>
    let imports: [URL]
    /// `-debugPacks`: an absolute folder, or nil (no flag, no value, a relative path).
    let packs: URL?
    let target: Language?
    /// `-debugPackDelay`: the wait before a pack's model file is served; nil without a valid value.
    let packDelay: Duration?
    /// `-debugSessionHeadStart`: how much earlier every reading session starts; nil without a valid value.
    let sessionHeadStart: Duration?
    /// `-debugTtsRate`, clamped through `SpeechTuning`; nil without a finite number (nan, inf ignored).
    let ttsRate: Float?
    /// `-debugCatalog` was given (with or without a usable folder).
    let catalogAsked: Bool
    /// `-debugCatalog`: an absolute folder, or nil (no flag, no value, a relative path).
    let catalog: URL?

    init(arguments: [String]) {
        freshData = arguments.contains("-debugFreshData")
        translators = arguments.contains("-debugTranslators")
        speech = arguments.contains("-debugSpeech")
        speechNoVoice = Set(
            (Self.value(of: "-debugSpeechNoVoice", in: arguments) ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        if let flag = arguments.firstIndex(of: "-debugImport"), flag + 1 < arguments.count {
            imports = arguments[flag + 1].split(separator: ",").map { URL(fileURLWithPath: String($0)) }
        } else {
            imports = []
        }
        (packs, packsProblem) = Self.packs(arguments)
        catalogAsked = arguments.contains("-debugCatalog")
        (catalog, catalogProblem) = Self.catalog(arguments)
        target = Self.value(of: "-debugTarget", in: arguments).flatMap { Language.fromCodeOrNull($0) }
        packDelay = Self.seconds(of: "-debugPackDelay", in: arguments)
        sessionHeadStart = Self.seconds(of: "-debugSessionHeadStart", in: arguments)
        ttsRate = Self.value(of: "-debugTtsRate", in: arguments).flatMap(Float.init)
            .flatMap { $0.isFinite ? SpeechTuning.rate($0) : nil }
    }

    /// Why `-debugPacks` will not do what was asked, logged at launch: no folder given or a relative
    /// one (the network is used), or a folder that does not exist (kept: every download fails as
    /// without network). Nil when all is well or the flag is absent.
    let packsProblem: String?

    private static func packs(_ arguments: [String]) -> (URL?, String?) {
        guard arguments.contains("-debugPacks") else { return (nil, nil) }
        guard let path = value(of: "-debugPacks", in: arguments) else {
            return (nil, "-debugPacks needs a folder; packs come from the network")
        }
        guard path.hasPrefix("/") else {
            return (nil, "-debugPacks needs an absolute folder, not \"\(path)\"; packs come from the network")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return (folder, "-debugPacks folder \(path) does not exist; every pack download fails")
        }
        return (folder, nil)
    }

    /// Why `-debugCatalog` will not do what was asked, logged at launch: no folder given or a relative
    /// one, or a folder without `catalog.json` (every catalog request fails as offline -- never the
    /// network). Nil when all is well or the flag is absent.
    let catalogProblem: String?

    private static func catalog(_ arguments: [String]) -> (URL?, String?) {
        guard arguments.contains("-debugCatalog") else { return (nil, nil) }
        guard let path = value(of: "-debugCatalog", in: arguments) else {
            return (nil, "-debugCatalog needs a folder; every catalog request fails as offline")
        }
        guard path.hasPrefix("/") else {
            return (nil, "-debugCatalog needs an absolute folder, not \"\(path)\"; every catalog request fails as offline")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let manifest = folder.appendingPathComponent(DebugCatalogTransport.manifestName)
        guard FileManager.default.fileExists(atPath: manifest.path) else {
            return (folder, "-debugCatalog folder \(path) has no \(DebugCatalogTransport.manifestName); every catalog request fails as offline until it is written")
        }
        return (folder, nil)
    }

    /// The argument after `flag` as a duration in seconds (to the millisecond): nil when absent, not a
    /// number, not finite or negative.
    private static func seconds(of flag: String, in arguments: [String]) -> Duration? {
        value(of: flag, in: arguments).flatMap(Double.init).flatMap { seconds in
            seconds.isFinite && seconds >= 0 ? .milliseconds(Int((seconds * 1000).rounded())) : nil
        }
    }

    /// The non-empty argument after `flag`.
    private static func value(of flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count,
              !arguments[index + 1].isEmpty else { return nil }
        return arguments[index + 1]
    }

    /// This process's arguments.
    static var current: DebugLaunch { DebugLaunch(arguments: ProcessInfo.processInfo.arguments) }

    /// The suites `-debugFreshData` empties: every suite the container opens.
    static let erasedSuites = [
        ReadingProgressManager.suiteName, EntitlementRepositoryImpl.suiteName,
        TranslationComposition.usageSuiteName, TranslationComposition.endpointsSuiteName,
        TranslationComposition.keysCheckSuiteName, CatalogDownloadsStore.suiteName,
    ]

    /// `-debugFreshData`: deletes the app's own folders and suites (before the container opens them).
    func eraseDataIfAsked() throws {
        guard freshData else { return }
        let paths = try AppPaths.container()
        try FileManager.default.removeItem(at: paths.filesDir)
        try FileManager.default.removeItem(at: paths.cacheDir)
        for suite in Self.erasedSuites {
            UserDefaultsStore.erase(suiteName: suite)
        }
    }

    /// `-debugTranslators`: the debug transport and System backend, the keys in memory (never the
    /// Keychain); nil for production.
    func translatorBackends() -> TranslatorBackends? {
        guard translators else { return nil }
        return TranslatorBackends(
            transport: DebugTranslationTransport(), keyItems: DebugKeychainItems(), systemBackend: DebugSystemBackend())
    }

    /// `-debugPacks`: the local fetcher, or nil for the network.
    func packFetcher() -> (any PackFetcher)? {
        packs.map { DebugPackFetcher(folder: $0, delay: packDelay ?? .zero) }
    }

    /// `-debugCatalog`: the manifest's transport (offline for every request without a usable folder),
    /// or nil for the network.
    func catalogTransport() -> (any CatalogTransport)? {
        guard catalogAsked else { return nil }
        return catalog.map { DebugCatalogTransport(folder: $0) } ?? DebugCatalogTransport.offline
    }

    /// -debugSpeech: SystemSpeechSynthesizer(preferences:, output: DebugSpeechOutput(noVoice:),
    /// session: DebugSilentAudioSession()) and that output for the probe; nil without the flag.
    @MainActor
    func speechSynthesizer(preferences: any ReadingPreferences) -> (any SpeechSynthesizer, DebugSpeechOutput)? {
        guard speech else { return nil }
        let output = DebugSpeechOutput(noVoice: speechNoVoice)
        let synthesizer = SystemSpeechSynthesizer(
            preferences: preferences, output: output, session: DebugSilentAudioSession())
        return (synthesizer, output)
    }

    /// `-debugTarget`: stores the target language (before any screen reads it).
    func applyTarget(to preferences: any ReadingPreferences) {
        if let target { preferences.setTargetLanguage(target) }
    }

    /// `-debugTtsRate`: stores the rate (before Settings' view model, which is lazy, reads it).
    func applyTtsRate(to preferences: any ReadingPreferences) {
        if let ttsRate { preferences.saveTtsRate(SpeechTuning.rate(ttsRate)) }
    }

    /// `-debugImport`: queues the imports; none of them opens its book.
    @MainActor
    func startImports(into library: LibraryViewModel) {
        for file in imports {
            library.importBook(file, displayName: file.lastPathComponent, opensBook: false)
        }
    }
}
#endif
