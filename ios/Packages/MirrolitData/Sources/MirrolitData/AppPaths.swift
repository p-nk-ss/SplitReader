import Foundation

/// The app's own folders: `filesDir` (Android's `filesDir`: the database, book files, covers,
/// pictures; kept) and `cacheDir` (may be emptied by the system). The only code that asks the
/// system where they are is `container()`; everything else takes them as parameters.
public struct AppPaths: Sendable {
    public let filesDir: URL
    public let cacheDir: URL

    public init(filesDir: URL, cacheDir: URL) {
        self.filesDir = filesDir
        self.cacheDir = cacheDir
    }

    /// The app database: `filesDir/database/mirrolit.sqlite`.
    public var databaseFile: URL {
        filesDir.appendingPathComponent("database", isDirectory: true).appendingPathComponent("mirrolit.sqlite")
    }

    /// Offline HQ packs: `filesDir/bergamot/<src>-<tgt>/`. Not created here: `BergamotModelStore`
    /// creates it at the first download and excludes it from backup (packs are downloaded again).
    public var bergamotDir: URL {
        filesDir.appendingPathComponent("bergamot", isDirectory: true)
    }

    /// The system's `Documents/Inbox` of the app's container, where "Open in" files arrive (not
    /// created: the system makes it).
    public static func inbox() throws -> URL {
        try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("Inbox", isDirectory: true)
    }

    /// `Application Support/Mirrolit` and `Caches/Mirrolit` of the app's container, created.
    public static func container() throws -> AppPaths {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let caches = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let paths = AppPaths(
            filesDir: support.appendingPathComponent("Mirrolit", isDirectory: true),
            cacheDir: caches.appendingPathComponent("Mirrolit", isDirectory: true))
        try fm.createDirectory(at: paths.filesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.cacheDir, withIntermediateDirectories: true)
        return paths
    }
}
