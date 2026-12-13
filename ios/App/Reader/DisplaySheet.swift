import MirrolitCore
import SwiftUI

/// The reader's "Display" sheet: the shared `AppearanceControls` without page margins (Android:
/// Settings only), with "Show translation", while it is on "Split position", and the reader's own
/// "Word highlight on tap" (not stored, not in Settings). Medium and large
/// detents; at the medium one the list stays visible above it, so a change shows at once.
struct DisplaySheet: View {
    let appearance: ReadingAppearance
    /// "Word highlight on tap": the reader's, on at each entry and never stored.
    @Binding var wordHighlight: Bool
    let onChange: (@Sendable (ReadingAppearance) -> ReadingAppearance) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    private var palette: ReaderPalette { ReaderPalette.of(appearance.theme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("READING")
                    .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                    .kerning(0.5)
                    .foregroundStyle(Color(palette.ink3))
                Text("Display")
                    .font(ChromeFonts.serif(24, weight: .medium, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 16)
            Rectangle().fill(Color(palette.edge)).frame(height: 1)
            ScrollView {
                AppearanceControls(
                    appearance: appearance, place: .display, onChange: { transform in onChange(transform) },
                    wordHighlight: $wordHighlight)
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
            }
        }
        .background(Color(palette.bg))
        .presentationDetents([.medium, .large])
    }
}
