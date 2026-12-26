import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// "Open in Mirrolit": a file handed over by another app is imported through the Library's view
/// model, and the system's copy in `Documents/Inbox` (never anything else) is deleted afterwards.
@MainActor
struct IncomingFilesTests {
    @Test("a file opened from another app is imported and its Inbox copy removed")
    func importedAndInboxCopyRemoved() async throws {
        let h = try LibraryHarness()
        defer { h.close() }
        let incoming = IncomingFiles(library: h.viewModel, inbox: inbox(h))
        let file = try write("Some Book.epub", in: inbox(h))

        await incoming.handle(file).value

        let key = contentKey(Data("a book".utf8))
        #expect(h.viewModel.books.map(\.uri) == [key])
        #expect(h.viewModel.openedBook == key)
        #expect(h.viewModel.errorMessage == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path), "the Inbox copy must be removed")
    }

    @Test("a failed import still removes the Inbox copy")
    func failedImportRemovesInboxCopy() async throws {
        let h = try LibraryHarness(parser: FakeBookParser(failure: FakeFailure("This book is broken.")))
        defer { h.close() }
        let incoming = IncomingFiles(library: h.viewModel, inbox: inbox(h))
        let file = try write("Broken.epub", in: inbox(h))

        await incoming.handle(file).value

        #expect(h.viewModel.errorTitle == "Can't open this book")
        #expect(h.viewModel.errorMessage == "This book is broken.")
        #expect(h.viewModel.books.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path), "the Inbox copy must be removed")
    }

    @Test("a file outside the Inbox is never removed, even with Inbox in its path")
    func outsideTheInboxIsKept() async throws {
        let h = try LibraryHarness()
        defer { h.close() }
        h.entitlement.setPremium(true) // five books
        let incoming = IncomingFiles(library: h.viewModel, inbox: inbox(h))
        let documents = h.root.appendingPathComponent("Documents", isDirectory: true)
        let outside = [
            try write("picked.epub", in: h.root.appendingPathComponent("picked", isDirectory: true), content: Data("1".utf8)),
            // A sibling whose name starts with "Inbox", and folders that merely contain the word.
            try write("sibling.epub", in: documents.appendingPathComponent("Inbox2", isDirectory: true), content: Data("2".utf8)),
            try write("deep.epub", in: h.root.appendingPathComponent("Other/Documents/Inbox", isDirectory: true), content: Data("3".utf8)),
            try write("named Inbox.epub", in: documents, content: Data("4".utf8)),
        ]
        try FileManager.default.createDirectory(at: inbox(h), withIntermediateDirectories: true)
        // Spelled through the Inbox, but the file is beside it.
        let dotted = URL(fileURLWithPath: inbox(h).path + "/../dotted.epub")
        try Data("dotted".utf8).write(to: dotted)

        for (n, file) in (outside + [dotted]).enumerated() {
            await incoming.handle(file).value
            #expect(FileManager.default.fileExists(atPath: file.path), "\(file.path) must not be removed")
            #expect(h.viewModel.books.count == n + 1, "\(file.lastPathComponent) must still be imported")
        }
    }

    @Test("the Inbox copy is recognised through a symlinked path (/var and /private/var)")
    func inboxThroughSymlink() async throws {
        let h = try LibraryHarness()
        defer { h.close() }
        // `real` holds the container; `link` points at it, as /var points at /private/var.
        let real = h.root.appendingPathComponent("private/var", isDirectory: true)
        let link = h.root.appendingPathComponent("var", isDirectory: true)
        let realInbox = real.appendingPathComponent("Documents/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: realInbox, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let linkedInbox = link.appendingPathComponent("Documents/Inbox", isDirectory: true)

        // The inbox named through the link, the file through the real path …
        let first = try write("first.epub", in: realInbox, content: Data("first".utf8))
        await IncomingFiles(library: h.viewModel, inbox: linkedInbox).handle(first).value
        #expect(!FileManager.default.fileExists(atPath: first.path))

        // … and the other way round.
        let second = try write("second.epub", in: realInbox, content: Data("second".utf8))
        let secondViaLink = linkedInbox.appendingPathComponent("second.epub")
        await IncomingFiles(library: h.viewModel, inbox: realInbox).handle(secondViaLink).value
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(h.viewModel.books.count == 2)
    }

    @Test("two files opened in a row are both imported, and the later one opens")
    func twoFilesInARow() async throws {
        let h = try LibraryHarness()
        defer { h.close() }
        let incoming = IncomingFiles(library: h.viewModel, inbox: inbox(h))
        let first = try write("first.epub", in: inbox(h), content: Data("first".utf8))
        let second = try write("second.epub", in: inbox(h), content: Data("second".utf8))

        let firstTask = incoming.handle(first)
        let secondTask = incoming.handle(second)
        await firstTask.value
        await secondTask.value

        #expect(Set(h.viewModel.books.map(\.uri)) == [contentKey(Data("first".utf8)), contentKey(Data("second".utf8))])
        #expect(h.viewModel.openedBook == contentKey(Data("second".utf8)))
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(!FileManager.default.fileExists(atPath: second.path))
    }

    /// A cold start: the file arrives before the Library has shown anything (no list yet) and while
    /// the startup sweep still runs. It waits for the sweep, then imports; its Inbox copy stays until
    /// the import is done.
    @Test("a file opened at a cold start waits for the startup sweep and is still imported")
    func coldStart() async throws {
        let sweepGate = Gate()
        let sweep = Task { await sweepGate.wait() }
        let h = try LibraryHarness(library: FakeBookLibraryRepository(quietUntilPut: true), startupSweep: sweep)
        defer { h.close() }
        let incoming = IncomingFiles(library: h.viewModel, inbox: inbox(h))
        let file = try write("Cold.epub", in: inbox(h))

        let task = incoming.handle(file)
        await eventually { sweepGate.reached }
        // No signal: the import waits for the sweep task's value; nothing says it has reached that wait
        // rather than not started (seam: a probe of the import's phase).
        await settle()
        #expect(h.files.copies == 0, "the sweep still runs: nothing may be copied yet")
        #expect(FileManager.default.fileExists(atPath: file.path), "the Inbox copy is the import's source")

        sweepGate.open()
        await task.value
        #expect(h.files.copies == 1)
        #expect(h.viewModel.books.map(\.uri) == [contentKey(Data("a book".utf8))])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("a URL that is not a file is ignored")
    func notAFile() async throws {
        let h = try LibraryHarness()
        defer { h.close() }

        await IncomingFiles(library: h.viewModel, inbox: inbox(h)).handle(URL(string: "https://example.com/book.epub")!).value

        #expect(h.files.copies == 0)
        #expect(h.viewModel.errorMessage == nil)
    }

    // ── Inbox copies left behind (a kill mid-import, a failed remove) ───────

    @Test("an Inbox copy older than an hour is removed; a fresh one, a folder and a file elsewhere are kept")
    func staleInboxCopiesRemoved() async throws {
        let h = try LibraryHarness()
        defer { h.close() }
        let inbox = inbox(h)
        let old = try write("old.epub", in: inbox)
        let folder = inbox.appendingPathComponent("Folder", isDirectory: true)
        let inFolder = try write("inside.epub", in: folder)
        let outside = try write("outside.epub", in: h.root.appendingPathComponent("Documents", isDirectory: true))
        let later = Date().addingTimeInterval(61 * 60)

        // A minute short of the hour: everything is fresh.
        IncomingFiles.removeStaleInboxCopies(in: inbox, now: Date().addingTimeInterval(59 * 60))
        #expect(FileManager.default.fileExists(atPath: old.path), "a fresh Inbox copy may be about to be imported")

        IncomingFiles.removeStaleInboxCopies(in: inbox, now: later)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: folder.path), "a folder is never removed")
        #expect(FileManager.default.fileExists(atPath: inFolder.path), "only files directly in the Inbox")
        #expect(FileManager.default.fileExists(atPath: outside.path), "nothing outside the Inbox")
    }

    @Test("a backdated file in the Inbox counts as fresh while it has just arrived")
    func backdatedArrivalIsFresh() async throws {
        let h = try LibraryHarness()
        defer { h.close() }
        // A copy keeps its source's modification date: a book downloaded last year, handed over now.
        let file = try write("downloaded long ago.epub", in: inbox(h))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-365 * 86_400)], ofItemAtPath: file.path)

        IncomingFiles.removeStaleInboxCopies(in: inbox(h), now: Date())

        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("a missing Inbox is fine")
    func missingInbox() throws {
        let h = try LibraryHarness()
        defer { h.close() }
        IncomingFiles.removeStaleInboxCopies(in: inbox(h), now: Date().addingTimeInterval(2 * 3600))
        #expect(!FileManager.default.fileExists(atPath: inbox(h).path))
    }

    private func inbox(_ h: LibraryHarness) -> URL {
        h.root.appendingPathComponent("Documents/Inbox", isDirectory: true)
    }

    private func write(_ name: String, in folder: URL, content: Data = Data("a book".utf8)) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try content.write(to: file)
        return file
    }
}
