import Foundation

/// "Open in Mirrolit": a book file another app hands over (`onOpenURL`). The system has copied it
/// into the app's `Documents/Inbox` (the app does not open documents in place). It is imported
/// through the Library's `importBook` -- which waits for the startup sweep, so a file arriving at a
/// cold start, before the Library has shown, is still imported -- under its own file name. Once the
/// import has ended, whatever its outcome, that Inbox copy is deleted: the only file the app ever
/// deletes outside its own folders. A file anywhere else is never deleted.
@MainActor
final class IncomingFiles {
    private let library: LibraryViewModel
    private let inbox: URL

    /// `inbox`: the system's `Documents/Inbox` of the app (`AppPaths.inbox()`).
    init(library: LibraryViewModel, inbox: URL) {
        self.library = library
        self.inbox = inbox
    }

    /// Imports `url`, then deletes it if it is the system's Inbox copy. The task ends after both.
    @discardableResult
    func handle(_ url: URL) -> Task<Void, Never> {
        guard url.isFileURL else { return Task {} }
        // Decided now, while the file is there to resolve.
        let inboxCopy = Self.resolved(url).flatMap { file in
            Self.resolved(inbox).flatMap { inbox in Self.isInside(file, inbox) ? file : nil }
        }
        let importing = library.importBook(url, displayName: url.lastPathComponent)
        return Task {
            await importing.value
            if let inboxCopy { try? FileManager.default.removeItem(at: inboxCopy) }
        }
    }

    /// `file` lies under `folder`, both resolved: compared by whole path components, so neither
    /// `Inbox2` nor `Other/Documents/Inbox` passes for the Inbox.
    private static func isInside(_ file: URL, _ folder: URL) -> Bool {
        let fileParts = file.pathComponents
        let folderParts = folder.pathComponents
        return fileParts.count > folderParts.count && Array(fileParts.prefix(folderParts.count)) == folderParts
    }

    /// The real path of an existing file: symlinks (`/var` → `/private/var`), `.` and `..` resolved.
    /// `URL.resolvingSymlinksInPath` is not used: it strips `/private` again.
    private static func resolved(_ url: URL) -> URL? {
        guard let real = realpath(url.path, nil) else { return nil }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real))
    }
}
