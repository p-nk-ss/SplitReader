#if DEBUG
import Foundation
import MirrolitCore
import MirrolitData
import Synchronization
import Testing
@testable import Mirrolit

/// `-debugCatalog`: every catalog request answered from `<folder>/catalog.json`, never the network.
@Suite(.timeLimit(.minutes(1)))
struct DebugCatalogTests {
    private let feed = URL(string: "https://catalog.test/feed?query=a%2Bb")!
    private let book = URL(string: "https://catalog.test/book.epub")!

    /// Writes `entries` as the folder's manifest (replacing any earlier one).
    private func writeManifest(_ entries: [[String: Any]], in folder: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: entries)
        try data.write(to: folder.appendingPathComponent("catalog.json"))
    }

    /// A file in `folder` holding `text`, its absolute path.
    private func file(_ name: String, _ text: String, in folder: URL) throws -> String {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url.path
    }

    private func error(_ body: () async throws -> Void) async -> (any Error)? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }

    @Test("a file entry answers get with the file's bytes and download with a copy of it")
    func fileEntry() async throws {
        try await withTempRoot { root in
            let feedPath = try file("feed.xml", "<feed/>", in: root)
            let bookPath = try file("book.epub", "EPUB BYTES", in: root)
            try writeManifest([["url": feed.absoluteString, "file": feedPath], ["url": book.absoluteString, "file": bookPath]], in: root)
            let transport = DebugCatalogTransport(folder: root)

            #expect(try await transport.get(feed) == Data("<feed/>".utf8))
            let target = root.appendingPathComponent("out/downloaded.epub")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("old".utf8).write(to: target)
            try await transport.download(book, to: target)
            #expect(try Data(contentsOf: target) == Data("EPUB BYTES".utf8))
        }
    }

    @Test("a status entry throws that HTTP status, as the network transport does")
    func statusEntry() async throws {
        try await withTempRoot { root in
            try writeManifest([["url": feed.absoluteString, "status": 503]], in: root)
            let transport = DebugCatalogTransport(folder: root)
            #expect(await error { _ = try await transport.get(feed) } as? CatalogHTTPError == CatalogHTTPError(status: 503))
        }
    }

    @Test("an error entry: offline is notConnectedToInternet, timeout is timedOut; a download leaves no file")
    func errorEntries() async throws {
        try await withTempRoot { root in
            try writeManifest([["url": feed.absoluteString, "error": "offline"], ["url": book.absoluteString, "error": "timeout"]], in: root)
            let transport = DebugCatalogTransport(folder: root)
            #expect((await error { _ = try await transport.get(feed) } as? URLError)?.code == .notConnectedToInternet)
            let target = root.appendingPathComponent("downloaded.epub")
            #expect((await error { try await transport.download(book, to: target) } as? URLError)?.code == .timedOut)
            #expect(!FileManager.default.fileExists(atPath: target.path))
            #expect(CatalogMessages.text(for: await error { _ = try await transport.get(feed) }!, .search) == "No internet connection.")
        }
    }

    @Test("a URL not listed exactly fails as cannotFindHost")
    func unlisted() async throws {
        try await withTempRoot { root in
            try writeManifest([["url": feed.absoluteString, "file": try file("feed.xml", "x", in: root)]], in: root)
            let transport = DebugCatalogTransport(folder: root)
            let near = URL(string: "https://catalog.test/feed?query=a+b")!
            #expect((await error { _ = try await transport.get(near) } as? URLError)?.code == .cannotFindHost)
            #expect((await error { _ = try await transport.get(book) } as? URLError)?.code == .cannotFindHost)
        }
    }

    @Test("the manifest is read at every request: a rewrite between two requests changes the answer")
    func rewritten() async throws {
        try await withTempRoot { root in
            try writeManifest([["url": feed.absoluteString, "file": try file("one.xml", "one", in: root)]], in: root)
            let transport = DebugCatalogTransport(folder: root)
            #expect(try await transport.get(feed) == Data("one".utf8))
            try writeManifest([["url": feed.absoluteString, "error": "offline"]], in: root)
            #expect((await error { _ = try await transport.get(feed) } as? URLError)?.code == .notConnectedToInternet)
        }
    }

    @Test("delaySeconds waits through the injected sleep before the answer")
    func delay() async throws {
        try await withTempRoot { root in
            try writeManifest([
                ["url": feed.absoluteString, "file": try file("feed.xml", "x", in: root), "delaySeconds": 1.5],
                ["url": book.absoluteString, "status": 503],
            ], in: root)
            let slept = Mutex<[Duration]>([])
            let transport = DebugCatalogTransport(folder: root, sleep: { duration in slept.withLock { $0.append(duration) } })
            #expect(try await transport.get(feed) == Data("x".utf8))
            #expect(slept.withLock { $0 } == [.milliseconds(1500)])
            _ = await error { _ = try await transport.get(book) }
            #expect(slept.withLock { $0 } == [.milliseconds(1500)], "no delay without delaySeconds")
        }
    }

    @Test("a missing manifest, and the transport of a flag without a folder: every request fails as offline")
    func missingManifest() async throws {
        try await withTempRoot { root in
            let transport = DebugCatalogTransport(folder: root)
            #expect((await error { _ = try await transport.get(feed) } as? URLError)?.code == .notConnectedToInternet)
            let target = root.appendingPathComponent("downloaded.epub")
            #expect((await error { try await transport.download(book, to: target) } as? URLError)?.code == .notConnectedToInternet)
            #expect(!FileManager.default.fileExists(atPath: target.path))
            #expect((await error { _ = try await DebugCatalogTransport.offline.get(feed) } as? URLError)?.code == .notConnectedToInternet)
        }
    }

    @Test("-debugCatalog: absent is the network; a folder with its manifest is the debug transport, no problem")
    func flag() async throws {
        try await withTempRoot { root in
            let none = DebugLaunch(arguments: ["/path/Mirrolit"])
            #expect(none.catalogTransport() == nil)
            #expect(none.openInBrowser() == nil, "the system's browser")
            #expect(none.catalogProblem == nil)

            try writeManifest([], in: root)
            let launch = DebugLaunch(arguments: ["/path/Mirrolit", "-debugCatalog", root.path])
            #expect(launch.catalog?.path == root.path)
            #expect(launch.catalogProblem == nil)
            #expect(launch.catalogTransport() is DebugCatalogTransport)
            let open = try #require(launch.openInBrowser())
            #expect(await open(URL(string: "https://example.invalid/")!) == false, "nothing leaves the app")
        }
    }

    @Test("-debugCatalog without a folder, with a relative one or without catalog.json: reported, and offline, never the network")
    func flagProblems() async throws {
        try await withTempRoot { root in
            let none = DebugLaunch(arguments: ["/path/Mirrolit", "-debugCatalog"])
            #expect(none.catalogProblem == "-debugCatalog needs a folder; every catalog request fails as offline")
            let relative = DebugLaunch(arguments: ["/path/Mirrolit", "-debugCatalog", "fixtures/catalog"])
            #expect(relative.catalogProblem
                == "-debugCatalog needs an absolute folder, not \"fixtures/catalog\"; every catalog request fails as offline")
            let empty = DebugLaunch(arguments: ["/path/Mirrolit", "-debugCatalog", root.path])
            #expect(empty.catalogProblem
                == "-debugCatalog folder \(root.path) has no catalog.json; every catalog request fails as offline until it is written")

            for launch in [none, relative, empty] {
                let transport = try #require(launch.catalogTransport())
                #expect(transport is DebugCatalogTransport, "never the network transport")
                #expect((await error { _ = try await transport.get(feed) } as? URLError)?.code == .notConnectedToInternet)
            }
        }
    }
}
#endif
