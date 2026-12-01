import Foundation
import Testing

/// A `UserDefaults` suite of its own for `body` (never `.standard`), removed afterwards. `body` gets
/// the suite and its name, so it can open a second instance over the same suite.
func withDefaults<T>(_ body: (UserDefaults, String) async throws -> T) async throws -> T {
    let name = "mirrolit-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { UserDefaults().removePersistentDomain(forName: name) }
    return try await body(defaults, name)
}

/// The keys `name`'s suite holds on disk (not the global or argument domains), sorted.
func storedKeys(_ name: String) -> [String] {
    (UserDefaults().persistentDomain(forName: name) ?? [:]).keys.sorted()
}
