import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

// The fakes of the library ports (a port of `fakes/LibraryFakes.kt`) are in `MirrolitCoreTestSupport`,
// shared with Data's and the app's tests; the wait's wrapper stays here (it records a test issue).

/// Waits until `condition` holds: the library's one bounded poll (`pollUntil`, 5 s, the condition
/// evaluated on the caller's actor). A timeout is recorded as an issue at the caller's line, with
/// `comment` when given. A poll never shows that something did NOT happen.
func eventually(
    _ comment: Comment? = nil,
    isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async {
    if await pollUntil(isolation: isolation, condition) { return }
    Issue.record(comment ?? "the condition never held", sourceLocation: sourceLocation)
}