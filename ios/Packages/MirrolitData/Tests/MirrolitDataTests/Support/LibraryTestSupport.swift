import Foundation
import GRDB
import MirrolitCore
import Testing
@testable import MirrolitData

/// A clock that moves one millisecond forward on every read, so every save, touch and removal
/// gets its own time.
final class TickingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64

    init(start: Int64 = 1_000) { value = start }

    func now() -> Int64 { lock.withLock { value += 1; return value } }
}

/// A library over an in-memory database (or `database`), its files folder `root/files`.
struct LibraryFixture {
    let root: URL
    let filesDir: URL
    let database: AppDatabase
    let library: BookLibraryRepositoryImpl

    /// With `systemClock` the repository runs on its default clock instead of a ticking one. `pauses`
    /// is the library stream's pause after a failed read (never the real sleep in a test).
    init(
        root: URL, database: AppDatabase? = nil, filesDir: URL? = nil,
        crashReporter: any CrashReporter = .none, systemClock: Bool = false,
        pauses: PauseRecorder = PauseRecorder()
    ) throws {
        self.root = root
        self.filesDir = filesDir ?? root.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: self.filesDir, withIntermediateDirectories: true)
        self.database = try database ?? AppDatabase.inMemory()
        let pause: @Sendable (Duration) async throws -> Void = { try await pauses.pause($0) }
        if systemClock {
            library = BookLibraryRepositoryImpl(
                database: self.database, filesDir: self.filesDir, crashReporter: crashReporter, pause: pause)
        } else {
            let clock = TickingClock()
            library = BookLibraryRepositoryImpl(
                database: self.database, filesDir: self.filesDir, crashReporter: crashReporter, now: { clock.now() },
                pause: pause)
        }
    }

    /// Creates `filesDir/relative` (and its folders), returning the file.
    @discardableResult
    func makeFile(_ relative: String) throws -> URL {
        let url = filesDir.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    /// `getAllBooks`' first value: the library now. Bounded: a stream that never delivers is a
    /// recorded issue (and an empty list), not a hung test run.
    func books(sourceLocation: SourceLocation = #_sourceLocation) async -> [LibraryBook] {
        let collector = StreamCollector(library.getAllBooks())
        defer { collector.stop() }
        await collector.waitFor(count: 1, sourceLocation: sourceLocation)
        return collector.values.first ?? []
    }

    /// The first column of every row `sql` returns, as text (NULL as nil).
    func column(_ sql: String) throws -> [String?] {
        try database.writer.read { db in
            try Row.fetchAll(db, sql: sql).map { row -> String? in
                switch (row[0] as DatabaseValue).storage {
                case .null: nil
                case .string(let text): text
                case .int64(let number): String(number)
                case .double(let number): String(number)
                case .blob(let data): data.base64EncodedString()
                }
            }
        }
    }

    func addBookmark(_ uri: String, chapter: Int = 0, paragraph: Int = 0) throws {
        try database.writer.write { db in
            try db.execute(sql: """
                INSERT INTO bookmarks (bookUri, chapterIndex, paragraphIndex, createdAt) VALUES (?, ?, ?, 1)
                """, arguments: [uri, chapter, paragraph])
        }
    }

    func addNote(_ uri: String, body: String) throws {
        try database.writer.write { db in
            try db.execute(sql: """
                INSERT INTO notes (bookUri, chapterIndex, paragraphIndex, body, isHighlight, createdAt, updatedAt)
                VALUES (?, 1, 0, ?, 0, 1, 1)
                """, arguments: [uri, body])
        }
    }

    func addSavedWord(_ uri: String) throws {
        try database.writer.write { db in
            try db.execute(sql: """
                INSERT INTO saved_words (word, sourceLang, targetLang, translation, bookUri, bookTitle,
                    chapterIndex, paragraphIndex, contextSnippet, savedAt)
                VALUES ('w', 'en', 'ru', 't', ?, 'T', 0, 0, '', 1)
                """, arguments: [uri])
        }
    }

    func addReadingSession(_ uri: String) throws {
        try database.writer.write { db in
            try db.execute(sql: """
                INSERT INTO reading_sessions (bookUri, bookTitle, sourceLang, startedAt, endedAt,
                    durationSeconds, paragraphsRead)
                VALUES (?, 'T', 'en', 0, 60000, 60, 3)
                """, arguments: [uri])
        }
    }
}

/// A book with `chapters` one-paragraph chapters.
func libraryBook(
    _ path: String, title: String = "T", chapters: Int = 2, cover: String? = nil
) -> Book {
    Book(
        title: title, author: "A",
        chapters: (0..<chapters).map { Chapter(index: $0, title: "C\($0)", paragraphs: ["p"]) },
        filePath: path, coverPath: cover)
}

/// Records every non-fatal, in order.
final class FakeCrashReporter: CrashReporter, @unchecked Sendable {
    struct Call { let error: any Error; let message: String? }

    private let lock = NSLock()
    private var recorded: [Call] = []

    var calls: [Call] { lock.withLock { recorded } }

    func recordNonFatal(_ error: any Error, message: String?) {
        lock.withLock { recorded.append(Call(error: error, message: message)) }
    }
}

/// Which database a test runs on: in memory (`DatabaseQueue`) or the app's file-backed `DatabasePool`.
enum Storage: String, CustomTestStringConvertible, CaseIterable, Sendable {
    case inMemory, file
    var testDescription: String { rawValue }

    func open(in root: URL) throws -> AppDatabase {
        switch self {
        case .inMemory: try AppDatabase.inMemory()
        case .file: try AppDatabase(path: root.appendingPathComponent("db/mirrolit.sqlite"))
        }
    }
}

/// Collects every value of a stream, in order, until the stream ends or `stop` is called.
final class StreamCollector<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [Element] = []
    private var ended = false
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<Element>) {
        let task = Task { [weak self] in
            for await value in stream { self?.append(value) }
            self?.lock.withLock { self?.ended = true }
        }
        lock.withLock { self.task = task }
    }

    private func append(_ value: Element) { lock.withLock { received.append(value) } }

    var values: [Element] { lock.withLock { received } }

    /// The stream ended (or `stop` was called).
    var finished: Bool { lock.withLock { ended } }

    /// Waits (bounded, about 5 s) until the stream has ended; a timeout is recorded.
    func waitForEnd(sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<5_000 where !finished {
            try? await Task.sleep(for: .milliseconds(1))
        }
        if !finished { Issue.record("the stream never ended", sourceLocation: sourceLocation) }
    }

    func stop() { lock.withLock { task }?.cancel() }

    /// Waits (bounded, about 5 s) until `count` values have arrived; a timeout is recorded.
    func waitFor(count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<5_000 where values.count < count {
            try? await Task.sleep(for: .milliseconds(1))
        }
        if values.count < count {
            Issue.record("only \(values.count) of \(count) values arrived", sourceLocation: sourceLocation)
        }
    }
}

// MARK: Stored-data streams after a failed read

/// `table` set aside (renamed `<table>_aside`, its indexes and the references to it follow) and, with
/// `stub`, replaced by a one-column table no adapter's query can read. The stub's row is a change of
/// `table`, so a live observation re-reads and fails (DROP, CREATE and RENAME alone fire no update hook).
func setTableAside(_ table: String, in database: AppDatabase, stub: Bool = true) async throws {
    try await database.writer.write { db in
        try db.execute(sql: "ALTER TABLE \(table) RENAME TO \(table)_aside")
        if stub {
            try db.execute(sql: "CREATE TABLE \(table) (stub TEXT)")
            try db.execute(sql: "INSERT INTO \(table) (stub) VALUES ('x')")
        }
    }
}

/// Undoes `setTableAside`: the stub dropped, the production table back under its name with its rows.
func restoreTable(_ table: String, in database: AppDatabase) async throws {
    try await database.writer.write { db in
        try db.execute(sql: "DROP TABLE IF EXISTS \(table)")
        try db.execute(sql: "ALTER TABLE \(table)_aside RENAME TO \(table)")
    }
}

/// How many statements in `log` start with `prefix` (an observation's reads): on the in-memory
/// queue a live observation re-reads inside the write that changed its table, so a count unchanged
/// after such a write proves the observation is gone.
func reads(_ log: StatementLog, _ prefix: String) -> Int {
    log.statements.filter { $0.hasPrefix(prefix) }.count
}

/// Polls `condition` (bounded, about 5 s); a timeout is recorded.
func poll(sourceLocation: SourceLocation = #_sourceLocation, until condition: @Sendable () -> Bool) async {
    for _ in 0..<5_000 where !condition() {
        try? await Task.sleep(for: .milliseconds(1))
    }
    if !condition() { Issue.record("the condition never held", sourceLocation: sourceLocation) }
}
