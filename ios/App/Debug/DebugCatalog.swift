#if DEBUG
import Foundation
import MirrolitCore
import MirrolitData

/// `-debugCatalog <absolute folder>` (Debug builds only): every catalog request -- searches, book
/// downloads, covers -- is answered from `<folder>/catalog.json`; nothing reaches the network. The
/// manifest is an array of entries, each `{"url": "<absolute URL>"}` and one answer:
/// - `"file": "<absolute path>"`: a 2xx whose body is that file;
/// - `"status": <code>`: that HTTP status (`CatalogHTTPError`, as the network transport throws);
/// - `"error": "offline" | "timeout"`: `URLError(.notConnectedToInternet)` / `URLError(.timedOut)`;
/// each optionally with `"delaySeconds"`, waited before the answer. A URL matches its entry only
/// exactly (the whole absolute string). A URL not listed fails as `URLError(.cannotFindHost)`. The
/// manifest is read at every request, so a test may rewrite it between steps; while it is missing
/// or cannot be read, every request fails as offline. Logs nothing (no URL is ever logged).
struct DebugCatalogTransport: CatalogTransport {
    static let manifestName = "catalog.json"

    /// nil: no usable folder was given -- every request fails as offline.
    private let manifest: URL?
    private let sleep: @Sendable (Duration) async throws -> Void

    /// `sleep`: tests record the delays.
    init(folder: URL, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.init(manifest: folder.appendingPathComponent(Self.manifestName), sleep: sleep)
    }

    private init(manifest: URL?, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.manifest = manifest
        self.sleep = sleep
    }

    /// The transport of a `-debugCatalog` flag without a usable folder: every request fails as offline.
    static let offline = DebugCatalogTransport(manifest: nil, sleep: { _ in })

    func get(_ url: URL) async throws -> Data {
        let file = try await answer(url)
        do {
            return try Data(contentsOf: file)
        } catch {
            throw URLError(.fileDoesNotExist)
        }
    }

    func download(_ url: URL, to file: URL) async throws {
        let source = try await answer(url)
        try? FileManager.default.removeItem(at: file)
        do {
            try FileManager.default.copyItem(at: source, to: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.fileDoesNotExist)
        }
    }

    /// The file whose bytes answer `url`, after the entry's delay; any other answer is thrown.
    private func answer(_ url: URL) async throws -> URL {
        guard let manifest, let data = try? Data(contentsOf: manifest),
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { throw URLError(.notConnectedToInternet) }
        guard let entry = entries.first(where: { $0.url == url.absoluteString }) else {
            throw URLError(.cannotFindHost)
        }
        if let seconds = entry.delaySeconds, seconds.isFinite, seconds > 0 {
            try await sleep(.milliseconds(Int((seconds * 1000).rounded())))
        }
        try Task.checkCancellation()
        if let status = entry.status { throw CatalogHTTPError(status: status) }
        switch entry.error {
        case "offline": throw URLError(.notConnectedToInternet)
        case "timeout": throw URLError(.timedOut)
        case nil: break
        default: throw URLError(.unknown)
        }
        guard let path = entry.file else { throw URLError(.unknown) }
        return URL(fileURLWithPath: path)
    }

    private struct Entry: Decodable {
        let url: String
        let file: String?
        let status: Int?
        let error: String?
        let delaySeconds: Double?
    }
}
#endif
