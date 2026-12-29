import Foundation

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

/// What a notice said to VoiceOver, in order.
@MainActor
final class Announced {
    var texts: [String] = []
}
