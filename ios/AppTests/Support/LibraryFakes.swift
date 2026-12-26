import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing

// The view-model tests' waits and their book parser. The fakes of the Core ports (library, files,
// content keys, preferences …) are in `MirrolitCoreTestSupport`, shared with Core's and Data's tests.

/// Waits until `condition` holds: the library's one bounded poll (`pollUntil`, 5 s, checked every
/// 10 ms on the main actor). A timeout is recorded as an issue at the caller's line. A poll never
/// shows that something did NOT happen.
@MainActor
func eventually(_ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    if await pollUntil(every: .milliseconds(10), condition) { return }
    Issue.record("the condition never held", sourceLocation: sourceLocation)
}

/// Lets the other tasks run for `duration` (Kotlin test's `settle`): time for a premature change
/// to land before the test looks.
func settle(_ duration: Duration = .milliseconds(300)) async {
    try? await Task.sleep(for: duration)
}

/// Parses every `.epub` into a two-chapter book titled "T" (keyed by the source's key), or throws
/// `failure`. With `gate`, a parse waits until the gate opens or its task is cancelled (which opens
/// it for every later parse too), then checks for cancellation, as a real parser does -- unless
/// `checksCancellation` is off (a parse that fails on its own as it is cancelled).
struct FakeBookParser: BookParser {
    var failure: FakeFailure?
    var gate: Gate?
    var checksCancellation = true

    var supportedExtensions: [String] { ["epub"] }
    var priority: Int { 0 }

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        if let gate {
            await withTaskCancellationHandler { await gate.wait() } onCancel: { gate.open() }
            if checksCancellation { try Task.checkCancellation() }
        }
        if let failure { throw failure }
        return Book(
            title: "T", author: "A",
            chapters: [Chapter(index: 0, title: "C0", paragraphs: ["p"]), Chapter(index: 1, title: "C1", paragraphs: ["p"])],
            filePath: source.key)
    }
}
