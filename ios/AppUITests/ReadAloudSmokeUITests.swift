import XCTest

/// Read aloud in Settings, the reader and Words: the journey of `testReadAloud`.
@MainActor
final class ReadAloudSmokeUITests: ReaderSmokeTestCase {
    /// Read aloud (Plan 4C) on `en-novel.epub`, translated en→de by the real Offline HQ pack
    /// (`TEST_RUNNER_BERGAMOT_PACKS`, as `testSavedWords`; skipped without it), under `-debugSpeech`:
    /// the real synthesizer over a silent output, whose last utterance is the Debug-only `debug_speech`
    /// element's value ("<voice>|<rate>|<pitch>|<text>|speaking" or "…|stopped"). German has no voice
    /// (`-debugSpeechNoVoice de`). Settings' section order and sliders, Test voice's no-voice notice,
    /// Listen in the bubble, the stops on leaving the reader and going to the background, Pronounce in
    /// Words. Existence, labels and values only: no frames, no sizes.
    func testReadAloud() throws {
        let packs = try enDePacks()
        keepPortrait()
        let app = launch(
            ["-debugFreshData", "-debugImport", books("en-novel.epub"), "-debugTarget", "de", "-debugTranslators",
             "-debugSpeech", "-debugSpeechNoVoice", "de"],
            packs: packs)
        waitForCards(app, [novel])
        let probe = element(app, "debug_speech")
        XCTAssertTrue(probe.isThere(within: 10), "-debugSpeech's probe")
        XCTAssertEqual(speechNow(app), "", "nothing spoken yet")

        // 1. Settings: the section after Storage and before About, the two values, the rate moved,
        // Test voice in the target's language (German: no voice).
        openSettings(app)
        let testVoice = element(app, "settings_test_voice")
        scrollSettings(app, to: testVoice)
        XCTAssertTrue(testVoice.exists, "Test voice")
        // The row's texts are hidden from accessibility: each slider carries its label and value.
        let rateSlider = app.sliders["settings_tts_rate"]
        let rateValue = { rateSlider.value as? String ?? "-" }
        XCTAssertEqual(rateSlider.label, "Speech rate")
        XCTAssertEqual(rateValue(), "×1.00", "the default rate")
        XCTAssertEqual(app.sliders["settings_tts_pitch"].value as? String, "×1.00", "the default pitch")
        // The tree holds the rows on screen only: Read aloud and About after short drags down (until
        // About is in the tree), then Storage and Read aloud after short drags back up.
        let form = app.collectionViews.firstMatch
        for _ in 0..<6 where !settingsHeaders(app).contains("about") {
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
                .press(forDuration: 0.2, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        XCTAssertEqual(settingsHeaders(app).filter { $0 != "storage" }, ["read aloud", "about"], "Read aloud above About")
        for _ in 0..<6 where !settingsHeaders(app).starts(with: ["storage", "read aloud"]) {
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
                .press(forDuration: 0.2, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        }
        XCTAssertEqual(Array(settingsHeaders(app).prefix(2)), ["storage", "read aloud"], "Read aloud below Storage")
        scrollSettings(app, to: testVoice)
        // A real drag to the end moves the slider and its value well up. The synthesized drag may stop
        // just short of the end (×1.86 seen on the iPad), so ×1.50 is enough.
        // That Listen speaks at the rate set here is `AppContainerTests`' "the speech rate set in
        // Settings is the rate the open reader's Listen speaks with".
        rateSlider.adjust(toNormalizedSliderPosition: 1.0)
        XCTAssertTrue(waitUntil(timeout: 3) { (Double(rateValue().dropFirst()) ?? 0) >= 1.5 },
                      "a drag to the end moves the rate slider to ×1.50 or more: \(rateValue())")
        print("UITests.readAloud: rate \(rateValue())")
        testVoice.tap()
        XCTAssertTrue(
            noticeReads(app, "No German voice on this device — add one in Settings › Accessibility › Spoken Content"),
            "Test voice speaks the target, German: no voice")
        XCTAssertEqual(speechNow(app), "", "… and nothing is spoken")

        // 2. Listen: the selected original, in English, not at the default rate ("0.50", the utterance's
        // rate at ×1.00): the slider's change reached the app's own synthesizer. The bubble stays.
        app.buttons["Library"].firstMatch.tap()
        openTranslated(app)
        let popup = element(app, "reader_word_popup")
        let listen = element(app, "word_popup_listen")
        let w = pressWord(app, wordTarget(app))
        print("UITests.readAloud: \"\(w)\"")
        XCTAssertTrue(listen.exists, "the bubble has Listen")
        listen.tap()
        XCTAssertTrue(waitUntil(timeout: 3) {
            let now = self.speechNow(app)
            return now.hasPrefix("debug.en|") && now.hasSuffix("|1.00|\(w)|speaking")
        }, "Listen speaks \"\(w)\" in English: \(speechNow(app))")
        XCTAssertFalse(speechNow(app).hasPrefix("debug.en|0.50|"),
                       "Listen does not speak at the default rate: \(speechNow(app))")
        XCTAssertTrue(popup.exists, "the bubble stays after Listen")

        // 3. The stops: leaving the reader, then the app going to the background.
        closeBubble(app)
        showBars(app)
        back(app).tap()
        XCTAssertTrue(speechEnds(app, "|stopped"), "leaving the reader stops the speech: \(speechNow(app))")
        openTranslated(app)
        pressWord(app, wordTarget(app))
        listen.tap()
        XCTAssertTrue(speechEnds(app, "|speaking"), "precondition: Listen again: \(speechNow(app))")
        // The reference frame is the settled bubble's: its height follows its body ("Translating…"
        // is one mono line, the translation a serif line and maybe a notice) and it sits on the bottom.
        _ = bubbleTranslation(app)
        let bubbleFrame = popup.frame
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
                      "precondition: the app went to the background")
        app.activate()
        XCTAssertTrue(speechEnds(app, "|stopped"), "going to the background stops the speech: \(speechNow(app))")
        // `activate()` returns while the system still zooms the app in: on the iPad the bubble was
        // seen at 80–93 % of its size, off its place. That a tap then misses Close is the likely
        // cause of a red "the bubble closes" here (seen twice in full runs, not reproduced). The
        // precondition also pins that returning from the background does not move the bubble.
        XCTAssertTrue(waitUntil(timeout: 5) { popup.frame == bubbleFrame },
                      "precondition: back from the background, the bubble is where it was: \(popup.frame), not \(bubbleFrame)")

        // 4. Pronounce: the saved word, in its own language (English), never the target's.
        closeBubble(app)
        let target = wordTarget(app)
        let saved = pressWord(app, target)
        _ = bubbleTranslation(app)
        element(app, "word_popup_save").tap()
        XCTAssertTrue(noticeReads(app, "Saved to dictionary"), "the word saved")
        let word = saved.lowercased()
        closeBubble(app)
        showBars(app)
        back(app).tap()
        openWordsTab(app)
        let row = element(app, "word_row_en_\(word)")
        XCTAssertTrue(row.isThere(within: 10), "the saved word's row")
        row.tap()
        let pronounce = element(app, "word_detail_pronounce")
        XCTAssertTrue(pronounce.isThere(within: 5), "the detail has Pronounce")
        pronounce.tap()
        XCTAssertTrue(waitUntil(timeout: 3) {
            let now = self.speechNow(app)
            return now.hasPrefix("debug.en|") && now.hasSuffix("|1.00|\(word)|speaking")
        }, "Pronounce speaks \"\(word)\" in English: \(speechNow(app))")
    }

    // MARK: - Helpers

    /// The `debug_speech` probe's value now ("" before the first utterance).
    private func speechNow(_ app: XCUIApplication) -> String {
        snapshotElements(app) { $0 == "debug_speech" }["debug_speech"]?.value ?? "-"
    }

    /// Whether the probe's value ends with `suffix` within 3 s.
    private func speechEnds(_ app: XCUIApplication, _ suffix: String) -> Bool {
        waitUntil(timeout: 3) { self.speechNow(app).hasSuffix(suffix) }
    }

    /// Closes the word bubble when one shows.
    private func closeBubble(_ app: XCUIApplication) {
        let popup = element(app, "reader_word_popup")
        guard popup.exists else { return }
        element(app, "word_popup_close").tap()
        XCTAssertTrue(waitForAbsence(popup, timeout: 3), "the bubble closes")
    }

    /// Settings' section headers Storage, Read aloud and About in the accessibility tree's order
    /// (lower-cased: the header's case is the system's), each once.
    private func settingsHeaders(_ app: XCUIApplication) -> [String] {
        guard let root = try? app.snapshot() else { return [] }
        let wanted: Set = ["storage", "read aloud", "about"]
        var found: [String] = []
        func visit(_ node: any XCUIElementSnapshot) {
            let label = node.label.lowercased()
            if node.elementType == .staticText, wanted.contains(label), !found.contains(label) { found.append(label) }
            for child in node.children { visit(child) }
        }
        visit(root)
        return found
    }
}
