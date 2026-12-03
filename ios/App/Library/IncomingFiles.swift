import Foundation
import MirrolitCore

/// "Open in Mirrolit": a book file another app hands over (`onOpenURL`). The system has copied it
/// into the app's `Documents/Inbox` (the app does not open documents in place). It is imported
/// through the Library's `importBook` -- which waits for the startup sweep, so a file arriving at a
/// cold start, before the Library has shown, is still imported -- under its own file name. Once the
/// import has ended, whatever its outcome, that Inbox copy is deleted: the only file the app ever
/// deletes outside its own folders (with the Inbox copies a killed import left, removed at start
/// once they are an hour old). A file anywhere else is never deleted.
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

    /// Removes the Inbox copies an import never removed (the app killed mid-import, a remove that
    /// failed): regular files directly in `inbox` that arrived over an hour ago
    /// (`StagedFiles.STALE_TEMP_MILLIS`). Never a folder, a link or anything outside the Inbox, and
    /// never a fresh file -- an "Open in" import may be about to read it. A file's age is its last
    /// status change: a copy keeps its source's modification date, but its status changes when it
    /// lands in the Inbox. Runs at start, off the main actor. Best-effort: never throws.
    nonisolated static func removeStaleInboxCopies(in inbox: URL, now: Date) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: inbox.path) else { return } // no Inbox yet
        let nowMillis = millis(now)
        for name in names {
            let file = inbox.appendingPathComponent(name)
            var info = stat()
            // lstat: a link is judged as itself, never followed.
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            let arrived = max(millis(info.st_mtimespec), millis(info.st_ctimespec))
            if nowMillis - arrived > StagedFiles.STALE_TEMP_MILLIS { try? fm.removeItem(at: file) }
        }
    }

    private nonisolated static func millis(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    private nonisolated static func millis(_ time: timespec) -> Int64 {
        Int64(time.tv_sec) * 1000 + Int64(time.tv_nsec) / 1_000_000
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
