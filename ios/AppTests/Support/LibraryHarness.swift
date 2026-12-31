import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
@testable import Mirrolit

/// A `LibraryViewModel` over the fakes, in a per-test temp folder (removed by `close`). The real
/// use cases (`ImportBookUseCase`, `DeleteBookUseCase`, …) run over the fake ports.
@MainActor
final class LibraryHarness {
    let root: URL
    let library: FakeBookLibraryRepository
    let files: FakeBookFiles
    let preferences = FakeReadingPreferences()
    let entitlement = FakeEntitlement()
    let crashReporter = FakeCrashReporter()
    /// Which tab is selected: the Library, unless the test selects another.
    let tabs = SelectedTab()
    /// The app's notice, on a clock that stands still, and what it said to VoiceOver.
    let notice: TransientNotice
    let noticeClock = TestClock()
    let announced = Announced()
    let viewModel: LibraryViewModel

    init(
        library: FakeBookLibraryRepository = FakeBookLibraryRepository(),
        parser: FakeBookParser = FakeBookParser(),
        parsers: [any BookParser]? = nil,
        startupSweep: Task<Void, Never> = Task {},
        libraryWait: Duration = .seconds(3)
    ) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.library = library
        notice = TransientNotice(clock: noticeClock, announce: { [announced] in announced.texts.append($0) })
        files = FakeBookFiles(root: root)
        let environment = ParserEnvironment(
            filesDir: root.appendingPathComponent("files", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true))
        let parse = ParseBookUseCase(parsers: parsers ?? [parser], environment: environment, crashReporter: .none)
        let lock = LibraryLock() // one for the import, add and delete, as in the app's container
        let addBook = AddBookToLibraryUseCase(library: library, entitlement: entitlement, lock: lock)
        viewModel = LibraryViewModel(
            library: library,
            preferences: preferences,
            importBook: ImportBookUseCase(
                files: files, keys: FakeBookContentKeys(), library: library, addBook: addBook, parse: parse,
                maxUnwrappedBytes: environment.textBudget),
            deleteBook: DeleteBookUseCase(library: library, preferences: preferences, files: files, lock: lock),
            startupSweep: startupSweep,
            crashReporter: crashReporter,
            tabs: tabs, notice: notice,
            libraryWait: libraryWait)
    }

    /// A book file to import, `name` in the temp folder, with `content` (its content key is
    /// `contentKey(content)`).
    func incoming(_ name: String = "import.epub", content: Data = Data("a book".utf8)) throws -> URL {
        let url = root.appendingPathComponent("picked", isDirectory: true).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url)
        return url
    }

    /// The book files the imports left: owned copies (`books/`) and temps (`tmp/`), by name.
    var bookFiles: [String] {
        ["books", "tmp"].flatMap { dir in
            (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(dir).path)) ?? []
        }.sorted()
    }

    func close() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// A content key of 64 lower-case hex characters for book `n`.
func key(_ n: Int) -> String {
    contentKey(Data("book \(n)".utf8))
}
