import Foundation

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

/// A fresh, empty temporary directory for `body`, removed afterwards.
func withTempDir<T>(_ body: (URL) throws -> T) throws -> T {
    let url = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: url) }
    return try body(url)
}

/// A fresh, empty temporary directory for `body`, removed afterwards.
func withTempDir<T>(_ body: (URL) async throws -> T) async throws -> T {
    let url = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: url) }
    return try await body(url)
}

private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
