import Foundation
import Testing
@testable import MirrolitCore

/// Plural.kt `plural`: English stat units.
@Suite struct PluralTests {

    @Test("one is singular, every other count plural")
    func plurals() {
        #expect(plural(1, "day") == "day")
        #expect(plural(0, "day") == "days")
        #expect(plural(2, "minute") == "minutes")
        #expect(plural(-1, "word") == "words")
    }
}
