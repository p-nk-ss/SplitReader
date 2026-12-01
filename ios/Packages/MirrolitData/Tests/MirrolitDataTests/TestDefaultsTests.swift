import Foundation
import Testing

/// The tests' `UserDefaults` helper leaves nothing in the preferences folder.
struct TestDefaultsTests {
    @Test("a test suite leaves no plist behind")
    func noPlistLeft() async throws {
        let name = try await withDefaults { defaults, name in
            defaults.set(true, forKey: "written")
            CFPreferencesAppSynchronize(name as CFString)
            #expect(FileManager.default.fileExists(atPath: suitePlist(name).path), "the suite is on disk while in use")
            return name
        }
        #expect(!FileManager.default.fileExists(atPath: suitePlist(name).path))
        // A late write-back by the preferences daemon would bring it back.
        try await Task.sleep(for: .milliseconds(500))
        #expect(!FileManager.default.fileExists(atPath: suitePlist(name).path))
    }
}
