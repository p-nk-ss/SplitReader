import MirrolitCore
import SwiftUI

/// Settings' default translation language (`LanguageGridDialog`, `SettingsScreen.kt:578`): a sheet
/// with "Translate into" / "Default language" and the reader picker's grid of language tiles; a
/// tile sets the global target and closes the sheet.
struct LanguageGridSheet: View {
    static let eyebrow = "Translate into"
    static let title = "Default language"

    let current: Language
    let palette: ReaderPalette
    let onSelect: (Language) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType

    /// A tile was picked: the language is set once, then the sheet closes.
    static func pick(_ tile: LanguagePickerTile, select: (Language) -> Void, dismiss: () -> Void) {
        if let language = tile.choice { select(language) }
        dismiss()
    }

    var body: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 10, alignment: .top),
            count: LanguagePickerContent.columns(dynamicType))
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PickerSheetHeader(eyebrow: Self.eyebrow, title: Self.title, palette: palette)
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(LanguagePickerContent.grid(selected: current)) { tile in
                        LanguageTileButton(tile: tile, palette: palette) {
                            Self.pick(tile, select: onSelect, dismiss: { dismiss() })
                        }
                    }
                }
                .padding(.top, 16)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 16)
        }
        .background(Color(palette.bg).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(palette.bg))
    }
}
