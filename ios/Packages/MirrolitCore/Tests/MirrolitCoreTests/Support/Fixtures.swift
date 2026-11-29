import Foundation
@testable import MirrolitCore

/// The repository root: the first directory above this file that holds `golden/README.md`.
let repoRoot: URL = {
    var url = URL(fileURLWithPath: #filePath)
    while url.path != "/" {
        url.deleteLastPathComponent()
        if FileManager.default.fileExists(atPath: url.appendingPathComponent("golden/README.md").path) {
            return url
        }
    }
    fatalError("repository root not found above \(#filePath)")
}()

/// A fixture book in `e2e/books` (a relative path such as `"fetched/zipbomb.epub"` is allowed).
func fixture(_ name: String) -> URL {
    repoRoot.appendingPathComponent("e2e/books", isDirectory: true).appendingPathComponent(name)
}

private func createTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Runs `body` with a fresh temporary directory, removed when `body` returns or throws. (Scoped on
/// purpose: an object removing it in `deinit` may be released after its last use, mid-test.)
func withTempDir<T>(_ body: (URL) throws -> T) throws -> T {
    let url = try createTempDir()
    defer { try? FileManager.default.removeItem(at: url) }
    return try body(url)
}

/// The async variant of `withTempDir`.
func withTempDir<T>(_ body: (URL) async throws -> T) async throws -> T {
    let url = try createTempDir()
    defer { try? FileManager.default.removeItem(at: url) }
    return try await body(url)
}

/// A crash reporter that records every call.
final class FakeCrashReporter: CrashReporter, @unchecked Sendable {
    struct Call { let error: any Error; let message: String? }

    private let lock = NSLock()
    private var recorded: [Call] = []

    var calls: [Call] { lock.withLock { recorded } }

    func recordNonFatal(_ error: any Error, message: String?) {
        lock.withLock { recorded.append(Call(error: error, message: message)) }
    }
}

/// Exact text comparison: Unicode scalars, not `String ==` (canonical equivalence).
func scalarsEqual(_ a: String, _ b: String) -> Bool {
    Array(a.unicodeScalars) == Array(b.unicodeScalars)
}

/// Exact comparison of two lists of texts, element by element (see `scalarsEqual(_:_:)`).
func scalarsEqual(_ a: [String], _ b: [String]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { scalarsEqual($0, $1) }
}
