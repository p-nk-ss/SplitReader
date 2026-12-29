import XCTest

/// The word bubble: a paragraph to press, the press, what the bubble says.
extension ReaderSmokeTestCase {
    /// A paragraph of the original whose first line is in the upper middle of the screen (below the
    /// top bar, above any bubble), long enough to have several words on it, with its translation in.
    func wordTarget(_ app: XCUIApplication) -> (id: String, text: String, frame: CGRect) {
        let height = app.windows.firstMatch.frame.height
        var found: (id: String, text: String, frame: CGRect)?
        // Tall two-column paragraphs may leave no first line there: a slow drag brings the next one.
        for attempt in 0..<6 {
            if attempt > 0 { dragText(app, by: -height * 0.15, hold: true) }
            _ = waitUntil(timeout: 10) {
                let rows = self.snapshotElements(app) { $0.hasPrefix("original_") || $0.hasPrefix("translation_") }
                let inPlace = rows.filter { id, row in
                    id.hasPrefix("original_") && row.label.utf16.count > 40
                        && row.frame.minY > height * 0.25 && row.frame.minY < height * 0.5
                }
                // Its translation in (with none in place, drag at once).
                let candidates = inPlace.filter { id, _ in
                    rows["translation_" + id.dropFirst("original_".count)].map { $0.label != self.awaited } ?? false
                }
                found = candidates.min { $0.value.frame.minY < $1.value.frame.minY }.map { ($0.key, $0.value.label, $0.value.frame) }
                return found != nil || inPlace.isEmpty
            }
            if let found { return found }
        }
        XCTFail("no translated paragraph with its first line in the upper middle of the screen")
        return ("", "", .zero)
    }

    /// A still press of 0.8 s on the first word-ish point of `target`'s first line.
    func pressOn(_ app: XCUIApplication, _ target: (id: String, text: String, frame: CGRect)) {
        // The text view is 4 pt larger than its text on every side: 20 pt into the line, its middle.
        window(app).withOffset(CGVector(dx: target.frame.minX + 24, dy: target.frame.minY + 16)).press(forDuration: 0.8)
    }

    /// Long-presses `target` and returns the selected text once the bubble shows it.
    @discardableResult
    func pressWord(_ app: XCUIApplication, _ target: (id: String, text: String, frame: CGRect)) -> String {
        pressOn(app, target)
        let popup = element(app, "reader_word_popup")
        XCTAssertTrue(popup.isThere(within: 3), "a long press on \(target.id) opens the bubble")
        return element(app, "word_popup_text").label
    }

    /// The bubble's body now ("" without one).
    func bodyText(_ app: XCUIApplication) -> String {
        let body = element(app, "word_popup_body")
        return body.exists ? body.label : ""
    }

    /// The bubble's translation once it is neither awaited nor a progress.
    func bubbleTranslation(_ app: XCUIApplication) -> String {
        var text = ""
        let arrived = waitUntil(timeout: 30) {
            text = self.bodyText(app)
            return !text.isEmpty && text != "Translating…" && text != "Release to translate"
                && !text.hasPrefix("Downloading language model")
        }
        XCTAssertTrue(arrived, "the bubble's translation arrives: \(text)")
        return text
    }
}
