import XCTest

/// The translators, their picker and the keys: the journey of `testTranslators`.
@MainActor
final class TranslatorsSmokeUITests: ReaderSmokeTestCase {
    /// `testTranslators`' `-debugPackDelay`: a pack's download lasts at least this long.
    private static let packDelaySeconds = 5

    /// The translators end to end (Plan 2C) with every engine but Offline HQ canned by
    /// `-debugTranslators`: the online engines answer "[<PROVIDER>] <text>" (401 to the key `bad`),
    /// System (Apple) "downloads" its languages where iOS's sheet would, and the keys live in the
    /// app's memory, never in the Keychain. Offline HQ is real, from the local en→de pack
    /// (`TEST_RUNNER_BERGAMOT_PACKS`, as `testTranslation`; skipped without it). The picker's rows are
    /// `translator_row_<raw value, lower case>`; a row's label holds its key line.
    func testTranslators() throws {
        let packs = try enDePacks()
        keepPortrait()
        var app = launch(
            ["-debugFreshData", "-debugImport", books("en-novel.epub"), "-debugTarget", "de", "-debugTranslators",
             "-debugPackDelay", "\(Self.packDelaySeconds)"],
            packs: packs)
        waitForCards(app, [novel])

        // 1. Offline HQ translates the book. The place is then moved inside a paragraph, so that the
        // translations arriving below can keep it only through the list's anchor.
        open(app, novel)
        let first = element(app, "translation_0_0")
        XCTAssertTrue(waitUntil(timeout: 240) { first.exists && first.label != self.awaited }, "Offline HQ's translation shows")
        XCTAssertTrue(waitUntil(timeout: 120) { self.awaitedOnScreen(app).isEmpty }, "the first screen is translated")
        dragText(app, by: -200, hold: true)
        let top = settledPosition(app)
        XCTAssertGreaterThan(top.offset, 0, "the drag left the place inside a paragraph: \(top)")
        let topOriginal = element(app, "original_\(top.chapter)_\(top.paragraph)")
        let topTranslation = element(app, "translation_\(top.chapter)_\(top.paragraph)")
        XCTAssertTrue(waitUntil(timeout: 60) { topTranslation.exists && topTranslation.label != self.awaited },
                      "the paragraph on top is translated")
        let original = topOriginal.label
        let offlineText = topTranslation.label
        let topFrame = topOriginal.frame.minY
        XCTAssertFalse(offlineText.hasPrefix("["), "Offline HQ's own text: \(offlineText)")
        print("UITests.translators: top \(top), Offline HQ \(offlineText.prefix(60))")

        // The picker from the top bar: both sections, System listed, Offline HQ selected.
        openTranslatorPicker(app)
        XCTAssertTrue(app.staticTexts["FREE, NO SETUP"].exists, "the free section")
        XCTAssertTrue(app.staticTexts["ADVANCED (OWN API KEY)"].exists, "the advanced section")
        XCTAssertTrue(translatorRow(app, "system").exists, "System is listed (the double translates en→de)")
        XCTAssertTrue(translatorRow(app, "bergamot").isSelected, "Offline HQ is selected")
        XCTAssertFalse(translatorRow(app, "quick_translate").isSelected, "… and only it")
        screenshot(app, "translator-picker")

        // 2. Quick Translate: the picker closes by itself (d); the paragraph on top becomes the canned
        // text, and the place did not move.
        translatorRow(app, "quick_translate").tap()
        XCTAssertTrue(waitForAbsence(translatorRow(app, "quick_translate"), timeout: 5), "selecting closes the picker")
        XCTAssertTrue(waitUntil(timeout: 30) { topTranslation.label == "[QUICK_TRANSLATE] \(original)" },
                      "Quick Translate's text on top: \(topTranslation.label.prefix(80))")
        XCTAssertTrue(waitUntil(timeout: 30) { self.awaitedOnScreen(app).isEmpty }, "the screen is translated again")
        XCTAssertEqual(settledPosition(app), top, "the place did not move")
        XCTAssertEqual(topOriginal.frame.minY, topFrame, accuracy: 1, "the paragraph on top kept its top")

        // 3. DeepL without a key: the key sheet. The key `bad`: both sheets go (a), the persistent
        // failure. Switch translator → the pencil → `good-key:fx`: DeepL's text.
        openTranslatorPicker(app)
        translatorRow(app, "deepl").tap()
        let field = element(app, "api_key_field")
        XCTAssertTrue(field.isThere(within: 5), "a key provider without a key opens the key sheet")
        enterKeyAndSave(app, "bad")
        assertSheetsGone(app, "after Save")
        let invalid = "Invalid DeepL API key — tap Switch translator to update it"
        _ = waitForFailure(app)
        // With the bars hidden the persistent failure's pill shows the bars and the card's Switch
        // translator (it never retries a failure that cannot succeed).
        hideBars(app)
        let pillButton = app.buttons["translation_show_bars"].firstMatch
        XCTAssertTrue(pillButton.isThere(within: 5), "the persistent failure's pill shows the bars")
        pillButton.tap()
        XCTAssertTrue(back(app).isThere(within: 3), "the pill's tap shows the bars")
        XCTAssertTrue(app.buttons["translation_switch"].firstMatch.isThere(within: 3), "… and the card's Switch translator")
        XCTAssertTrue(app.staticTexts[invalid].isThere(within: 5), "the persistent failure's card: \(invalid)")
        // The failure (card or pill) never shows the key. While a sheet is open the banners are not in
        // the tree, so this is the place the search can reach them.
        assertNothingShows(app, "bad", "the persistent failure")
        screenshot(app, "translator-invalid-key")
        app.buttons["translation_switch"].firstMatch.tap()
        XCTAssertTrue(translatorRow(app, "deepl").isThere(within: 5), "Switch translator opens the picker")
        XCTAssertTrue(translatorRow(app, "deepl").isSelected, "DeepL is current")
        app.buttons["translator_edit_deepl"].tap()
        XCTAssertTrue(field.isThere(within: 5), "the pencil opens the key sheet")
        XCTAssertEqual(field.value as? String, "•••••••••• (existing key hidden)", "the stored key is never shown")
        let goodKey = "good-key:fx"
        enterKeyAndSave(app, goodKey)
        assertSheetsGone(app, "after the second Save")
        XCTAssertTrue(waitUntil(timeout: 30) { topTranslation.label == "[DEEPL] \(original)" },
                      "DeepL's text on top: \(topTranslation.label.prefix(80))")
        openTranslatorPicker(app)
        XCTAssertTrue(translatorRow(app, "deepl").label.contains("KEY CONFIGURED"), translatorRow(app, "deepl").label)
        XCTAssertTrue(element(app, "translator_usage_deepl").exists, "DeepL's usage line")
        // d. Reopened, the picker never shows the stored key's text.
        assertNothingShows(app, "good-key", "the reopened picker")
        screenshot(app, "translator-key-configured")

        // 4. Clear DeepL's key (at once, no confirmation): the key sheet goes, the picker stays; no
        // choice is left, so the reader is back on Offline HQ's own text, with no fallback strip.
        app.buttons["translator_edit_deepl"].tap()
        _ = field.isThere(within: 5)
        app.buttons["api_key_clear"].tap()
        XCTAssertTrue(waitForAbsence(field, timeout: 5), "Clear closes the key sheet")
        XCTAssertTrue(waitUntil(timeout: 10) { self.translatorRow(app, "deepl").label.contains("TAP TO ADD API KEY") },
                      "the key is gone: \(translatorRow(app, "deepl").label)")
        XCTAssertTrue(waitUntil(timeout: 10) { self.translatorRow(app, "bergamot").isSelected }, "Offline HQ serves again")
        dismissTranslatorPicker(app)
        XCTAssertTrue(waitUntil(timeout: 60) { topTranslation.label == offlineText },
                      "Offline HQ's own text again: \(topTranslation.label.prefix(80))")
        showBars(app)
        XCTAssertFalse(element(app, "translation_fallback_strip").exists, "no fallback strip")

        // 5. System: its languages are not downloaded — the card; Download (the double installs them)
        // → System's text, with no second tap.
        openTranslatorPicker(app)
        translatorRow(app, "system").tap()
        _ = waitForAbsence(translatorRow(app, "system"), timeout: 5)
        _ = waitForFailure(app)
        showBars(app)
        let needs = "System translation needs the English and German languages — tap Download"
        XCTAssertTrue(app.staticTexts[needs].isThere(within: 5), "the needs-download card: \(needs)")
        screenshot(app, "translator-system-download")
        app.buttons["translation_system_download"].tap()
        XCTAssertTrue(waitUntil(timeout: 30) { topTranslation.label == "[SYSTEM] \(original)" },
                      "System's text on top: \(topTranslation.label.prefix(80))")
        XCTAssertFalse(element(app, "translation_error_banner").exists || element(app, "translation_error_pill").exists,
                       "the banner is gone")

        // 6. Settings: the translator row names System, the en→de pack is listed, the cache holds
        // translations.
        showBars(app)
        back(app).tap()
        openSettings(app)
        let translatorSetting = element(app, "settings_translator_row")
        scrollSettings(app, to: translatorSetting)
        XCTAssertTrue(translatorSetting.staticTexts["System (Apple)"].exists, "the translator row names System")
        let pack = element(app, "settings_pack_en_de")
        scrollSettings(app, to: pack)
        XCTAssertTrue(pack.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'EN → DE · '")).count == 1,
                      "the en→de pack row")
        let cacheCount = element(app, "settings_cache_count")
        scrollSettings(app, to: cacheCount)
        XCTAssertGreaterThan(cachedCount(cacheCount), 0, "translations are cached")
        screenshot(app, "settings-translation")

        // Reader → Settings again: the screen still follows its streams (Clear → 0 comes from the
        // cache's count stream).
        app.buttons["Library"].firstMatch.tap()
        open(app, novel)
        showBars(app)
        back(app).tap()
        openSettings(app)
        scrollSettings(app, to: cacheCount)
        app.buttons["settings_cache_clear"].tap()
        let confirm = app.alerts.buttons["Clear"]
        XCTAssertTrue(confirm.isThere(within: 5), "Clear asks first")
        confirm.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { self.cachedCount(cacheCount) == 0 }, "the cache is empty: \(cacheCount.label)")

        // Delete the pack. Back in the reader with Offline HQ picked: "Preparing translation…" (the
        // pack comes back from the packs folder), then the translation returns.
        scrollSettings(app, to: pack)
        app.buttons["settings_pack_delete_en_de"].tap()
        XCTAssertTrue(waitForAbsence(pack, timeout: 10), "the pack row goes")
        XCTAssertTrue(element(app, "settings_packs_empty").exists, "no pack")
        app.buttons["Library"].firstMatch.tap()
        open(app, novel)
        let reopened = settledPosition(app)
        XCTAssertTrue(reopened.samePlace(top), "the book reopens at its place: \(reopened), before \(top)")
        openTranslatorPicker(app)
        // The pack is fetched again; `-debugPackDelay` holds its model file back for
        // `packDelaySeconds`, so "Preparing translation…" lasts long enough for ordinary waits.
        translatorRow(app, "bergamot").tap()
        XCTAssertTrue(waitForAbsence(translatorRow(app, "bergamot"), timeout: 5), "the tap on Offline HQ landed: the picker closed")
        let pill = element(app, "translation_banner")
        XCTAssertTrue(waitUntil(timeout: 10) { pill.exists && pill.label.hasPrefix("Preparing translation") },
                      "the deleted pack is prepared again: \(pill.exists ? pill.label : "no pill")")
        XCTAssertTrue(waitUntil(timeout: 240) { topTranslation.label == offlineText },
                      "Offline HQ's text returns: \(topTranslation.label.prefix(80))")
        showBars(app)
        back(app).tap()
        openSettings(app)
        scrollSettings(app, to: cacheCount)
        XCTAssertTrue(waitUntil(timeout: 10) { self.cachedCount(cacheCount) > 0 },
                      "after two more tab switches the count still follows: \(cacheCount.label)")
        scrollSettings(app, to: pack)
        XCTAssertTrue(pack.exists, "… and the packs: en→de is back")

        // The keys live in the app's memory only: a key saved in Settings is gone after a relaunch
        // that keeps the data (a key in the Keychain would still be there).
        let change = app.buttons["settings_translator_change"]
        scrollSettings(app, to: change)
        change.tap()
        translatorRow(app, "google_cloud").tap()
        _ = field.isThere(within: 5)
        enterKeyAndSave(app, "kept-in-memory")
        assertSheetsGone(app, "after Save in Settings")
        sendToBackgroundAndTerminate(app)
        app = launch(["-debugTranslators"], packs: packs)
        waitForCards(app, [novel])
        openSettings(app)
        scrollSettings(app, to: change)
        _ = waitUntil(timeout: 10) { change.isEnabled }  // the settings are read
        change.tap()
        let google = translatorRow(app, "google_cloud")
        XCTAssertTrue(google.isThere(within: 5) && google.isSelected, "the choice outlived the relaunch")
        XCTAssertTrue(google.label.contains("TAP TO ADD API KEY"), "the key did not: \(google.label)")
    }

    // MARK: - Helpers

    /// The top bar's Translator opens the picker.
    private func openTranslatorPicker(_ app: XCUIApplication) {
        showBars(app)
        app.buttons["reader:translatorPickerButton"].tap()
        _ = translatorRow(app, "bergamot").isThere(within: 5)
    }

    /// Drags the picker down by its title until it closes.
    private func dismissTranslatorPicker(_ app: XCUIApplication) {
        let bottom = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
        let title = app.staticTexts["Choose provider"]
        for _ in 0..<3 where title.exists {
            title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bottom)
            _ = waitForAbsence(title, timeout: 2)
        }
        _ = waitForAbsence(translatorRow(app, "bergamot"), timeout: 5)
    }

    /// Types `key` into the key sheet's secure field and saves. Before Save, the typed key is neither
    /// the field's value nor its label, nor any element's (b).
    private func enterKeyAndSave(_ app: XCUIApplication, _ key: String) {
        let field = element(app, "api_key_field")
        field.tap()
        field.typeText(key)
        let value = field.value as? String ?? ""
        XCTAssertFalse(value.contains(key), "the field's value is not the key: \(value)")
        XCTAssertFalse(field.label.contains(key), "the field's label is not the key: \(field.label)")
        assertNothingShows(app, key, "the key sheet")
        app.buttons["api_key_save"].tap()
    }

    /// No element's label or value holds `text`, the book's paragraphs aside.
    private func assertNothingShows(_ app: XCUIApplication, _ text: String, _ what: String) {
        guard let root = try? app.snapshot() else { return XCTFail("\(what): no snapshot") }
        var shown: [String] = []
        func visit(_ node: any XCUIElementSnapshot) {
            // The book's own text (behind the sheets) may hold a short key such as `bad`.
            // Only the paragraph cells (`original_<c>_<p>`, `translation_<c>_<p>`): the banners
            // (`translation_error_banner`, …) are searched.
            if node.identifier.wholeMatch(of: /(original|translation)_\d+_\d+/) != nil { return }
            let value = node.value as? String ?? ""
            if node.label.contains(text) || value.contains(text) { shown.append(node.identifier) }
            for child in node.children { visit(child) }
        }
        visit(root)
        XCTAssertEqual(shown, [], "\(what): elements showing the key")
    }

    /// a. After Save both sheets are gone: neither the key field nor any picker row.
    private func assertSheetsGone(_ app: XCUIApplication, _ what: String) {
        XCTAssertTrue(waitForAbsence(element(app, "api_key_field"), timeout: 5), "\(what): the key sheet is gone")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'translator_row_'"))
        XCTAssertTrue(waitUntil(timeout: 5) { rows.count == 0 }, "\(what): the picker is gone")
    }

    /// Waits for a failure or needs-download banner, in either form (the card with the bars, the
    /// pill without them).
    private func waitForFailure(_ app: XCUIApplication) -> Bool {
        waitUntil(timeout: 30) {
            self.element(app, "translation_error_banner").exists || self.element(app, "translation_error_pill").exists
        }
    }

    /// The number in "Cached translations: N"; -1 if the label is not that.
    private func cachedCount(_ label: XCUIElement) -> Int {
        guard label.exists, let match = label.label.firstMatch(of: /Cached translations: (\d+)/) else { return -1 }
        return Int(match.1) ?? -1
    }
}
