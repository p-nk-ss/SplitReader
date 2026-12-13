import MirrolitCore
import Testing
@testable import Mirrolit

/// The value labels beside the sliders: Android's unit strings (`SettingsControls.kt`), whole
/// numbers truncated, two decimals with a dot whatever the device locale.
struct AppearanceControlsTests {
    @Test("whole-number labels truncate and carry the unit with no space")
    func whole() {
        #expect(AppearanceControls.wholeLabel(16.9, unit: "sp") == "16sp")
        #expect(AppearanceControls.wholeLabel(18, unit: "dp") == "18dp")
        #expect(AppearanceControls.wholeLabel(0, unit: "sp") == "0sp")
        #expect(AppearanceControls.wholeLabel(32.99, unit: "dp") == "32dp")
    }

    @Test("the line height is × and two decimals")
    func lineHeight() {
        #expect(AppearanceControls.lineHeightLabel(1.5) == "×1.50")
        #expect(AppearanceControls.lineHeightLabel(1.234) == "×1.23")
        #expect(AppearanceControls.lineHeightLabel(2) == "×2.00")
    }

    @Test("the letter spacing is two decimals and sp")
    func letterSpacing() {
        #expect(AppearanceControls.letterSpacingLabel(0) == "0.00sp")
        #expect(AppearanceControls.letterSpacingLabel(1.75) == "1.75sp")
        #expect(AppearanceControls.letterSpacingLabel(0.5) == "0.50sp")
    }

    @Test("a non-finite value never traps the label")
    func nonFinite() {
        #expect(AppearanceControls.wholeLabel(.nan, unit: "sp") == "0sp")
        #expect(AppearanceControls.wholeLabel(.infinity, unit: "sp") == "0sp")
    }

    @Test("a control sets its value, so a set delivered twice is still that value")
    func idempotentSet() {
        let off = AppearanceControls.set(\.justify, false)
        #expect(off(off(ReadingAppearance.defaults)).justify == false)
        let on = AppearanceControls.set(\.hyphenate, true)
        var a = ReadingAppearance.defaults
        a.hyphenate = false
        #expect(on(on(a)).hyphenate == true)
        let size = AppearanceControls.set(\.textSize, Float(21))
        #expect(size(size(ReadingAppearance.defaults)).textSize == 21)
    }

    @Test("the font chips come in rows of three, in the enum's order")
    func chipRows() {
        #expect(AppearanceControls.fontRows.map { $0.map(\.displayName) } == [
            ["Serif", "Sans", "Mono"], ["Newsreader", "Literata", "Lora"],
            ["Merriweather", "Garamond", "Inter"], ["Lexend", "Atkinson", "Fira Code"],
        ])
    }
    @Test("the split reads as Android's splitLabel: the original's share rounded, then the rest")
    func splitLabel() {
        #expect(AppearanceControls.splitLabel(0.37) == "37 / 63")
        #expect(AppearanceControls.splitLabel(0.5) == "50 / 50")
        #expect(AppearanceControls.splitLabel(0.3) == "30 / 70")
        #expect(AppearanceControls.splitLabel(0.7) == "70 / 30")
        #expect(AppearanceControls.splitLabel(0.554) == "55 / 45")
        #expect(AppearanceControls.splitLabel(0.376) == "38 / 62")
        #expect(AppearanceControls.splitLabel(0.625) == "63 / 37")
        #expect(AppearanceControls.splitLabel(.nan) == "50 / 50")
    }

    @Test("the translation controls: the reader's Display sheet shows \"Split position\" only while the translation is shown and says \"Hide to read original only\"; Settings always shows \"Split ratio\" and says \"Show the translated pane by default\"")
    func translationControls() {
        #expect(AppearanceControls.showTranslationLabel == "Show translation")
        #expect(AppearanceControls.showTranslationSub(.display) == "Hide to read original only")
        #expect(AppearanceControls.showTranslationSub(.settings) == "Show the translated pane by default")
        #expect(AppearanceControls.splitSliderLabel(.display, showTranslation: true) == "Split position")
        #expect(AppearanceControls.splitSliderLabel(.display, showTranslation: false) == nil)
        #expect(AppearanceControls.splitSliderLabel(.settings, showTranslation: true) == "Split ratio")
        #expect(AppearanceControls.splitSliderLabel(.settings, showTranslation: false) == "Split ratio")
        #expect(AppearanceControls.Place.display.showsMargins == false)
        #expect(AppearanceControls.Place.settings.showsMargins == true)
    }

    @Test("the split slider stores once per release: three moves and a release write once, the last value; the thumb shows the draft meanwhile; a move outside an edit (VoiceOver) is stored at once")
    func splitSliderStoresOnRelease() {
        var draft = SplitSliderDraft()
        var stored: [Float] = []
        draft.editingChanged(true, store: { stored.append($0) })
        for v: Float in [0.55, 0.6, 0.62] { draft.moved(to: v, store: { stored.append($0) }) }
        #expect(stored.isEmpty)
        #expect(draft.value == 0.62)
        draft.editingChanged(false, store: { stored.append($0) })
        #expect(stored == [0.62])
        #expect(draft.value == nil)
        draft.editingChanged(false, store: { stored.append($0) })
        #expect(stored == [0.62], "a second end stores nothing")
        draft.editingChanged(true, store: { stored.append($0) })
        draft.editingChanged(false, store: { stored.append($0) })
        #expect(stored == [0.62], "a press without a move stores nothing")
        draft.moved(to: 0.45, store: { stored.append($0) })
        #expect(stored == [0.62, 0.45])
        #expect(draft.value == nil)
    }

    @Test("the reader's own Word highlight on tap: Android's labels, its id, on at each reader entry, in Display only")
    func wordHighlightSwitch() {
        #expect(AppearanceControls.wordHighlightLabel == "Word highlight on tap")
        #expect(AppearanceControls.wordHighlightSub == "Show definition popover when long-pressing a word")
        #expect(AppearanceControls.wordHighlightID == "word_highlight_switch")
        #expect(ReaderSelectionChrome.wordHighlightAtEntry == true)
        #expect(AppearanceControls.Place.display.showsWordHighlight == true)
        #expect(AppearanceControls.Place.settings.showsWordHighlight == false)
    }
}
