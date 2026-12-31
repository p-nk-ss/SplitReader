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
            .multilineTextAlignment(.center)
            .modifier(QuietCapsule(
                role: configuration.role == .destructive ? .destructiveButton : .quietButton, isActive: isEnabled,
                palette: palette))
            // The capsule is 32 pt high; a finger gets 44.
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The quiet button's look, also of a Catalog row's label, where the whole row is the button. Inactive it is
/// an empty outline with a paler label that still reads 4.5:1: "Deleting…" tells something, and so does the
/// Catalog's "Read" while another book downloads.
struct QuietCapsule: ViewModifier {
    let role: ChromeRole
    let isActive: Bool
    let palette: ReaderPalette

    private static let shape = RoundedRectangle(cornerRadius: 18)

    func body(content: Content) -> some View {
        content
            .chrome(isActive ? role : .inactiveButton, palette)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .transformEnvironment(\.chromeGround) { if isActive { $0 = .chip } }
            .background(Color(palette.bg3).opacity(isActive ? 1 : 0), in: Self.shape)
            .overlay(Self.shape.strokeBorder(Color(palette.edge), lineWidth: isActive ? 0 : 1))
    }
}

/// A row that is a button: `.plain` pales a disabled row's title and author too.
struct ChromeRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// `.borderedProminent` with the label coloured on the label itself, so the system's white label (2.6:1 on
/// Night's and AMOLED's light accent) is never drawn; callers keep `Button("Title")`.
private struct ProminentButtonStyle: PrimitiveButtonStyle {
    let palette: ReaderPalette

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
                .chrome(.button, palette)
                .environment(\.chromeGround, .accent)
        }
        .buttonStyle(.borderedProminent)
        .tint(Color(palette.accent))
    }
}
