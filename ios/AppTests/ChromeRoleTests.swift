import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The tabs' roles (`ChromeRole`): readable on every ground they may stand on, in every palette, and
/// growing with Dynamic Type.
@MainActor
struct ChromeRoleTests {
    private static func contrast(_ a: UIColor, _ b: UIColor) -> Double {
        ProminentButtonTests.Pixel(a).contrast(ProminentButtonTests.Pixel(b))
    }

    @Test("every role reads at least 4.5:1 (a symbol 3:1) on each of its grounds, in every palette", arguments: ReaderThemeKey.allCases)
    func contrast(_ key: ReaderThemeKey) {
        let palette = ReaderPalette.of(key)
        for role in ChromeRole.allCases {
            #expect(!role.grounds.isEmpty, "\(role) stands nowhere")
            for ground in role.grounds {
                let ratio = Self.contrast(role.color(palette), ground.color(palette))
                #expect(ratio >= role.leastContrast, "\(key): \(role) on \(ground) reads \(ratio):1")
            }
        }
    }

    @Test("titles, rows and buttons are Newsreader, small capitals and codes JetBrains Mono; hints and errors are italic")
    func faces() {
        for role in ChromeRole.allCases where !role.isSymbol {
            let font = role.uiFont(.large)
            #expect(font.familyName.hasPrefix(role.isMono ? "JetBrains Mono" : "Newsreader"), "\(role): \(font.familyName)")
            let italic = font.fontName.contains("Italic")
            #expect(italic == (role == .hint || role == .errorText), "\(role): \(font.fontName)")
        }
        #expect(ChromeRole.allCases.filter(\.isMono) == [.eyebrow, .badge, .destructiveBadge, .selectedBadge])
        #expect(ChromeRole.rowTitle.uiFont(.large, italic: true).fontName.contains("Italic"))
    }

    @Test("every role grows with the text size, up to the largest")
    func scales() {
        for role in ChromeRole.allCases where !role.isSymbol {
            let sizes = [DynamicTypeSize.small, .large, .xxxLarge, .accessibility5].map { role.uiFont($0).pointSize }
            #expect(sizes == sizes.sorted() && Set(sizes).count == sizes.count, "\(role): \(sizes)")
        }
    }

    // MARK: What the screens draw

    /// Hosts `view` with a check of its own and returns what that one was told.
    private static func reports(_ view: some View) async throws -> [String] {
        var told: [String] = []
        let check = ChromeCheck(stops: true, log: { _ in }, stop: { told.append($0) })
        _ = try await HostedImage.image(view.environment(\.chromeCheck, check), dark: false)
        return told
    }

    /// Everywhere else such a pair fails the unit test, or stops a UI test's app, so every test that shows a tab
    /// proves its pairs declared, and `contrast` measures them.
    @Test("a role drawn where it does not declare to stand, or on no known ground, is reported; a declared one is not")
    func undeclaredPairs() async throws {
        let palette = ReaderPalette.of(.PAPER)
        let text = Text("a").chrome(.hint, palette)
        #expect(try await Self.reports(text.chromeCard(palette)) == [])
        #expect(try await Self.reports(text.environment(\.chromeGround, .chip)).first
            == "hint drawn on chip, which it does not declare")
        #expect(try await Self.reports(text).first == "hint drawn on no known ground, which it does not declare")
        let second = try await Self.reports(Text("a").chrome(.rowTitle, palette, also: .badge).chromeCard(palette))
        #expect(second.first == "badge drawn on card, which it does not declare", "\(second)")
    }

    @Test("the app's own check fails the test that draws such a pair, and the run goes on; with no test to fail it is told so")
    func failsItsTest() async throws {
        try withKnownIssue {
            ChromeCheck.app.draws([.hint], on: .chip)
        } matching: { $0.comments.contains { $0.rawValue.contains("hint drawn on chip, which it does not declare") } }
        try await withKnownIssue {
            _ = try await HostedImage.image(Text("a").chrome(.hint, .of(.PAPER)).environment(\.chromeGround, .chip), dark: false)
        } matching: { $0.comments.contains { $0.rawValue.contains("hint drawn on chip, which it does not declare") } }
        let alone = await Task.detached { ChromeIssueRecorder.record("a pair") }.value
        #expect(!alone, "a pair no test hears of")
    }

    @Test("outside a test a pair is logged once and the app goes on; in a test it stops there", arguments: [false, true])
    func logsOrStops(_ inTest: Bool) {
        var logged: [String] = [], stopped: [String] = []
        let check = ChromeCheck(stops: inTest, log: { logged.append($0) }, stop: { stopped.append($0) })
        for _ in 0..<3 { check.draws([.hint], on: .chip) }
        check.draws([.hint, .badge], on: nil)
        #expect(logged == [
            "hint drawn on chip, which it does not declare", "hint drawn on no known ground, which it does not declare",
            "badge drawn on no known ground, which it does not declare",
        ])
        #expect(stopped.count == (inTest ? 5 : 0))
    }

    @Test("a test's process stops: this one, and an app launched with the UI tests' argument; no other")
    func whoStops() {
        let own = ProcessInfo.processInfo
        #expect(ChromeCheck.stops(arguments: own.arguments, environment: own.environment))
        #expect(ChromeCheck.stops(arguments: ["Mirrolit", "-debugChromeStops"], environment: [:]))
        #expect(!ChromeCheck.stops(arguments: ["Mirrolit", "-debugFreshData"], environment: ["HOME": "/"]))
    }

    /// Every text colour set by hand in the tabs, which `ChromeCheck` cannot see. The first two are also
    /// declared to `chrome(also:)`; a bar is no text; the typeface tiles are ink on the page, or the reverse.
    private static let colouredByHand: Set = [
        "LibrarySummaryViews.swift .foregroundStyle(Color(ChromeRole.hint.color(palette)))",
        "AlmanacCards.swift .foregroundStyle(Color(ChromeRole.rowSubtitle.color(palette)))",
        "AlmanacCards.swift .foregroundStyle(AlmanacCards.barColor(bar.tone, palette))",
        "AppearanceControls.swift .foregroundStyle(Color(selected ? palette.bg : palette.ink))",
    ]

    /// Reads the source: `.foregroundStyle` and `.foregroundColor` only, and it knows the line, not where it
    /// is drawn (the same line twice in one file passes). Not read: `App/Theme` (the shared views, such as
    /// `ChromeEmptyState`'s symbol), and colours given by `.tint`, `.fill` or `.background`.
    @Test("the tabs colour no text by hand but the listed ones, and take no serif but the tabs' own")
    func nothingByHand() throws {
        let app = repoRoot.appendingPathComponent("ios/App")
        var found: Set<String> = []
        for folder in ["Library", "Catalog", "Almanac", "Words", "Settings"] {
            let files = try FileManager.default.contentsOfDirectory(at: app.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "swift" && file.lastPathComponent != "GeneratedCover.swift" {
                for (n, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                    if line.contains(".foregroundStyle(") || line.contains(".foregroundColor(") {
                        found.insert("\(file.lastPathComponent) \(line.trimmingCharacters(in: .whitespaces))")
                    }
                    // The controls shared with the reader's Display sheet keep its faces there.
                    #expect(!line.contains("ChromeFonts.serif") || file.lastPathComponent == "AppearanceControls.swift",
                            "\(folder)/\(file.lastPathComponent):\(n + 1): Cyrillic falls to the system's face")
                }
            }
        }
        #expect(found == Self.colouredByHand)
    }

    // MARK: Buttons

    @Test("a button that cannot be pressed still reads 4.5:1 on the page and on a card, without its capsule", arguments: ReaderThemeKey.allCases)
    func inactiveButton(_ key: ReaderThemeKey) async throws {
        typealias Pixel = ProminentButtonTests.Pixel
        let palette = ReaderPalette.of(key)
        for ground in [ChromeRole.Ground.screen, .card] {
            // At the largest size the strokes are wide enough to show the label's own colour.
            let button = Button("Deleting…") {}
                .quietButton(palette)
                .disabled(true)
                .environment(\.chromeGround, ground)
                .dynamicTypeSize(.accessibility5)
                .padding(8)
                .background(Color(ground.color(palette)))
            let (pixels, _) = try await ProminentButtonTests.render(button, dark: palette.isDark)
            let under = Pixel(ground.color(palette))
            let counted = Dictionary(pixels.map { ($0, 1) }, uniquingKeysWith: +)
            let filled = counted.filter { $0.key.near(Pixel(palette.bg3), 1) }.values.reduce(0, +)
            #expect(filled * 200 < pixels.count, "\(key) on \(ground): \(filled) pixels of the active capsule")
            let label = try #require(counted.filter { !$0.key.near(under, 30) && !$0.key.near(Pixel(palette.edge), 6) }
                .max { $0.value < $1.value }?.key)
            let ratio = label.contrast(under)
            #expect(ratio >= 4.5, "\(key) on \(ground): \(label) reads \(ratio):1")
        }
    }

    @Test("a Catalog row waiting for another download keeps its title in full ink; its label reads 4.5:1", arguments: ReaderThemeKey.allCases)
    func waitingRow(_ key: ReaderThemeKey) async throws {
        typealias Pixel = ProminentButtonTests.Pixel
        let palette = ReaderPalette.of(key)
        let row = CatalogRow(
            book: browserBook(), isDownloading: false, action: .getInBrowser, enabled: false,
            covers: CatalogCovers(transport: FakeCatalogTransport()), palette: palette, onTap: {})
            .environment(\.chromeGround, .card)
            .dynamicTypeSize(.accessibility5)
            .padding(8)
            .background(Color(palette.bg2))
        let (pixels, _) = try await ProminentButtonTests.render(row, dark: palette.isDark)
        let counted = Dictionary(pixels.map { ($0, 1) }, uniquingKeysWith: +)
        func count(_ color: UIColor) -> Int { counted.filter { $0.key.near(Pixel(color), 3) }.values.reduce(0, +) }
        #expect(count(palette.ink) > 50, "\(key): the title is paled")
        #expect(count(ChromeRole.inactiveButton.color(palette)) > 50, "\(key): the label is paled")
    }

    @Test("beside \"Get in browser\" a title has up to three lines on the phone", arguments: [DynamicTypeSize.large, .xLarge])
    func longTitle(_ size: DynamicTypeSize) {
        func height(_ title: String) -> CGFloat {
            Hosted.size(
                CatalogRow(
                    book: browserBook(title: title), isDownloading: false, action: .getInBrowser, enabled: true,
                    covers: CatalogCovers(transport: FakeCatalogTransport()), palette: .of(.PAPER), onTap: {})
                    .environment(\.chromeGround, .card),
                width: 340, dynamicType: size).height
        }
        let line = ChromeRole.rowTitle.uiFont(size).lineHeight
        let two = height("One\nTwo")
        #expect(height("One\nTwo\nThree") >= two + line - 1)
        #expect(height("An Enquiry Concerning the Principles of Morals") >= two + line - 1, "cut at two lines")
        #expect(height("One\nTwo\nThree\nFour") == height("One\nTwo\nThree"))
    }

    @Test("a quiet button takes a finger: at least 44 × 44 pt, whatever its label")
    func buttonSize() {
        let size = UIHostingController(rootView: Button("X") {}.quietButton(.of(.PAPER)).environment(\.chromeGround, .card))
            .sizeThatFits(in: CGSize(width: 300, height: 300))
        #expect(size.width >= 44 && size.height >= 44, "\(size)")
    }

    // MARK: Cyrillic

    private static func drawn(_ font: UIFont, _ text: String) -> UIFont {
        CTFontCreateForString(font, text as CFString, CFRange(location: 0, length: text.utf16.count)) as UIFont
    }

    @Test("Russian and Ukrainian are drawn in Literata in every serif role, at the role's weight; Latin stays Newsreader")
    func cyrillic() {
        let wght = NSNumber(value: BundledFont.wghtAxis)
        func weight(_ font: UIFont) -> Double {
            // Core Text leaves out an axis that stands at its default, 400.
            (CTFontCopyVariation(font) as? [NSNumber: NSNumber])?[wght]?.doubleValue ?? 400
        }
        for role in ChromeRole.allCases where !role.isMono && !role.isSymbol {
            for size in [DynamicTypeSize.large, .accessibility5] {
                let font = role.uiFont(size)
                for text in ["Подъезд, Ёлка, съёмный этаж", "Її ґанок, Євшан"] {
                    for letter in text where letter.isLetter {
                        let other = Self.drawn(font, String(letter))
                        #expect(other.familyName == "Literata", "\(role) \(letter): \(other.fontName)")
                        #expect(weight(other) == weight(font), "\(role): \(weight(other)) beside \(weight(font))")
                    }
                }
                #expect(Self.drawn(font, "Quay").familyName.hasPrefix("Newsreader"), "\(role)")
            }
        }
    }

    @Test("the reader's sheets keep Newsreader without a Cyrillic companion")
    func readerSheets() {
        let font = ChromeFonts.serifUIFont(15, weight: .medium, italic: false, traits: UITraitCollection(preferredContentSizeCategory: .large))
        #expect(Self.drawn(font, "Ж").familyName != "Literata")
    }
}
