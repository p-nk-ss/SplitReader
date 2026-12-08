import Foundation
import Synchronization

/// A scripted HTTP server for `URLSession` tests: every request on a session made by `makeSession()`
/// is answered from the script registered for its host, and nothing reaches the network (an
/// unregistered host fails with `URLError(.cannotFindHost)`). Scripts are global state keyed by a
/// host unique to each test (`StubServer`), removed when the test ends.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    enum Step: Sendable {
        case response(status: Int, headers: [String: String])
        case data(Data)
        /// A pause on the stub's own thread, so the client sees a body arrive in parts.
        case pause(milliseconds: Int)
        case fail(URLError.Code)
        /// Fails as a real connection does: the error names the request's URL in its userInfo.
        case failNamingURL(URLError.Code)
        /// Keeps the connection open without sending anything until the client cancels.
        case hang
        /// Answers with a redirect to `location`; if the client follows it, the request goes to that
        /// URL's host (its own script), and this script ends here.
        case redirect(status: Int, location: URL)
    }

    private static let scripts = Mutex<[String: [Step]]>([:])
    private static let requests = Mutex<[String: [URLRequest]]>([:])

    static func register(host: String, steps: [Step]) {
        scripts.withLock { $0[host] = steps }
    }

    static func unregister(host: String) {
        scripts.withLock { _ = $0.removeValue(forKey: host) }
        requests.withLock { _ = $0.removeValue(forKey: host) }
    }

    static func requests(host: String) -> [URLRequest] {
        requests.withLock { $0[host] ?? [] }
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private let stopped = Mutex(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        Self.requests.withLock { $0[host, default: []].append(request) }
        guard let steps = Self.scripts.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let thread = Thread { [self] in run(steps) }
        thread.start()
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }

    private var isStopped: Bool { stopped.withLock { $0 } }

    private func run(_ steps: [Step]) {
        for step in steps {
            if isStopped { return }
            switch step {
            case .response(let status, let headers):
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            case .data(let data):
                client?.urlProtocol(self, didLoad: data)
            case .pause(let milliseconds):
                Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
            case .fail(let code):
                client?.urlProtocol(self, didFailWithError: URLError(code))
                return
            case .failNamingURL(let code):
                let url = request.url!
                let userInfo: [String: Any] = [NSURLErrorFailingURLErrorKey: url,
                                               NSURLErrorFailingURLStringErrorKey: url.absoluteString]
                client?.urlProtocol(self, didFailWithError: URLError(code, userInfo: userInfo))
                return
            case .hang:
                while !isStopped { Thread.sleep(forTimeInterval: 0.01) }
                return
            case .redirect(let status, let location):
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Location": location.absoluteString])!
                var next = request
                next.url = location
                client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            }
        }
        if !isStopped { client?.urlProtocolDidFinishLoading(self) }
    }
}

/// One test's stub host: a unique name, its script and the requests it saw; `close()` unregisters.
struct StubServer {
    let host = "stub-\(UUID().uuidString.lowercased()).example"

    init(_ steps: [StubURLProtocol.Step]) {
        StubURLProtocol.register(host: host, steps: steps)
    }

    func url(_ path: String = "/models/model.gz") -> URL { URL(string: "https://\(host)\(path)")! }

    var requests: [URLRequest] { StubURLProtocol.requests(host: host) }

    func close() { StubURLProtocol.unregister(host: host) }
}
