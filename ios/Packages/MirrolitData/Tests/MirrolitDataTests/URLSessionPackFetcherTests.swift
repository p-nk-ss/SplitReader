import Foundation
import Synchronization
import Testing
@testable import MirrolitData

/// The fetcher is the pack store's only door to the network, and resume is the whole reason it
/// exists: a pack is tens of megabytes over a phone connection, so a cut transfer must continue
/// rather than start again. Port of `OkHttpPackFetcherTest.kt`, driven through `StubURLProtocol`
/// (no test touches the network) so the assertions are on the request actually sent and the bytes
/// actually handed over. Serialised: the stub's script table is global state.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct URLSessionPackFetcherTests {
    /// Collects every chunk and the `onStart` calls, so a test asserts on the whole body.
    final class Sink: Sendable {
        private let state = Mutex<(chunks: [Data], starts: [Int64?])>(([], []))
        var chunks: [Data] { state.withLock { $0.chunks } }
        var received: Data { chunks.reduce(into: Data()) { $0.append($1) } }
        var starts: [Int64?] { state.withLock { $0.starts } }
        func onStart(_ expected: Int64?) { state.withLock { $0.starts.append(expected) } }
        func onChunk(_ data: Data) { state.withLock { $0.chunks.append(data) } }
    }

    private let payload = Data((0..<200_000).map { UInt8($0 % 251) })   // > one 64 KiB chunk

    private func fetch(_ server: StubServer, url: URL? = nil, offset: Int64 = 0, sink: Sink) async throws -> Int64 {
        let fetcher = URLSessionPackFetcher(session: StubURLProtocol.makeSession())
        return try await fetcher.fetch(url ?? server.url(), offset: offset,
                                       onStart: { sink.onStart($0) }, onChunk: { sink.onChunk($0) })
    }

    private func length(_ data: Data) -> [String: String] { ["Content-Length": "\(data.count)"] }

    @Test("an unranged fetch sends no Range header and delivers every byte")
    func unranged() async throws {
        let server = StubServer([.response(status: 200, headers: length(payload)), .data(payload)])
        defer { server.close() }
        let sink = Sink()

        let total = try await fetch(server, sink: sink)

        #expect(server.requests.count == 1)
        #expect(server.requests.first?.value(forHTTPHeaderField: "Range") == nil, "offset 0 must not ask for a range")
        #expect(total == Int64(payload.count))
        #expect(sink.received == payload)
        #expect(sink.starts == [Int64(payload.count)])
    }

    @Test("a resumed fetch asks for the remainder and delivers what comes back")
    func resumed() async throws {
        let offset: Int64 = 64_000
        let remainder = payload.subdata(in: Int(offset)..<payload.count)
        let server = StubServer([.response(status: 206, headers: length(remainder)), .data(remainder)])
        defer { server.close() }
        let sink = Sink()

        let total = try await fetch(server, offset: offset, sink: sink)

        #expect(server.requests.first?.value(forHTTPHeaderField: "Range") == "bytes=\(offset)-")
        #expect(total == Int64(remainder.count))
        #expect(sink.received == remainder)
        #expect(sink.starts == [Int64(remainder.count)], "expected length = the bytes still to come")
    }

    /// A server that ignores Range answers 200 with the *whole* file. Appending that to a part file
    /// would splice the first N bytes in twice, so it is refused before anything is handed over.
    @Test("a server that ignores Range is refused rather than appended")
    func rangeIgnored() async throws {
        let server = StubServer([.response(status: 200, headers: length(payload)), .data(payload)])
        defer { server.close() }
        let sink = Sink()

        await #expect(throws: RangeNotSupported.self) { try await fetch(server, offset: 1000, sink: sink) }
        #expect(sink.chunks.isEmpty, "nothing may be handed to the caller")
        #expect(sink.starts.isEmpty)
    }

    @Test("a non-2xx response is an IOException naming the status")
    func non2xx() async throws {
        let server = StubServer([.response(status: 404, headers: [:]), .data(Data("not found".utf8))])
        defer { server.close() }
        let sink = Sink()

        let error = await #expect(throws: PackHTTPError.self) {
            try await fetch(server, url: server.url("/models/a.gz?token=secret"), sink: sink)
        }
        #expect(error?.status == 404)
        #expect(error.map(String.init(describing:))?.contains("404") == true)
        #expect(error.map(String.init(describing:)) == "HTTP 404 for \(server.host)/models/a.gz", "host and path, never the query")
        #expect(sink.chunks.isEmpty)
        #expect(sink.starts.isEmpty)
    }

    @Test("an empty 200 body delivers nothing and reports zero bytes")
    func emptyBody() async throws {
        let server = StubServer([.response(status: 200, headers: ["Content-Length": "0"])])
        defer { server.close() }
        let sink = Sink()

        let total = try await fetch(server, sink: sink)

        #expect(total == 0)
        #expect(sink.chunks.isEmpty)
    }

    @Test("asks for the body as stored (Accept-Encoding: identity), bypassing any cache")
    func identityEncoding() async throws {
        let server = StubServer([.response(status: 200, headers: [:])])
        defer { server.close() }

        _ = try await fetch(server, sink: Sink())

        let request = try #require(server.requests.first)
        #expect(request.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test("without a Content-Length the expected length is unknown")
    func unknownLength() async throws {
        let server = StubServer([.response(status: 200, headers: [:]), .data(Data([1, 2, 3]))])
        defer { server.close() }
        let sink = Sink()

        _ = try await fetch(server, sink: sink)

        #expect(sink.starts == [nil])
        #expect(sink.received == Data([1, 2, 3]))
    }

    /// A captive portal answers 200 with a login page; the fetcher hands it over as bytes and the
    /// store rejects it when gunzip finds no gzip stream.
    @Test("a 200 with an HTML body is delivered as bytes")
    func htmlBody() async throws {
        let html = Data("<html><body>Sign in to the Wi-Fi</body></html>".utf8)
        let server = StubServer([.response(status: 200, headers: ["Content-Type": "text/html"]), .data(html)])
        defer { server.close() }
        let sink = Sink()

        let total = try await fetch(server, sink: sink)

        #expect(total == Int64(html.count))
        #expect(sink.received == html)
    }

    @Test("the body is handed over in chunks of at most 64 KiB, not byte by byte")
    func chunkSizes() async throws {
        let server = StubServer([.response(status: 200, headers: [:]), .data(payload.prefix(100_000)),
                                 .pause(milliseconds: 20), .data(payload.suffix(from: 100_000))])
        defer { server.close() }
        let sink = Sink()

        _ = try await fetch(server, sink: sink)

        #expect(sink.received == payload)
        #expect(sink.chunks.allSatisfy { $0.count <= 64 * 1024 }, "\(sink.chunks.map(\.count))")
        #expect(sink.chunks.count <= 8, "\(sink.chunks.count) chunks")
    }

    @Test("a cut connection delivers what arrived and throws the URLError")
    func connectionLost() async throws {
        let head = payload.prefix(1000)
        let server = StubServer([.response(status: 200, headers: length(payload)), .data(head),
                                 .pause(milliseconds: 50), .fail(.networkConnectionLost)])
        defer { server.close() }
        let sink = Sink()

        let error = await #expect(throws: URLError.self) { try await fetch(server, sink: sink) }
        #expect(error?.code == .networkConnectionLost)
        #expect(sink.received == head, "the bytes that arrived are kept for the resume")
    }

    @Test("cancellation mid-body throws CancellationError and delivers no further chunk")
    func cancellation() async throws {
        let chunk = Data(repeating: 7, count: 64 * 1024)
        let server = StubServer([.response(status: 200, headers: [:]), .data(chunk), .pause(milliseconds: 100),
                                 .data(chunk), .data(chunk), .hang])
        defer { server.close() }
        let fetcher = URLSessionPackFetcher(session: StubURLProtocol.makeSession())
        let sink = Sink()
        let (firstChunk, signal) = AsyncStream<Void>.makeStream()

        let task = Task {
            try await fetcher.fetch(server.url(), offset: 0, onStart: { _ in }, onChunk: { data in
                sink.onChunk(data)
                signal.yield()
                // Stays in the first chunk until the cancel arrives, so the next one would be due.
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            })
        }
        for await _ in firstChunk { break }
        task.cancel()

        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        try await Task.sleep(for: .milliseconds(300))   // the stub would have sent two more chunks by now
        #expect(sink.chunks.count == 1)
    }

    @Test("cancellation while waiting for the response throws CancellationError")
    func cancellationBeforeResponse() async throws {
        let server = StubServer([.hang])
        defer { server.close() }
        let fetcher = URLSessionPackFetcher(session: StubURLProtocol.makeSession())
        let sink = Sink()

        let task = Task {
            try await fetcher.fetch(server.url(), offset: 0, onStart: { sink.onStart($0) }, onChunk: { sink.onChunk($0) })
        }
        while server.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()

        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(sink.starts.isEmpty)
        #expect(sink.chunks.isEmpty)
    }

    @Test("a URL that is not https is refused before any request")
    func notHTTPS() async throws {
        let server = StubServer([.response(status: 200, headers: [:]), .data(payload)])
        defer { server.close() }
        let sink = Sink()

        await #expect(throws: URLError.self) {
            try await fetch(server, url: URL(string: "http://\(server.host)/models/model.gz")!, sink: sink)
        }
        #expect(server.requests.isEmpty)
        #expect(sink.chunks.isEmpty)
    }

    @Test("the production session is ephemeral with a 30 s request timeout and no cache")
    func productionSession() {
        let configuration = URLSessionPackFetcher.productionSession().configuration
        #expect(configuration.timeoutIntervalForRequest == 30)
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test("RangeNotSupported and PackHTTPError describe themselves")
    func descriptions() {
        #expect(String(describing: RangeNotSupported()) == "server ignored Range")
        let error = PackHTTPError(status: 503, url: URL(string: "https://h.example/models/x.gz?sig=abc#frag")!)
        #expect(String(describing: error) == "HTTP 503 for h.example/models/x.gz")
    }
}
