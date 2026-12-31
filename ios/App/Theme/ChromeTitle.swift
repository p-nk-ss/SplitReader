import SwiftUI

extension View {
    /// The tab's name in the navigation bar: the system's title (its place, its collapse into the bar, the
    /// back button's text) with the large one drawn in the role's face, through the bar's own placement
    /// for it.
    func chromeTitle(_ title: String, _ palette: ReaderPalette) -> some View {
        modifier(ChromeTitle(title: title, palette: palette))
    }

    /// The small title of a tab's sheet, in the bar's middle.
    func chromeSheetTitle(_ title: String, _ palette: ReaderPalette) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .chrome(.sheetTitle, palette)
                        .environment(\.chromeGround, .bar)
                        .accessibilityAddTraits(.isHeader)
                }
            }
    }

    /// The label of a button in the navigation bar, which holds no larger text (nor does the system's own).
    func chromeToolbarLabel(_ palette: ReaderPalette) -> some View {
        chrome(.quietButton, palette)
            .environment(\.chromeGround, .bar)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

private struct ChromeTitle: ViewModifier {
    let title: String
    let palette: ReaderPalette
    /// Read here: inside the bar the text size is capped, and the system's large title is not.
    @Environment(\.dynamicTypeSize) private var dynamicType

    func body(content: Content) -> some View {
        let font = ChromeRole.screenTitle.uiFont(dynamicType)
        content
            .navigationTitle(title)
            // A split view's list column would take the small title otherwise.
            .toolbarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .largeTitle) {
                    Text(title)
                        .chrome(.screenTitle, palette, font: Font(font))
                        .environment(\.chromeGround, .bar)
                        .lineLimit(1)
                        .fixedSize()
                        // Room above the letters: the bar cuts its title's top off over a page that does
                        // not scroll under it (seen on the empty Library and the Catalog).
                        .frame(maxWidth: .infinity, minHeight: font.lineHeight + 14, alignment: .bottomLeading)
                        .accessibilityAddTraits(.isHeader)
                }
            }
    }
}
