import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

// The fakes of the library ports (a port of `fakes/LibraryFakes.kt`) are in `MirrolitCoreTestSupport`,
// shared with Data's and the app's tests; the wait stays here (it records a test issue).

/// Waits (bounded, about 2 s) until `condition` holds, yielding to the other tasks meanwhile; a
/// timeout is recorded as an issue.
func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<2_000 where !condition() {
        try? await Task.sleep(for: .milliseconds(1))
    }
    if !condition() { Issue.record("the condition never held", sourceLocation: sourceLocation) }
}