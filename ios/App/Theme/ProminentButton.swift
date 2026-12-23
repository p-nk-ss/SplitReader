import SwiftUI

extension View {
    /// The system's prominent button (`.borderedProminent`) on the palette's accent, its label in
    /// `ReaderPalette.onAccent` — the one place text on the accent is decided: white on the light
    /// palettes, `bg` on the dark ones. The button's colour is the accent, as before (the tab view's tint).
    func prominentButton(_ palette: ReaderPalette) -> some View {
        buttonStyle(ProminentButtonStyle(palette: palette))
    }
}

/// `.borderedProminent` with the label coloured on the label itself, so the system's white label (2.6:1 on
/// Night's and AMOLED's light accent) is never drawn; callers keep `Button("Title")`.
private struct ProminentButtonStyle: PrimitiveButtonStyle {
    let palette: ReaderPalette

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.foregroundStyle(Color(palette.onAccent))
        }
        .buttonStyle(.borderedProminent)
        .tint(Color(palette.accent))
    }
}
