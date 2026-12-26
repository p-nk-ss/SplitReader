import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing

// The view-model tests' waits and their book parser. The fakes of the Core ports (library, files,
// content keys, preferences …) are in `MirrolitCoreTestSupport`, shared with Core's and Data's tests.

/// Waits (bounded, about 5 s) until `condition` holds, letting the other tasks run meanwhile; a
/// timeout is recorded as an issue.
@MainActor
func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<500 where !condition() {
        try? await Task.sleep(for: .milliseconds(10))
    }
    if !condition() { Issue.record("the condition never held", sourceLocation: sourceLocation) }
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
