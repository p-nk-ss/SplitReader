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

    @Test("the font chips come in rows of three, in the enum's order")
    func chipRows() {
        #expect(AppearanceControls.fontRows.map { $0.map(\.displayName) } == [
            ["Serif", "Sans", "Mono"], ["Newsreader", "Literata", "Lora"],
            ["Merriweather", "Garamond", "Inter"], ["Lexend", "Atkinson", "Fira Code"],
        ])
    }
}
