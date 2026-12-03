import Foundation
import GRDB

/// The app's SQLite database: Room v6's tables (see `Schema`), foreign keys enforced.
public final class AppDatabase: Sendable {
    let writer: any DatabaseWriter

    /// Opens (or creates) the database file at `path`, creating its folder, and migrates it.
    public init(path: URL) throws {
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        writer = try DatabasePool(path: path.path, configuration: Self.configuration())
        try Schema.migrator().migrate(writer)
    }

    /// A fresh, empty, migrated database in memory (tests, previews).
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(writer: DatabaseQueue(configuration: configuration()))
    }

    private init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Schema.migrator().migrate(writer)
    }

    private static func configuration() -> Configuration {
        var config = Configuration()
        config.foreignKeysEnabled = true
        return config
    }
}
