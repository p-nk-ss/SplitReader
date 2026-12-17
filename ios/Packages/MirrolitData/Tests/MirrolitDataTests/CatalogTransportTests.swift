import CryptoKit
import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The catalog's one door to the network, driven through `StubURLProtocol` on the test's own
/// ephemeral session (no test touches the network). What is pinned: the exact bytes come back or land
/// in the file; the request says only who is asking; redirects are followed; a failure of any kind
/// (HTTP, a cut connection, a body over the cap, a cancel) leaves no file and no URL in the error.
/// Serialised: the stub's script table is global state.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CatalogTransportTests {
    private let userAgent = "Mirrolit/1.0 (+https://github.com/p-nk-ss/SplitReader)"

    private func transport(maxTextBytes: Int = URLSessionCatalogTransport.maxTextBytes,
                           maxBookBytes: Int64 = URLSessionCatalogTransport.maxBookBytes) -> URLSessionCatalogTransport {
        URLSessionCatalogTransport(session: StubURLProtocol.makeSession(), maxTextBytes: maxTextBytes, maxBookBytes: maxBookBytes)
    }

    /// A fresh folder for one test's file; removed by the caller.
    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-transport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    private func body(_ count: Int) -> Data { Data((0..<count).map { UInt8(($0 * 7 + 3) % 251) }) }

    private func length(_ count: Int) -> [String: String] { ["Content-Length": "\(count)"] }

    // MARK: - Success

    @Test("get returns a 200 body byte for byte")
    func getReturnsBody() async throws {
        let payload = body(10_000)
        let server = StubServer([.response(status: 200, headers: length(payload.count)), .data(payload)])
        defer { server.close() }

        let data = try await transport().get(server.url("/ebooks/search.opds/"))

        #expect(data == payload)
    }

    @Test("download writes a 3 MB body byte for byte, replacing an existing file")
    func downloadWritesBody() async throws {
        let payload = body(3 * 1024 * 1024)
        let server = StubServer([.response(status: 200, headers: length(payload.count)),
                                 .data(payload.prefix(1_000_000)), .data(payload.suffix(from: 1_000_000))])
        defer { server.close() }
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("book.epub")
        try Data(repeating: 0xEE, count: 5_000_000).write(to: file)   // longer than the body: must not survive past it

        try await transport().download(server.url("/ebooks/1342.epub.images"), to: file)

        let written = try Data(contentsOf: file)
        #expect(written.count == payload.count)
        #expect(SHA256.hash(data: written) == SHA256.hash(data: payload))
    }

    /// What the loader adds on the wire (its generic Accept / Accept-Encoding) is not visible to the
    /// stub; this pins what the transport itself sets, and that the reader's languages are replaced.
    @Test("the request sets exactly User-Agent and Accept-Language: en")
    func setsUserAgentAndFixedLanguage() async throws {
        let server = StubServer([.response(status: 200, headers: [:]), .data(Data("ok".utf8))])
        defer { server.close() }

        _ = try await transport().get(server.url("/feed"))

        let request = try #require(server.requests.first)
        #expect(request.allHTTPHeaderFields == ["User-Agent": userAgent, "Accept-Language": "en"])
        #expect(URLSessionCatalogTransport.userAgent == userAgent)
        #expect(URLSessionCatalogTransport.acceptLanguage == "en")
    }

    @Test("a 302 to a 200 is followed")
    func redirectFollowed() async throws {
        let payload = body(4_000)
        let target = StubServer([.response(status: 200, headers: length(payload.count)), .data(payload)])
        defer { target.close() }
        let origin = StubServer([.redirect(status: 302, location: target.url("/cache/epub/1342/pg1342-images.epub"))])
        defer { origin.close() }
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("book.epub")

        try await transport().download(origin.url("/ebooks/1342.epub.images"), to: file)

        #expect(try Data(contentsOf: file) == payload)
        #expect(target.requests.first?.value(forHTTPHeaderField: "User-Agent") == userAgent)
    }

    // MARK: - HTTP errors

    @Test("a non-2xx answer throws CatalogHTTPError with its status", arguments: [404, 503])
    func getHTTPError(status: Int) async throws {
        let server = StubServer([.response(status: status, headers: [:]), .data(Data("<html>error</html>".utf8))])
        defer { server.close() }

        let error = await #expect(throws: CatalogHTTPError.self) { _ = try await transport().get(server.url("/feed")) }
        #expect(error == CatalogHTTPError(status: status))
    }

    @Test("a download answered with a non-2xx throws its status and leaves no file", arguments: [404, 503])
    func downloadHTTPError(status: Int) async throws {
        let server = StubServer([.response(status: status, headers: [:]), .data(Data("<html>error</html>".utf8))])
        defer { server.close() }
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("book.epub")
        try Data("an earlier file".utf8).write(to: file)

        let error = await #expect(throws: CatalogHTTPError.self) {
            try await transport().download(server.url("/ebooks/1.epub.images"), to: file)
        }
        #expect(error == CatalogHTTPError(status: status))
        #expect(!exists(file))
    }

    @Test("a 302 that leads to a 404 fails with status 404, leaves no file and names no URL")
    func redirectToNotFound() async throws {
        let target = StubServer([.response(status: 404, headers: [:]), .data(Data("<html>gone</html>".utf8))])
        defer { target.close() }
        let origin = StubServer([.redirect(status: 302, location: target.url("/cache/epub/1342/pg1342-images.epub"))])
        defer { origin.close() }
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("book.epub")
        try Data("an earlier file".utf8).write(to: file)

        let error = await #expect(throws: (any Error).self) {
            try await transport().download(origin.url("/ebooks/1342.epub.images"), to: file)
        }

        #expect(error as? CatalogHTTPError == CatalogHTTPError(status: 404))
        #expect(!exists(file))
        let texts = error.map { e in
            [String(describing: e), String(reflecting: e), e.localizedDescription, "\((e as NSError).userInfo)",
             CatalogMessages.text(for: e, .download)]
        } ?? []
        for text in texts {
            #expect(!text.contains("://") && !text.contains(origin.host) && !text.contains(target.host)
                    && !text.contains("1342"), "\(text)")
        }
    }

    // MARK: - Network errors

    @Test("a transport failure is rethrown as its code only, without the URL")
    func urlErrorCodeOnly() async throws {
        let server = StubServer([.failNamingURL(.timedOut)])
        defer { server.close() }

        let error = await #expect(throws: URLError.self) { _ = try await transport().get(server.url("/feed?query=secret")) }
        #expect(error?.code == .timedOut)
        #expect(error.map { ($0 as NSError).userInfo.isEmpty } == true, "\(String(describing: error.map { ($0 as NSError).userInfo }))")
    }

    @Test("a download cut after 1 MB throws the URLError and leaves no file")
    func downloadCut() async throws {
        let payload = body(3 * 1024 * 1024)
        let server = StubServer([.response(status: 200, headers: length(payload.count)),
                                 .data(payload.prefix(1024 * 1024)), .failNamingURL(.networkConnectionLost)])
        defer { server.close() }
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("book.epub")

        let error = await #expect(throws: URLError.self) {
            try await transport().download(server.url("/ebooks/1.epub.images"), to: file)
        }
        #expect(error?.code == .networkConnectionLost)
        #expect(error.map { ($0 as NSError).userInfo.isEmpty } == true)
        #expect(!exists(file))
    }

    // MARK: - Caps

    /// The stub would send the few bytes and finish: only a transport that trusts the header refuses.
    @Test("a Content-Length over the text cap throws before the body is read")
    func getContentLengthOverCap() async throws {
        let server = StubServer([.response(status: 200, headers: length(URLSessionCatalogTransport.maxTextBytes + 1)),
                                 .data(Data("tiny".utf8))])
        defer { server.close() }

        await #expect(throws: CatalogTooLargeError.self) { _ = try await transport().get(server.url("/feed")) }
    }

    @Test("a Content-Length over the book cap throws before the body is read and leaves no file")
    func downloadContentLengthOverCap() async throws {
        let server = StubServer([.response(status: 200, headers: ["Content-Length": "\(URLSessionCatalogTransport.maxBookBytes + 1)"]),
                                 .data(Data("tiny".utf8))])
        defer { server.close() }
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("book.epub")

        await #expect(throws: CatalogTooLargeError.self) {
            try await transport().download(server.url("/ebooks/1.epub.images"), to: file)
        }
        #expect(!exists(file))
    }

    @Test("the caps are 8 MB of text and 200 MB of book")
    func capValues() {
        #expect(URLSessionCatalogTransport.maxTextBytes == 8 * 1024 * 1024)
        #expect(URLSessionCatalogTransport.maxBookBytes == 200 * 1024 * 1024)
    }

    @Test("a text body that passes the cap while streaming throws; one exactly at the cap is returned")
    func getStreamOverCap() async throws {
        let over = StubServer([.response(status: 200, headers: [:]), .data(body(600)), .data(body(500))])
        defer { over.close() }
        let exact = StubServer([.response(status: 200, headers: [:]), .data(body(1_000))])
        defer { exact.close() }
        let small = transport(maxTextBytes: 1_000, maxBookBytes: 1_000)

        await #expect(throws: CatalogTooLargeError.self) { _ = try await small.get(over.url("/feed")) }
        #expect(try await small.get(exact.url("/feed")) == body(1_000))
    }

    @Test("a book that passes the cap while streaming throws and leaves no file; one exactly at the cap is written")
    func downloadStreamOverCap() async throws {
        let cap = 200_000
        let over = StubServer([.response(status: 200, headers: [:]), .data(body(150_000)), .data(body(100_000))])
        defer { over.close() }
        let exact = StubServer([.response(status: 200, headers: [:]), .data(body(cap))])
        defer { exact.close() }
        let small = transport(maxTextBytes: cap, maxBookBytes: Int64(cap))
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("book.epub")

        await #expect(throws: CatalogTooLargeError.self) { try await small.download(over.url("/ebooks/1.epub.images"), to: file) }
        #expect(!exists(file))

        try await small.download(exact.url("/ebooks/2.epub.images"), to: file)
        #expect(try Data(contentsOf: file) == body(cap))
    }

    // MARK: - Cancel

    /// The stub sends two whole chunks and then holds the connection open until the client cancels.
    /// The test cancels on the transport's first write (an event, not a timer), so the cancel lands
    /// mid-body with bytes in the file; if the download ends before any write, the stream finishes and
    /// the test fails at once with the download's result.
    @Test("a cancelled download throws CancellationError and leaves no file")
    func downloadCancelled() async throws {
        let chunk = URLSessionCatalogTransport.chunkSize
        let server = StubServer([.response(status: 200, headers: length(3 * 1024 * 1024)), .data(body(2 * chunk)), .hang])
        defer { server.close() }
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("book.epub")
        let (writes, written) = AsyncStream<Int64>.makeStream()
        let transport = URLSessionCatalogTransport(session: StubURLProtocol.makeSession(),
                                                   maxTextBytes: URLSessionCatalogTransport.maxTextBytes,
                                                   maxBookBytes: URLSessionCatalogTransport.maxBookBytes,
                                                   onWrite: { written.yield($0) })

        let task = Task {
            defer { written.finish() }
            try await transport.download(server.url("/ebooks/1.epub.images"), to: file)
        }
        var firstWrite: Int64?
        for await total in writes { firstWrite = total; break }
        let bytesOnDisk = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        task.cancel()
        let result = await task.result

        #expect(firstWrite != nil, "the download ended before writing anything: \(result)")
        #expect(bytesOnDisk > 0, "the cancel must land with bytes in the file")
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(!exists(file))
    }

    // MARK: - Session

    @Test("the production session is ephemeral, keeps no cookies and no cache, 30 s / 300 s timeouts")
    func productionSession() {
        let configuration = URLSessionCatalogTransport.productionSession().configuration
        #expect(configuration.timeoutIntervalForRequest == 30)
        #expect(configuration.timeoutIntervalForResource == 300)
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.httpCookieAcceptPolicy == .never)
    }
}
