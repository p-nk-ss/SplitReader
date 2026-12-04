#if DEBUG
import Foundation
import MirrolitCore
import MirrolitData

/// Launch arguments of debug builds, for the UI smoke test and screenshots (compiled out of
/// Release):
/// - `-debugFreshData` empties the app's data -- `Application Support/Mirrolit`, `Caches/Mirrolit`
///   and the reading-data and entitlement suites -- before the library opens, so a run never
///   depends on what an earlier one left. A relaunch without it keeps the data.
/// - `-debugImport <path>[,<path>…]` imports those files at start through the Library's
///   `importBook`, one after another, without opening any of them (the Library stays on screen).
///   The simulator reads the host's paths.
/// - `-debugPacks <folder>` serves Offline HQ's packs from a local folder (`DebugPackFetcher`):
///   the app translates without the network.
/// - `-debugTarget <language code>` sets the target language at launch; an unknown code is ignored.
struct DebugLaunch {
    let freshData: Bool
    let imports: [URL]
    /// `-debugPacks`: an absolute folder, or nil (no flag, no value, a relative path).
    let packs: URL?
    let target: Language?

    init(arguments: [String]) {
        freshData = arguments.contains("-debugFreshData")
        if let flag = arguments.firstIndex(of: "-debugImport"), flag + 1 < arguments.count {
            imports = arguments[flag + 1].split(separator: ",").map { URL(fileURLWithPath: String($0)) }
        } else {
            imports = []
        }
        (packs, packsProblem) = Self.packs(arguments)
        target = Self.value(of: "-debugTarget", in: arguments).flatMap { Language.fromCodeOrNull($0) }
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

    /// The non-empty argument after `flag`.
    private static func value(of flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count,
              !arguments[index + 1].isEmpty else { return nil }
        return arguments[index + 1]
    }

    /// This process's arguments.
    static var current: DebugLaunch { DebugLaunch(arguments: ProcessInfo.processInfo.arguments) }

    /// `-debugFreshData`: deletes the app's own folders and suites (before the container opens them).
    func eraseDataIfAsked() throws {
        guard freshData else { return }
        let paths = try AppPaths.container()
        try FileManager.default.removeItem(at: paths.filesDir)
        try FileManager.default.removeItem(at: paths.cacheDir)
        for suite in [
            ReadingProgressManager.suiteName, EntitlementRepositoryImpl.suiteName,
            TranslationComposition.usageSuiteName, TranslationComposition.endpointsSuiteName,
        ] {
            UserDefaultsStore.erase(suiteName: suite)
        }
    }

    /// `-debugPacks`: the local fetcher, or nil for the network.
    func packFetcher() -> (any PackFetcher)? {
        packs.map { DebugPackFetcher(folder: $0) }
    }

    /// `-debugTarget`: stores the target language (before any screen reads it).
    func applyTarget(to preferences: any ReadingPreferences) {
        if let target { preferences.setTargetLanguage(target) }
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
