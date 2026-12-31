import XCTest

/// What every UI journey shares: the launch, the packs, the tabs, the Library's cards, the fixtures
/// and the screenshots. It has no tests; each journey is a subclass with one test, in a file of its
/// own. The reader's bars are in `ReaderBars.swift`, the waits' first look in `Waiting.swift`.
@MainActor
class SmokeTestCase: XCTestCase {
    /// The packs folder of the tests without translation: it does not exist, so every pack download
    /// fails at once on the device and no test reaches the network (ruling R8).
    static let noPacks = "/var/empty/mirrolit-ui-test-no-packs"

    /// Before every screenshot's name ("reader-" in the reader's journeys).
    var screenshotPrefix: String { "" }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Portrait now, and again when the test has ended.
    func keepPortrait() {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
    }

    // MARK: - App

    /// Launches the app with `arguments`; its packs come from `packs` (by default none: see `noPacks`).
    func launch(_ arguments: [String], packs: String = SmokeTestCase.noPacks) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = arguments + ["-debugPacks", packs, "-debugChromeStops"]
        app.launch()
        return app
    }

    /// The folder of the local packs, holding en→de; skips `test` when the run was given none.
    func enDePacks(_ test: String = #function, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        guard let packs = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"], !packs.isEmpty else {
            throw XCTSkip("\(test) needs the en→de pack: TEST_RUNNER_BERGAMOT_PACKS=<repo>/ios/tools/bergamot/packs",
                          file: file, line: line)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(packs)/ende/model.bin"), "no en→de pack in \(packs)",
                      file: file, line: line)
        return packs
    }

    /// A tab bar at the bottom on iPhone, tab buttons at the top on iPad: any button of that name.
    func openTab(
        _ app: XCUIApplication, _ name: String, within timeout: TimeInterval = 30,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let tab = app.buttons[name].firstMatch
        XCTAssertTrue(tab.isThere(within: timeout), "the \(name) tab", file: file, line: line)
        tab.tap()
    }

    // MARK: - The Library's cards

    func card(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons["book_card_\(title)"]
    }

    /// Waits for the cards of `titles` and the end of the imports (they run at start). Other cards
    /// may show: see `assertCards`. `step` goes before a failure's text.
    func waitForCards(
        _ app: XCUIApplication, _ titles: [String], step: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) {
        let step = step.map { "\($0): " } ?? ""
        for title in titles {
            XCTAssertTrue(card(app, title).isThere(within: 60), "\(step)no card for \(title)", file: file, line: line)
        }
        let loading = app.descendants(matching: .any)["library_loading"]
        XCTAssertTrue(waitForAbsence(loading, timeout: 60), "\(step)imports ended", file: file, line: line)
    }

    /// Exactly the cards of `titles`, once the imports have ended; none of `absent`, by name.
    func assertCards(
        _ app: XCUIApplication, _ titles: [String], absent: [String] = [], step: String? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitForCards(app, titles, step: step, file: file, line: line)
        let step = step.map { "\($0): " } ?? ""
        for title in absent {
            XCTAssertFalse(card(app, title).exists, "\(step)\(title) must not be in the Library", file: file, line: line)
        }
        let shown = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'book_card_'")).count
        XCTAssertEqual(shown, titles.count, "\(step)cards in the Library", file: file, line: line)
    }

    // MARK: - Waits

    func waitForAbsence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    // MARK: - Fixtures

    /// The host paths of fixtures from `e2e/books`, comma-separated for `-debugImport`.
    func books(_ names: String...) -> String {
        names.map(book).joined(separator: ",")
    }

    func book(_ name: String) -> String {
        repoRoot.appendingPathComponent("e2e/books/\(name)").path
    }

    var repoRoot: URL {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/" {
            url.deleteLastPathComponent()
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("golden/README.md").path) { return url }
        }
        XCTFail("repository root not found above \(#filePath)")
        return url
    }

    // MARK: - Screenshots

    /// Attaches a screenshot (of `element`, else of the app) named
    /// `<screenshotPrefix><name>-<iphone|ipad>-<appearance>` and, when asked, writes it to the
    /// screenshot folder.
    func screenshot(_ app: XCUIApplication, _ name: String, of element: XCUIElement? = nil) {
        let environment = ProcessInfo.processInfo.environment
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let fullName = "\(screenshotPrefix)\(name)-\(device)-\(environment["MIRROLIT_APPEARANCE"] ?? "light")"
        let shot = element?.screenshot() ?? app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = fullName
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = environment["MIRROLIT_SCREENSHOT_DIR"] {
            let file = URL(fileURLWithPath: folder).appendingPathComponent("\(fullName).png")
            XCTAssertNoThrow(try shot.pngRepresentation.write(to: file))
        }
    }
}
