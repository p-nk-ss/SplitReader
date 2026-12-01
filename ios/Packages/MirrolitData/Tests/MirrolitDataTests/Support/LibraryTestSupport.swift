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

    /// With `systemClock` the repository runs on its default clock instead of a ticking one.
    init(
        root: URL, database: AppDatabase? = nil, filesDir: URL? = nil,
        crashReporter: any CrashReporter = .none, systemClock: Bool = false
    ) throws {
        self.root = root
        self.filesDir = filesDir ?? root.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: self.filesDir, withIntermediateDirectories: true)
        self.database = try database ?? AppDatabase.inMemory()
        if systemClock {
            library = BookLibraryRepositoryImpl(database: self.database, filesDir: self.filesDir, crashReporter: crashReporter)
        } else {
            let clock = TickingClock()
            library = BookLibraryRepositoryImpl(
                database: self.database, filesDir: self.filesDir, crashReporter: crashReporter, now: { clock.now() })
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
