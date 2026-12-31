import Foundation
import MirrolitCore
import Observation
import UniformTypeIdentifiers

/// The Library screen's state and actions. A port of `HomeViewModel.kt` without the header's
/// stats (streak, minutes, words: later phases); its import is `ImportBookUseCase` (iOS owns a copy
/// of every book, see there).
///
/// The library list comes from `getAllBooks`, which never ends by itself (a failed read is observed
/// again in Data); until its first list the screen is still loading.
@MainActor
@Observable
final class LibraryViewModel {
    /// The library, most recently opened first.
    private(set) var books: [BookItem] = []
    /// The first list has arrived: until then the screen is still loading (neither the empty state
    /// nor the grid), however long that takes.
    private(set) var hasLoaded = false
    /// The last error, shown under `errorTitle` while `showsError`; `dismissError` clears it.
    private(set) var errorMessage: String?
    /// What failed: "Can't open this book" (an import, the file picker) or "Can't delete this book".
    private(set) var errorTitle = LibraryViewModel.openFailedTitle

    /// The alerts the Library asks for (`RootTabs` shows them and dismisses them).
    private enum Alert { case limit, error }
    /// The alerts asked for and not dismissed yet, the oldest first. Only the reader takes one away that
    /// is on screen (its button runs once the alert has closed): SwiftUI never presents an alert that
    /// replaces another in one update, and its flag stays true. So an import does not clear the last
    /// error: "Open in" may come while it is up, and the import's own alert, or one waiting, would be lost.
    private var waitingAlerts: [Alert] = []
    /// The one alert to show now: the oldest, and only while the Library is the selected tab. An alert
    /// asked for under another tab is drawn over that tab and lost, or not presented and stuck, so it
    /// waits for the return; with two waiting, the second shows once the first is dismissed.
    private var currentAlert: Alert? { tabs.isSelected(.library) ? waitingAlerts.first : nil }
    /// The free tier is full: the "Library is full" alert shows. False dismisses it.
    var showLimitReached: Bool {
        get { currentAlert == .limit }
        set { setAlert(.limit, newValue) }
    }
    /// The alert with `errorTitle` and `errorMessage` shows.
    var showsError: Bool { currentAlert == .error }

    /// "Library is full" is on screen for the Catalog and the Library is about to be selected ("Open
    /// in"): it stays up as the Library's, before any alert waiting here.
    func takeOverLimitAlert() {
        waitingAlerts.removeAll { $0 == .limit }
        waitingAlerts.insert(.limit, at: 0)
    }

    private func setAlert(_ alert: Alert, _ asked: Bool) {
        if !asked {
            waitingAlerts.removeAll { $0 == alert }
        } else if !waitingAlerts.contains(alert) {
            waitingAlerts.append(alert)
        }
    }

    /// The book the reader opens (navigation); the screen clears it on the way back, and leaving the
    /// tab clears it (`SelectedTab`).
    var openedBook: String?
    var query = ""
    var shelf: ShelfFilter = .all

    /// Imports running or waiting (they run one at a time): the screen shows its loading state
    /// until each one's book is in the list.
    private var runningImports = 0
    /// Counts the imports asked for: only the latest one opens its book.
    private var importRequests = 0
    /// The library list last received: `refreshReadingData` maps it again.
    @ObservationIgnored private var lastList: [LibraryBook] = []
    /// The import asked for last: the next one starts after it, so imports run in the order asked.
    @ObservationIgnored private var lastImport: Task<Void, Never>?
    /// The imports running or waiting, by request number: `cancelImports` cancels them.
    @ObservationIgnored private var importTasks: [Int: Task<Void, Never>] = [:]
    /// The cancelled imports that have not ended yet, by request number (observed: `isCancelling`).
    private var cancelledImports: Set<Int> = []

    @ObservationIgnored private let library: any BookLibraryRepository
    @ObservationIgnored private let preferences: any ReadingPreferences
    @ObservationIgnored private let importer: ImportBookUseCase
    @ObservationIgnored private let deleter: DeleteBookUseCase
    /// The app start's orphan sweep, which every import awaits (read by the container's test).
    @ObservationIgnored let startupSweep: Task<Void, Never>
    @ObservationIgnored private let crashReporter: any CrashReporter
    @ObservationIgnored private let libraryWait: Duration
    @ObservationIgnored private let tabs: SelectedTab
    @ObservationIgnored private let notice: TransientNotice

    static let openFailedTitle = "Can't open this book"
    static let deleteFailedTitle = "Can't delete this book"

    /// `startupSweep`: the app start's orphan sweep; every import waits for it. `crashReporter`
    /// gets the failures of a delete or a touch. `libraryWait`: how long an imported book may take
    /// to show in the list before loading ends anyway. `tabs`: which tab is selected. `notice`: the
    /// app's own, over every tab.
    init(
        library: any BookLibraryRepository,
        preferences: any ReadingPreferences,
        importBook: ImportBookUseCase,
        deleteBook: DeleteBookUseCase,
        startupSweep: Task<Void, Never>,
        crashReporter: any CrashReporter,
        tabs: SelectedTab,
        notice: TransientNotice,
        libraryWait: Duration = .seconds(3)
    ) {
        self.library = library
        self.preferences = preferences
        importer = importBook
        deleter = deleteBook
        self.startupSweep = startupSweep
        self.crashReporter = crashReporter
        self.libraryWait = libraryWait
        self.tabs = tabs
        self.notice = notice
        tabs.onLeave(.library) { [weak self] in self?.openedBook = nil }
        Task { [weak self, library] in
            for await list in library.getAllBooks() {
                guard let self else { return }
                self.show(list)
            }
        }
    }

    var isLoading: Bool { runningImports > 0 }

    /// The books of the chosen shelf that match the search (title or author, ignoring case).
    var visibleBooks: [BookItem] {
        let byShelf = books.filter(shelf.includes)
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return byShelf }
        return byShelf.filter {
            $0.title.range(of: query, options: .caseInsensitive) != nil
                || $0.author.range(of: query, options: .caseInsensitive) != nil
        }
    }

    /// What the grid shows: the visible books, "No books match" for a search that finds nothing, or
    /// "Nothing on this shelf yet" for an empty shelf with no search.
    enum ShelfContent: Equatable {
        case books([BookItem])
        case noMatch(query: String)
        case emptyShelf
    }

    var shelfContent: ShelfContent {
        let visible = visibleBooks
        if !visible.isEmpty { return .books(visible) }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? .emptyShelf : .noMatch(query: query)
    }

    /// How many books `shelf` holds (the shelf filter's labels).
    func count(_ shelf: ShelfFilter) -> Int {
        books.count(where: shelf.includes)
    }

    /// The "Continue reading" card: the first started book that is not finished.
    var continueReading: BookItem? {
        books.first { $0.isStarted && !$0.isFinished }
    }

    private func show(_ list: [LibraryBook]) {
        hasLoaded = true
        lastList = list
        mapReadingData()
    }

    /// Re-reads the reading data of the listed books (finished, position, progress, excerpt): the
    /// reader saved them while it was open, and the library list does not change for that.
    func refreshReadingData() {
        mapReadingData()
    }

    private func mapReadingData() {
        books = lastList.map {
            bookItemOf(
                book: $0,
                finished: preferences.isFinished($0.uri),
                chapter: preferences.getReadingPosition($0.uri).chapter,
                savedProgress: preferences.getProgress($0.uri),
                excerpt: preferences.getExcerpt($0.uri))
        }
    }

    /// Imports a picked or "Open in" file, `displayName` being the name the reader sees, and opens
    /// it once it is in the list -- unless `opensBook` is off or a later import has been asked for
    /// meanwhile (of queued imports only the last one opens). With another tab selected by then it is
    /// not opened, now or later: the app's notice says it is in the library. A security-scoped `url` (the file
    /// picker's) is accessed for the import only. The single entry for every import; the returned
    /// task ends with it.
    @discardableResult
    func importBook(_ url: URL, displayName: String, opensBook: Bool = true) -> Task<Void, Never> {
        runningImports += 1
        importRequests += 1
        let request = importRequests
        let previous = lastImport
        let task = Task {
            defer {
                runningImports -= 1
                importTasks[request] = nil
                cancelledImports.remove(request)
            }
            await previous?.value
            // The start's sweep must not judge the files of an import that has just begun.
            await startupSweep.value
            let outcome: ImportBookUseCase.Outcome
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                outcome = try await importer(url, displayName: displayName)
            } catch {
                return // cancelled: nothing to show
            }
            // Cancelled as the import ended: nothing is shown or opened.
            if Task.isCancelled { return }
            switch outcome {
            case .opened(let uri):
                // Loading ends only once the book is in the list: dropping it before showed
                // "Your library is empty" while the book opened over it.
                await awaitInLibrary(uri)
                guard opensBook, request == importRequests, !Task.isCancelled else { return }
                if tabs.isSelected(.library) {
                    openedBook = uri
                } else {
                    // The list may still not show it (`libraryWait` ran out): then the file's name.
                    notice.showInLibrary(books.first { $0.uri == uri }?.title ?? displayName)
                }
            case .limitReached:
                showLimitReached = true
            case .failed(let message):
                showError(Self.openFailedTitle, message)
            }
        }
        lastImport = task
        importTasks[request] = task
        return task
    }

    /// A cancel was asked for and the imports it cancelled have not all ended yet (they clean up
    /// first): the overlay says "Cancelling…" and its button is off.
    var isCancelling: Bool { !cancelledImports.isEmpty }

    /// Cancels every running and queued import: each ends with nothing shown and nothing opened,
    /// and the import's own cleanup keeps none of its files or rows (a book whose add has already
    /// landed stays in the library). Imports asked for afterwards run normally.
    func cancelImports() {
        for (request, task) in importTasks {
            task.cancel()
            cancelledImports.insert(request)
        }
    }

    /// Waits (bounded by `libraryWait`) until the list shows `uri`; the bound keeps a lost update
    /// from pinning loading on.
    private func awaitInLibrary(_ uri: String) async {
        let deadline = ContinuousClock.now.advanced(by: libraryWait)
        while !books.contains(where: { $0.uri == uri }), ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Opens a library book: touched first (it moves to the top), then opened, unless the Library was
    /// left meanwhile (also when the reader is back by then: nothing opens late).
    @discardableResult
    func openBookFromLibrary(_ uri: String) -> Task<Void, Never> {
        let visit = tabs.changes
        return Task {
            do {
                try await library.touchBook(uri)
            } catch {
                // It only leaves the order as it was: the book still opens.
                report(error, "Book touch failed")
            }
            if tabs.changes == visit { openedBook = uri }
        }
    }

    /// Takes `uri` out of the library (see `DeleteBookUseCase`), with the reader's own data when
    /// `alsoReadingData`.
    @discardableResult
    func deleteBook(_ uri: String, alsoReadingData: Bool) -> Task<Void, Never> {
        Task {
            do {
                try await deleter.delete(uri, alsoReadingData: alsoReadingData)
            } catch is CancellationError {
                // Nothing to show.
            } catch {
                // The row step failed: the book is whole and still listed.
                report(error, "Book delete failed")
                showError(Self.deleteFailedTitle, error.localizedDescription)
            }
        }
    }

    /// What the file picker offers. Asked each time it opens: another app installed or removed meanwhile
    /// changes the types the system knows for an extension.
    func pickerTypes() -> [UTType] { BookFileTypes.types(for: importer.fileExtensions) }

    /// The file picker could not hand over a file.
    func pickerFailed(_ error: any Error) {
        showError(Self.openFailedTitle, error.localizedDescription)
    }

    func dismissError() {
        setAlert(.error, false)
        errorMessage = nil
    }

    private func showError(_ title: String, _ message: String) {
        errorTitle = title
        errorMessage = message
        setAlert(.error, true)
    }

    /// Records `error` as a non-fatal, unless it is a cancellation.
    private func report(_ error: any Error, _ message: String) {
        if !(error is CancellationError) { crashReporter.recordNonFatal(error, message: message) }
    }
}
