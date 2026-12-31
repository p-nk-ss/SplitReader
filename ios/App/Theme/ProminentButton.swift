import SwiftUI

extension View {
    /// The system's prominent button (`.borderedProminent`) on the palette's accent, its label in
    /// `ReaderPalette.onAccent` — the one place text on the accent is decided: white on the light
    /// palettes, `bg` on the dark ones. The button's colour is the accent, as before (the tab view's tint).
    func prominentButton(_ palette: ReaderPalette) -> some View {
        buttonStyle(ProminentButtonStyle(palette: palette))
    }

    /// Every other button of the tabs: its label on a `bg3` capsule (`danger` for the destructive role), never
    /// the accent as a text colour, which reads 3.9:1 on Paper.
    func quietButton(_ palette: ReaderPalette) -> some View {
        buttonStyle(QuietButtonStyle(palette: palette))
    }
}

private struct QuietButtonStyle: ButtonStyle {
    let palette: ReaderPalette
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .chrome(configuration.role == .destructive ? .destructiveButton : .quietButton, palette)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(palette.bg3), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.6 : 1)
    }
}

/// `.borderedProminent` with the label coloured on the label itself, so the system's white label (2.6:1 on
/// Night's and AMOLED's light accent) is never drawn; callers keep `Button("Title")`.
private struct ProminentButtonStyle: PrimitiveButtonStyle {
    let palette: ReaderPalette

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.chrome(.button, palette)
        }
        .buttonStyle(.borderedProminent)
        .tint(Color(palette.accent))
    }
}
