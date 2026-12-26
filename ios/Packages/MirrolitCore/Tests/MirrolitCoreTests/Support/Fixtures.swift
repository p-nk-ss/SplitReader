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

// `scalarsEqual` (text and lists of texts) is MirrolitCore's own (Parser/Util/ExactText.swift).
