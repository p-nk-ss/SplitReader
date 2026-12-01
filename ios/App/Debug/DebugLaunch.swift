#if DEBUG
import Foundation
import MirrolitData

/// Launch arguments of debug builds, for the UI smoke test and screenshots (compiled out of
/// Release):
/// - `-debugFreshData` empties the app's data -- `Application Support/Mirrolit`, `Caches/Mirrolit`
///   and the reading-data and entitlement suites -- before the library opens, so a run never
///   depends on what an earlier one left. A relaunch without it keeps the data.
/// - `-debugImport <path>[,<path>…]` imports those files at start through the Library's
///   `importBook`, one after another, without opening any of them (the Library stays on screen).
///   The simulator reads the host's paths.
struct DebugLaunch {
    let freshData: Bool
    let imports: [URL]

    init(arguments: [String]) {
        freshData = arguments.contains("-debugFreshData")
        if let flag = arguments.firstIndex(of: "-debugImport"), flag + 1 < arguments.count {
            imports = arguments[flag + 1].split(separator: ",").map { URL(fileURLWithPath: String($0)) }
        } else {
            imports = []
        }
    }

    /// This process's arguments.
    static var current: DebugLaunch { DebugLaunch(arguments: ProcessInfo.processInfo.arguments) }

    /// `-debugFreshData`: deletes the app's own folders and suites (before the container opens them).
    func eraseDataIfAsked() throws {
        guard freshData else { return }
        let paths = try AppPaths.container()
        try FileManager.default.removeItem(at: paths.filesDir)
        try FileManager.default.removeItem(at: paths.cacheDir)
        for suite in [ReadingProgressManager.suiteName, EntitlementRepositoryImpl.suiteName] {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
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
