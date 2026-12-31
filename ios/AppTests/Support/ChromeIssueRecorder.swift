import Foundation
import Testing
@testable import Mirrolit

/// Where the app's own `ChromeCheck` reports in the unit tests: the pair is an issue of the test that
/// draws it, and the run goes on. The app finds it by its name (it links no test framework).
@objc(ChromeIssueRecorder)
final class ChromeIssueRecorder: NSObject, ChromeProblemRecorder {
    /// False when no test is running here (a view drawn from the run loop): an issue of no test leaves
    /// xcodebuild's run a success (measured, Xcode 26), so the app stops instead.
    static func record(_ problem: String) -> Bool {
        guard Test.current != nil else { return false }
        Issue.record("\(problem)")
        return true
    }
}
