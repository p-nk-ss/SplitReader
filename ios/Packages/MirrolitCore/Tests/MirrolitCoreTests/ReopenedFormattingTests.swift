import Foundation
import SwiftSoup
import Testing
@testable import MirrolitCore

/// Swift only: what SwiftSoup's tree has more than the document, counted before it is built.
@Suite struct ReopenedFormattingTests {
    private let tag = MarkupBudget.TAG_WEIGHT

    /// `unit` 30 times, each `#` the number of its copy.
    private func repeated(_ unit: String) -> String {
        (0..<30).map { unit.replacingOccurrences(of: "#", with: "\($0)") }.joined()
    }

    @Test("formatting that is closed where it was opened is not opened again")
    func closed() {
        for unit in [
            "<p><i>a</i> <b>b <i>c</i></b></p>", "<p><i x#>a</i><p>b", "<li><font size=\"#\">a</font>", "<div><i><p>a</p><p>b</p></i></div>",
            "<table><tr><td><b>a</b><td><a href=\"#\">b</a></table>", "<p><a id=\"#\"></a>a</p>", "<h2><small>a</small></h2><p>b<br/>c</p>",
        ] {
            #expect(ReopenedFormatting.weight(repeated(unit)) == 0, "\(unit)")
        }
    }

    @Test("an open element counts with its attributes for every paragraph that ends")
    func counted() {
        #expect(ReopenedFormatting.weight("<p><i>a<p>b<p>c") == 2 * tag)
        #expect(ReopenedFormatting.weight("<p><i a b>a<p>b") == tag + 2 * MarkupBudget.ATTRIBUTE_WEIGHT)
        #expect(ReopenedFormatting.weight("<p><b><i>a</b>b") == tag, "the i that ends with the b")
        #expect(ReopenedFormatting.weight(String(repeating: "<p><i>a", count: 101)) == (1 + 2 + 98 * 3) * tag, "of more than three alike the first are forgotten")
    }

    @Test("an end tag the tree builder may not follow does not end the count")
    func endsNotBelieved() {
        #expect(ReopenedFormatting.weight("<p><i><select></i></select><p>a") > 0)
        #expect(ReopenedFormatting.weight("<section><i><table></i></table></section>a") > 0)
        let blocks = String(repeating: "<div>", count: 8), ends = String(repeating: "</div>", count: 8)
        #expect(ReopenedFormatting.weight("<section><i>\(blocks)</i>\(ends)</section>a") > 0)
    }

    @Test("a start tag may end what is open")
    func endedByAStart() {
        #expect(ReopenedFormatting.weight("<nobr><i>a<nobr>b") == tag, "the i inside the first nobr")
        #expect(ReopenedFormatting.weight("<p><i>a<div>b") == tag, "a div ends the p")
    }

    @Test("it stops counting above the limit")
    func limit() {
        let weight = ReopenedFormatting.weight(repeated("<p><i x#>a"), upTo: 10 * tag)
        #expect(weight > 10 * tag)
        #expect(weight < 100 * tag)
    }

    /// Each of these is quadratic in SwiftSoup.
    @Test("no less is counted than SwiftSoup opens again", arguments: [
        "<p><i x#>a", "<div><i x#>a</div>", "<div></div><!----><div><i x#>a</div>", "<p><span><i x#>a", "<li><i x#>a", "<dd><i x#>a",
        "<h3><i x#>a</h3>", "<ul><li><i x#>a</ul>", "<p><i x#>a<hr>b", "<p><i x#></p><table><tr><td>a</table>",
        "<p><i x#><!--</i>-->a", "<p><i x#><b title='</i>'>a</b>", "<p><i x#><style></i></style>a",
        "<p><i x#><select><title></i></select>a</title>", "<p><i x#><table></i></table>a", "<table><i x#>a",
        "<b><i x#>a</b>", "<p><nobr><i x#>a", "<li><title><i x#>a", "<th><p><i x#>a", "<caption><p><i x#>a",
        "<p><i x#><div><div><div><div><div><div><div><div><div></i>a</div></div></div></div></div></div></div></div></div>",
    ])
    func neverLess(unit: String) throws {
        let html = repeated(unit)
        let document = try JsoupCompat.parse(html)
        let inTree = withExtendedLifetime(document) { JsoupCompat.descendants(document) { JsoupCompat.formattingTags.contains($0.tagName()) }.count }
        // An end tag inside blocks makes some more, but a fixed number of them.
        #expect(ReopenedFormatting.weight(html) / tag + 9 * 30 >= Int64(inTree), "\(inTree) in the tree")
    }
}
