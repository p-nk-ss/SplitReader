import Foundation
import Testing

/// A `UserDefaults` suite of its own for `body` (never `.standard`), removed afterwards -- its plist
/// too. `body` gets the suite and its name, so it can open a second instance over the same suite.
func withDefaults<T>(_ body: (UserDefaults, String) async throws -> T) async throws -> T {
    let name = "mirrolit-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { removeSuite(name) }
    return try await body(defaults, name)
}

/// Empties the suite `name` and deletes its plist. `removePersistentDomain` alone leaves an empty
/// plist behind; the domain is synchronised first so the preferences daemon has nothing left to
/// write back over the deletion.
func removeSuite(_ name: String) {
    UserDefaults().removePersistentDomain(forName: name)
    CFPreferencesAppSynchronize(name as CFString)
    try? FileManager.default.removeItem(at: suitePlist(name))
}

/// Where the system keeps the suite `name`: `~/Library/Preferences/<name>.plist` (the simulator's
/// home is the test host's container).
func suitePlist(_ name: String) -> URL {
    URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Preferences", isDirectory: true)
        .appendingPathComponent("\(name).plist")
}

/// The keys `name`'s suite holds on disk (not the global or argument domains), sorted.
func storedKeys(_ name: String) -> [String] {
    (UserDefaults().persistentDomain(forName: name) ?? [:]).keys.sorted()
}
