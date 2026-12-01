import Foundation
import Testing

/// The repository root: the first directory above this file that holds `golden/README.md` (the
/// simulator reads the host's files).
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

/// A fixture book from `e2e/books`.
func fixture(_ name: String) -> URL {
    repoRoot.appendingPathComponent("e2e/books").appendingPathComponent(name)
}

/// `UserDefaults` suites of the test's own for `body` (never `.standard`): `body` gets a factory from
/// the app's suite names to per-test suites. Afterwards every suite is emptied and its plist removed.
func withTestSuites<T>(
    isolation: isolated (any Actor)? = #isolation,
    _ body: (_ suite: @escaping (String) -> UserDefaults) async throws -> T
) async throws -> T {
    let prefix = "mirrolit-test-\(UUID().uuidString)-"
    let made = SuiteNames()
    defer { made.names.forEach(removeSuite) }
    return try await body { name in
        made.add(prefix + name)
        return UserDefaults(suiteName: prefix + name)!
    }
}

private final class SuiteNames: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ name: String) { lock.withLock { all.append(name) } }
    var names: [String] { lock.withLock { all } }
}

/// Empties the suite `name`, then deletes its plist (`removePersistentDomain` alone leaves an empty
/// one behind).
func removeSuite(_ name: String) {
    UserDefaults().removePersistentDomain(forName: name)
    CFPreferencesAppSynchronize(name as CFString)
    try? FileManager.default.removeItem(at: suitePlist(name))
}

/// Where the system keeps the suite `name`.
func suitePlist(_ name: String) -> URL {
    URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Preferences", isDirectory: true)
        .appendingPathComponent("\(name).plist")
}
