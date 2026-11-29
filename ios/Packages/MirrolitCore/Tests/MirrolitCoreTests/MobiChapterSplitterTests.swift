import Foundation
import Testing
@testable import MirrolitCore

/// A port of `MobiChapterSplitterTest.kt`, plus the Java-regex edge cases the hand-written scan must
/// reproduce: every expected value below was produced by the app's `MobiChapterSplitter` class in
/// jshell (JDK 17, kotlin-stdlib 2.0.21; task-6 report, "Splitter probe").
@Suite struct MobiChapterSplitterTests {

    @Test("pageBreaks_splitIntoFragments")
    func pageBreaksSplit() {
        let html = "<p>a</p><mbp:pagebreak/><p>b</p><mbp:pagebreak/><p>c</p>"
        #expect(MobiChapterSplitter.split(html).count == 3)
    }

    @Test("noBreaks_splitsOnHeadings")
    func noBreaksSplitsOnHeadings() {
        let html = "<h2>Ch1</h2><p>a</p><h2>Ch2</h2><p>b</p><h2>Ch3</h2><p>c</p>"
        let frags = MobiChapterSplitter.split(html)
        #expect(frags.count == 3)
        #expect(frags.allSatisfy { $0.hasPrefix("<h2") })
    }

    @Test("noBreaksNoHeadings_singleFragment")
    func singleFragment() {
        #expect(MobiChapterSplitter.split("<p>a</p><p>b</p><p>c</p>").count == 1)
    }

    @Test("pageBreakBefore_splits")
    func pageBreakBeforeSplits() {
        #expect(MobiChapterSplitter.split("<p>a</p><div style=\"page-break-before:always\">b</div>").count == 2)
    }

    @Test("shallowestHeadingLevelWins")
    func shallowestHeadingLevelWins() {
        let html = "<h1>Part 1</h1><h2>Sub</h2><p>a</p><h1>Part 2</h1><h2>Sub</h2><p>b</p>"
        let frags = MobiChapterSplitter.split(html)
        #expect(frags.count == 2) // split on h1 only, not h2
        #expect(frags.allSatisfy { $0.hasPrefix("<h1") })
    }

    @Test("pageBreaks_takePrecedenceOverHeadings")
    func pageBreaksTakePrecedence() {
        // 2 page-break fragments -> trust breaks, do NOT additionally split on headings
        #expect(MobiChapterSplitter.split("<h2>A</h2><p>a</p><mbp:pagebreak/><h2>B</h2><p>b</p>").count == 2)
    }

    @Test("preHeadingContentKeptAsFirstFragment")
    func preHeadingContentKept() {
        let frags = MobiChapterSplitter.split("<p>front matter</p><h2>Ch1</h2><p>a</p>")
        #expect(frags.count == 2)
        #expect(frags.first?.kotlinContains("front matter") == true)
        #expect(frags.last?.hasPrefix("<h2") == true)
    }

    @Test("pageBreakBeforeAvoid_doesNotSplit")
    func pageBreakBeforeAvoid() {
        // "avoid" means DON'T break — must not be treated as a page break.
        #expect(MobiChapterSplitter.split("<p>a</p><div style=\"page-break-before:avoid\">b</div>").count == 1)
    }

    @Test("h2FallbackWhenNoH1")
    func h2Fallback() {
        let frags = MobiChapterSplitter.split("<h2>A</h2><p>a</p><h2>B</h2><p>b</p>")
        #expect(frags.count == 2)
        #expect(frags.allSatisfy { $0.hasPrefix("<h2") })
    }

    @Test("singleH1TitleAboveH2Chapters_splitsOnH2")
    func singleH1AboveH2() {
        // A lone <h1> title page + multiple <h2> chapters: h1 can't divide, so fall through to h2.
        #expect(MobiChapterSplitter.split("<h1>Book Title</h1><h2>Ch1</h2><p>a</p><h2>Ch2</h2><p>b</p>").count == 3) // title page + 2 chapters
    }

    // MARK: - Swift-only: the Kotlin/JVM regex semantics, values from jshell

    private static let probes: [(String, String, [String])] = [
        ("kelvin sign matches k", "<p>a</p><mbp:pagebrea\u{212A}/><p>b</p>", ["<p>a</p>", "<p>b</p>"]),
        ("long s matches s", "<p>a</p><div style=\"page-break-before:alway\u{17F}\">b</div>", ["<p>a</p>", "b</div>"]),
        ("dotless i matches i", "<p>a</p><div style=\"page-break-before:r\u{131}ght\">b</div>", ["<p>a</p>", "b</div>"]),
        ("dotted I matches i", "<p>a</p><div style=\"page-break-before:r\u{130}ght\">b</div>", ["<p>a</p>", "b</div>"]),
        ("fullwidth a does not match a", "<p>a</p><div style=\"page-break-before:\u{FF41}lways\">b</div>",
         ["<p>a</p><div style=\"page-break-before:\u{FF41}lways\">b</div>"]),
        ("upper case", "<p>a</p><MBP:PAGEBREAK/><p>b</p>", ["<p>a</p>", "<p>b</p>"]),
        ("NBSP is not \\s", "<p>a</p><\u{A0}mbp:pagebreak/><p>b</p>", ["<p>a</p><\u{A0}mbp:pagebreak/><p>b</p>"]),
        ("U+2028 is not \\s", "<p>a</p><\u{2028}mbp:pagebreak/><p>b</p>", ["<p>a</p><\u{2028}mbp:pagebreak/><p>b</p>"]),
        ("VT is \\s", "<p>a</p><\u{0B}mbp:pagebreak/><p>b</p>", ["<p>a</p>", "<p>b</p>"]),
        ("\\s run", "<p>a</p><   \r\n mbp:pagebreak/><p>b</p>", ["<p>a</p>", "<p>b</p>"]),
        ("no \\b before e-acute", "<p>a</p><mbp:pagebreak\u{E9}/><p>b</p>", ["<p>a</p><mbp:pagebreak\u{E9}/><p>b</p>"]),
        ("no \\b before a combining mark", "<p>a</p><mbp:pagebreak\u{301}/><p>b</p>", ["<p>a</p><mbp:pagebreak\u{301}/><p>b</p>"]),
        ("no \\b before an Arabic-Indic digit", "<p>a</p><mbp:pagebreak\u{663}/><p>b</p>", ["<p>a</p><mbp:pagebreak\u{663}/><p>b</p>"]),
        ("no \\b before _", "<p>a</p><mbp:pagebreak_/><p>b</p>", ["<p>a</p><mbp:pagebreak_/><p>b</p>"]),
        ("no \\b before a non-BMP letter", "<p>a</p><mbp:pagebreak\u{2000B}/><p>b</p>", ["<p>a</p><mbp:pagebreak\u{2000B}/><p>b</p>"]),
        ("\\b before -", "<p>a</p><mbp:pagebreak-x/><p>b</p>", ["<p>a</p>", "<p>b</p>"]),
        ("\\b before an emoji", "<p>a</p><mbp:pagebreak\u{1F600}/><p>b</p>", ["<p>a</p>", "<p>b</p>"]),
        ("no > left", "<p>a</p><mbp:pagebreak", ["<p>a</p><mbp:pagebreak"]),
        ("the match runs to the next >", "<p>a</p><mbp:pagebreak/ <p>b", ["<p>a</p>", "b"]),
        ("NBSP before the colon", "<p>a</p><div style=\"page-break-before\u{A0}:always\">b</div>",
         ["<p>a</p><div style=\"page-break-before\u{A0}:always\">b</div>"]),
        ("alwaysx has no \\b", "<p>a</p><div style=\"page-break-before:alwaysx\">b</div>",
         ["<p>a</p><div style=\"page-break-before:alwaysx\">b</div>"]),
        ("left and right", "<p>a</p><div style=\"page-break-before:left;x\">b</div><p>c</p><span style='page-break-before: right'>d</span>",
         ["<p>a</p>", "b</div><p>c</p>", "d</span>"]),
        ("a later declaration in the tag", "<p>a</p><div style=\"page-break-before:avoid; page-break-before:always\">b</div>", ["<p>a</p>", "b</div>"]),
        ("newlines in the tag", "<p>a</p><div\nstyle=\"page-break-before:\nalways\"\n>b</div>", ["<p>a</p>", "b</div>"]),
        ("from the first < before the >", "<p>a</p><x <div style=\"page-break-before:always\">b</div>", ["<p>a</p>", "b</div>"]),
        ("NBSP before h1", "<h1>A</h1><p>a</p><\u{A0}h1>B</h1>", ["<h1>A</h1><p>a</p><\u{A0}h1>B</h1>"]),
        ("H1 upper case", "<H1>A</H1><p>a</p><H1 class=x>B</H1>", ["<H1>A</H1><p>a</p>", "<H1 class=x>B</H1>"]),
        ("h1/", "<h1/>A<p>a</p><h1>B</h1>", ["<h1/>A<p>a</p>", "<h1>B</h1>"]),
        ("h1/ after other text", "<p>x</p><h1/>A<p>a</p><h1>B</h1>", ["<p>x</p>", "<h1/>A<p>a</p>", "<h1>B</h1>"]),
        ("h1x is no heading", "<h1x>A</h1x><p>a</p><h1x>B</h1x>", ["<h1x>A</h1x><p>a</p><h1x>B</h1x>"]),
        ("NBSP after h1 is not [\\s/>]", "<h1\u{A0}>A</h1><p>a</p><h1\u{A0}>B</h1>", ["<h1\u{A0}>A</h1><p>a</p><h1\u{A0}>B</h1>"]),
        ("FF after h1 is", "<h1\u{0C}>A</h1><p>a</p><h1\u{0C}>B</h1>", ["<h1\u{0C}>A</h1><p>a</p>", "<h1\u{0C}>B</h1>"]),
        ("fragments trimmed as Kotlin", "  <h2>A</h2> <p>a</p>\u{A0}<h2>B</h2>\u{2028}", ["<h2>A</h2> <p>a</p>", "<h2>B</h2>"]),
        ("\\s inside the heading tag", "<h3>A</h3>x<\nh3\n>B", ["<h3>A</h3>x", "<\nh3\n>B"]),
        ("U+0085 is not trimmed", "\u{A0}<p>a</p>\u{A0}<mbp:pagebreak/>\u{2007}<p>b</p>\u{85}", ["<p>a</p>", "<p>b</p>\u{85}"]),
        ("one fragment is returned untrimmed", "<p>a</p><mbp:pagebreak/>\u{A0}\u{2028}", ["<p>a</p><mbp:pagebreak/>\u{A0}\u{2028}"]),
        ("only breaks", "<mbp:pagebreak/><mbp:pagebreak/>", ["<mbp:pagebreak/><mbp:pagebreak/>"]),
        ("empty", "", [""]),
        ("blank", "   ", ["   "]),
    ]

    @Test("the Java regex rules, as the Kotlin splitter in jshell", arguments: probes.indices)
    func javaRegexRules(_ i: Int) {
        let (label, html, expected) = Self.probes[i]
        let actual = MobiChapterSplitter.split(html)
        #expect(scalarsEqual(actual, expected), "\(label): \(actual.map { $0.unicodeScalars.map { String($0.value, radix: 16) } })")
    }

    @Test("a long tag full of < and near-matches is linear, not the regex's quadratic backtracking")
    func noQuadraticScan() {
        // One stretch up to the final `>`: every `<` starts a candidate and every "page-break-before:"
        // is tried and fails at the next `<` -- the regex retries `[^>]*` from each `<` (quadratic).
        func html(_ n: Int) -> String { String(repeating: "<page-break-before:", count: n) + ">" }
        let clock = ContinuousClock()
        /// The fastest of 3 runs, so a busy machine slows a run down but cannot fake a ratio.
        func fastest(_ n: Int) -> Duration {
            let input = html(n)
            return (0..<3).map { _ in clock.measure { #expect(MobiChapterSplitter.split(input).count == 1) } }.min()!
        }
        let small = fastest(10_000), large = fastest(40_000)
        // 4x the input: about 4x the time when linear, 16x when quadratic.
        #expect(large < small * 8, "10k: \(small), 40k: \(large)")
    }
}
