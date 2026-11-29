import Foundation
import Testing
@testable import MirrolitCore

private struct NotImplemented: Error {}

struct SelectorFakeParser: BookParser {
    let id: String
    let supportedExtensions: [String]
    let priority: Int
    let matches: Bool

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool { matches }
    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book { throw NotImplemented() }
}

/// A second type, for the type-name tie-break (the Kotlin test's two same-class instances tie on
/// class name and are told apart by identityHashCode, which Swift replaces with array position).
struct SelectorOtherFakeParser: BookParser {
    let id: String
    let supportedExtensions: [String]
    let priority: Int

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool { true }
    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book { throw NotImplemented() }
}

/// Uses the protocol's defaults for `priority` and `canParse`.
struct SelectorDefaultsParser: BookParser {
    let supportedExtensions: [String]
    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book { throw NotImplemented() }
}

private func idOf(_ parser: (any BookParser)?) -> String? {
    switch parser {
    case let p as SelectorFakeParser: p.id
    case let p as SelectorOtherFakeParser: p.id
    default: nil
    }
}

@Suite struct ParserSelectorTests {
    private let h = Data()

    @Test("picksHighestPriorityAmongMatches") func picksHighestPriorityAmongMatches() {
        let low = SelectorFakeParser(id: "low", supportedExtensions: ["xml"], priority: 5, matches: true)
        let high = SelectorFakeParser(id: "high", supportedExtensions: ["epub"], priority: 10, matches: true)
        #expect(idOf(selectParser([low, high], fileName: "b.epub", mimeType: "", header: h)) == "high")
    }

    @Test("ignoresNonMatching") func ignoresNonMatching() {
        let no = SelectorFakeParser(id: "no", supportedExtensions: ["epub"], priority: 100, matches: false)
        let yes = SelectorFakeParser(id: "yes", supportedExtensions: ["fb2"], priority: 5, matches: true)
        #expect(idOf(selectParser([no, yes], fileName: "b.fb2", mimeType: "", header: h)) == "yes")
    }

    @Test("noMatchReturnsNull") func noMatchReturnsNull() {
        let no = SelectorFakeParser(id: "no", supportedExtensions: ["epub"], priority: 10, matches: false)
        #expect(selectParser([no], fileName: "b.txt", mimeType: "", header: h) == nil)
    }

    @Test("equalPriorityTieBreakIsDeterministic") func equalPriorityTieBreakIsDeterministic() {
        let a = SelectorFakeParser(id: "a", supportedExtensions: ["a"], priority: 5, matches: true)
        let b = SelectorOtherFakeParser(id: "b", supportedExtensions: ["b"], priority: 5)
        let first = idOf(selectParser([a, b], fileName: "x", mimeType: "", header: h))
        let second = idOf(selectParser([b, a], fileName: "x", mimeType: "", header: h))
        #expect(first == second) // order-independent
        // The greater type name wins, as Kotlin's maxWithOrNull over the class name.
        #expect(first == "b") // "MirrolitCoreTests.SelectorOtherFakeParser" > "…SelectorFakeParser"
    }

    @Test func sameTypeAndPriorityGoesToTheFirstInTheArray() {
        let a = SelectorFakeParser(id: "a", supportedExtensions: ["a"], priority: 5, matches: true)
        let b = SelectorFakeParser(id: "b", supportedExtensions: ["b"], priority: 5, matches: true)
        #expect(idOf(selectParser([a, b], fileName: "x", mimeType: "", header: h)) == "a")
        #expect(idOf(selectParser([b, a], fileName: "x", mimeType: "", header: h)) == "b")
    }

    @Test func defaultCanParseMatchesTheExtensionIgnoringCase() {
        let parser = SelectorDefaultsParser(supportedExtensions: ["fb2", "fb2.xml"])
        #expect(parser.priority == 0)
        #expect(parser.canParse(fileName: "Book.FB2", mimeType: "", header: h))
        #expect(parser.canParse(fileName: "book.Fb2.Xml", mimeType: "", header: h))
        #expect(!parser.canParse(fileName: "book.xml", mimeType: "", header: h))
        #expect(!parser.canParse(fileName: "fb2", mimeType: "", header: h))
    }
}
